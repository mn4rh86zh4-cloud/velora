import Foundation

// MARK: - Delayed World Observation Snapshot (Anti-Cheating AI Fairness Guarantee)

public struct ObservedAthleteSnapshot: Sendable, Codable, Equatable {
    public var index: Int
    public var teamIndex: Int
    public var slotIndex: Int
    public var position: Vec2
    public var velocity: Vec2
    public var hipYaw: Float
    public var isGoalkeeper: Bool
    public var isSentOff: Bool
}

public struct ObservedWorldSnapshot: Sendable, Codable, Equatable {
    public var tick: Int
    public var ballPosition: Vec3
    public var ballVelocity: Vec3
    public var possessionTeam: Int?
    public var carrierAthleteIndex: Int?
    public var athletes: [ObservedAthleteSnapshot]
}

/// Ring buffer storing the last 64 ticks (> 1.06 s at 60 Hz) so each difficulty reads ONLY its delayed observation!
public struct WorldObservationBuffer: Sendable, Codable, Equatable {
    public static let capacity = 64
    private var buffer: [ObservedWorldSnapshot]
    private var writeCursor: Int = 0
    private var count: Int = 0

    public init() {
        self.buffer = []
        self.buffer.reserveCapacity(Self.capacity)
    }

    public mutating func clear() {
        buffer.removeAll(keepingCapacity: true)
        writeCursor = 0
        count = 0
    }

    public mutating func record(_ snapshot: ObservedWorldSnapshot) {
        if buffer.count < Self.capacity {
            buffer.append(snapshot)
            count = buffer.count
            writeCursor = count % Self.capacity
        } else {
            buffer[writeCursor] = snapshot
            writeCursor = (writeCursor + 1) % Self.capacity
        }
    }

    /// Retrieves world observation delayed by `delayTicks`. Never returns future state or raw human inputs!
    public func delayedSnapshot(delayTicks: Int) -> ObservedWorldSnapshot? {
        guard count > 0 else { return nil }
        let clampedDelay = MathUtil.clamp(delayTicks, 0, count - 1)
        if buffer.count < Self.capacity {
            let idx = max(0, count - 1 - clampedDelay)
            return buffer[idx]
        } else {
            let latestIdx = (writeCursor - 1 + Self.capacity) % Self.capacity
            let delayedIdx = (latestIdx - clampedDelay + Self.capacity) % Self.capacity
            return buffer[delayedIdx]
        }
    }
}

// MARK: - Team States, Tactical Roles & Hysteresis Memory

public enum TeamTacticalState: String, Sendable, Codable, Equatable {
    case buildup            // Own third: split CBs, dropping DM pivot, wide FBs
    case progression        // Middle third: interior passing triangles & switch options
    case finalThird         // Attacking third: overlaps, curved runs checking offside, cutbacks
    case transition         // 3.5 s turnover window: counter-press / vertical counter vs sprint recovery
    case organizedDefense   // Compact block, max 1-2 pressers, second defender screens lane, weak-side tuck
}

public enum AthleteTacticalRole: String, Sendable, Codable, Equatable {
    case goalkeeper
    case ballCarrier
    case primaryPresser         // Active ball challenger (strictly capped!)
    case laneScreener           // Second defender screening highest-value pass corridor
    case weakSideCover          // Weak-side defender tucking inward
    case restDefenseAnchor      // 2+1 safety net anchored behind ball while attacking
    case triangleSupportLeft    // Left passing triangle apex
    case triangleSupportRight   // Right passing triangle apex
    case overlapRunner          // Wide overlapping fullback/winger
    case channelRunner          // Curved forward run testing defensive line without drifting offside
    case zonalShapeHolder       // Formation block anchor
    case looseBallRecoverer     // Nearest teammate collecting a slow loose ball nobody controls
}

public struct RoleAssignmentEntry: Sendable, Codable, Equatable {
    public var role: AthleteTacticalRole
    public var assignedAtTick: Int
    public var targetPosition: Vec2
}

/// Rolling memory used ONLY by Master difficulty (150 ms) to anticipate repeated opponent wing/central patterns
public struct OpponentPatternTracker: Sendable, Codable, Equatable {
    public var leftWingAttackWeight: Float = 0.33
    public var centralAttackWeight: Float = 0.34
    public var rightWingAttackWeight: Float = 0.33

    public init() {}

    public mutating func observeOpponentProgression(ballPos: Vec2, attackSignX: Float) {
        guard ballPos.x * attackSignX > 8.0 else { return }
        let localLeftY = ballPos.y * attackSignX // + is attacking team's left wing
        let decay: Float = 0.985
        leftWingAttackWeight *= decay
        centralAttackWeight *= decay
        rightWingAttackWeight *= decay

        if localLeftY > 11.5 {
            leftWingAttackWeight += 0.015
        } else if localLeftY < -11.5 {
            rightWingAttackWeight += 0.015
        } else {
            centralAttackWeight += 0.015
        }
        let sum = max(0.01, leftWingAttackWeight + centralAttackWeight + rightWingAttackWeight)
        leftWingAttackWeight /= sum
        centralAttackWeight /= sum
        rightWingAttackWeight /= sum
    }

    /// Lateral anticipation bias in local pitch Y for Master difficulty pressing traps
    public var lateralBiasY: Float {
        (leftWingAttackWeight - rightWingAttackWeight) * 6.5
    }
}

// MARK: - Tactical & Goalkeeper AI Coordinator

public struct TeamAIController: Sendable, Codable, Equatable {
    public var teamIndex: Int
    public var difficulty: AIDifficulty
    public var teamState: TeamTacticalState
    public var lastPossessionTeam: Int?
    public var transitionTimer: Float
    public var roleMemory: [Int: RoleAssignmentEntry]
    public var patternTracker: OpponentPatternTracker
    public var onBallDecisionCooldown: Float
    /// Athlete currently driven by a human on this team (set by the engine each tick). The AI never gives this athlete
    /// a role that someone else depends on, because an idle human would otherwise freeze play.
    public var humanCursorIndex: Int? = nil

    public init(teamIndex: Int, difficulty: AIDifficulty) {
        self.teamIndex = teamIndex
        self.difficulty = difficulty
        self.teamState = .organizedDefense
        self.lastPossessionTeam = nil
        self.transitionTimer = 0
        self.roleMemory = [:]
        self.patternTracker = OpponentPatternTracker()
        self.onBallDecisionCooldown = 0
    }

    /// Dynamic tactical profile adjusted by live score differential and remaining match clock
    public func effectiveTactics(
        base: TacticalProfile,
        myGoals: Int,
        oppGoals: Int,
        matchProgressNormalized: Float
    ) -> TacticalProfile {
        var adjusted = base
        let goalDiff = myGoals - oppGoals
        if matchProgressNormalized > 0.72 {
            if goalDiff < 0 {
                // Trailing late: push defensive line higher, intensify counter-press & vertical tempo
                adjusted.lineHeight = MathUtil.clamp(base.lineHeight + 0.22, 0, 0.95)
                adjusted.pressingIntensity = MathUtil.clamp(base.pressingIntensity + 0.25, 0, 0.98)
                adjusted.buildupTempo = MathUtil.clamp(base.buildupTempo + 0.20, 0, 0.95)
            } else if goalDiff == 1 && matchProgressNormalized > 0.80 {
                // Protecting narrow 1-goal lead late: compact mid/low block, patient retention
                adjusted.lineHeight = MathUtil.clamp(base.lineHeight - 0.18, 0.15, 1.0)
                adjusted.buildupTempo = MathUtil.clamp(base.buildupTempo - 0.20, 0.15, 1.0)
            }
        }
        return adjusted
    }

    /// Updates team state & staggered hysteresis role targets using ONLY the delayed observation snapshot!
    public mutating func updateTacticalStateAndRoles(
        dt: Float,
        tick: Int,
        observed: ObservedWorldSnapshot,
        tactics: TacticalProfile,
        attackSignX: Float,
        pitch: PitchDimensions
    ) {
        if onBallDecisionCooldown > 0 {
            onBallDecisionCooldown = max(0, onBallDecisionCooldown - dt)
        }
        if transitionTimer > 0 {
            transitionTimer = max(0, transitionTimer - dt)
        }

        // Detect possession turnover in observed world
        if observed.possessionTeam != lastPossessionTeam && observed.possessionTeam != nil {
            lastPossessionTeam = observed.possessionTeam
            transitionTimer = 3.5
        }

        if difficulty == .master && observed.possessionTeam != teamIndex {
            patternTracker.observeOpponentProgression(ballPos: observed.ballPosition.xy, attackSignX: -attackSignX)
        }

        let weHaveBall = (observed.possessionTeam == teamIndex)
        let ballForwardProgress = (observed.ballPosition.x * attackSignX) / max(1.0, pitch.halfLength) // [-1..+1]

        if transitionTimer > 0.01 {
            teamState = .transition
        } else if weHaveBall {
            if ballForwardProgress < -0.33 {
                teamState = .buildup
            } else if ballForwardProgress < 0.30 {
                teamState = .progression
            } else {
                teamState = .finalThird
            }
        } else {
            teamState = .organizedDefense
        }

        // Assign hysteresis roles at ~10 Hz (every 6 ticks) to save CPU budget on A12 Bionic while keeping motion 60 Hz!
        guard tick % 6 == (teamIndex * 3) || roleMemory.isEmpty else { return }

        let myOutfielders = observed.athletes.filter { $0.teamIndex == teamIndex && !$0.isGoalkeeper && !$0.isSentOff }
        let oppOutfielders = observed.athletes.filter { $0.teamIndex != teamIndex && !$0.isGoalkeeper && !$0.isSentOff }
        guard !myOutfielders.isEmpty else { return }

        let hysteresisTicks = 39 // 0.65 s minimum role stability unless ball carrier changes
        let anchors = tactics.formation.anchors
        let ballXY = observed.ballPosition.xy

        if weHaveBall {
            // Compute Opponent Offside Line X (second-last opponent including GK)
            let oppAllX = observed.athletes
                .filter { $0.teamIndex != teamIndex && !$0.isSentOff }
                .map { $0.position.x * attackSignX }
                .sorted(by: >)
            let offsideLimitForward = oppAllX.count >= 2 ? max(ballXY.x * attackSignX, oppAllX[1]) : pitch.halfLength

            // Keep 2+1 Rest Defense anchored behind the ball!
            let backCandidates = myOutfielders
                .filter { $0.index != observed.carrierAthleteIndex }
                .sorted { ($0.position.x * attackSignX) < ($1.position.x * attackSignX) }
            let restDefenseCount = min(myOutfielders.count >= 6 ? 3 : 1, backCandidates.count)
            let restDefenseIDs = Set(backCandidates.prefix(restDefenseCount).map(\.index))

            // Exactly ONE triangle supporter per side of the ball (nearest eligible midfielder/defender, with a
            // 3 m bonus for last tick's supporter) so several teammates never share the same support point.
            let previousRoles = roleMemory
            let supportEligible = myOutfielders.filter { p in
                let role = anchors[min(max(1, p.slotIndex), anchors.count - 1)].slotRole
                return p.index != observed.carrierAthleteIndex
                    && !restDefenseIDs.contains(p.index)
                    && role != .striker && role != .winger && role != .fullBack
                    && p.position.distance(to: ballXY) < 24.0
            }
            func supportScore(_ p: ObservedAthleteSnapshot, _ sameRole: AthleteTacticalRole) -> Float {
                p.position.distance(to: ballXY) - ((previousRoles[p.index]?.role == sameRole) ? 3.0 : 0.0)
            }
            let leftSupportID = supportEligible
                .filter { $0.position.y >= ballXY.y }
                .min { supportScore($0, .triangleSupportLeft) < supportScore($1, .triangleSupportLeft) }?.index
            let rightSupportID = supportEligible
                .filter { $0.position.y < ballXY.y }
                .min { supportScore($0, .triangleSupportRight) < supportScore($1, .triangleSupportRight) }?.index

            // Loose ball: we touched it last but none of us is on it (it stopped, or an opponent stands next to it
            // without touching it). The nearest AI-driven outfielder goes to collect it; otherwise both teams can
            // wait for each other forever.
            let recovererID: Int? = ballIsLooseForUs(observed) ? nearestAIOutfielder(
                to: ballXY, in: myOutfielders, stickyRole: .looseBallRecoverer, stickyBonus: 1.5
            ) : nil

            for p in myOutfielders {
                if p.index == observed.carrierAthleteIndex {
                    roleMemory[p.index] = RoleAssignmentEntry(role: .ballCarrier, assignedAtTick: tick, targetPosition: p.position)
                    continue
                }
                if p.index == recovererID {
                    let lead = observed.ballVelocity.xy * 0.35
                    roleMemory[p.index] = RoleAssignmentEntry(role: .looseBallRecoverer, assignedAtTick: tick, targetPosition: ballXY + lead)
                    continue
                }

                let slot = min(max(1, p.slotIndex), anchors.count - 1)
                let anchor = anchors[slot]
                let baseForward = (anchor.xNorm + (tactics.lineHeight - 0.5) * 0.28 + ballForwardProgress * 0.36) * pitch.halfLength
                let widthScale: Float = 0.68 + 0.34 * tactics.attackingWidth
                let baseLateral = anchor.yNorm * pitch.halfWidth * widthScale * attackSignX

                var role: AthleteTacticalRole = .zonalShapeHolder
                var targetFwd = MathUtil.clamp(baseForward, -pitch.halfLength * 0.88, offsideLimitForward - 1.15)
                var targetY = MathUtil.clamp(baseLateral, -pitch.halfWidth * 0.92, pitch.halfWidth * 0.92)

                if restDefenseIDs.contains(p.index) {
                    role = .restDefenseAnchor
                    let safeBehindBall = min(targetFwd, (ballXY.x * attackSignX) - 9.5)
                    targetFwd = MathUtil.clamp(safeBehindBall, -pitch.halfLength * 0.85, pitch.halfLength * 0.18)
                    // Shift slightly toward ball side to prevent counterattack channels
                    targetY = MathUtil.lerp(targetY, ballXY.y, t: 0.25)
                } else {
                    let prevRole = roleMemory[p.index]?.role
                    let wasTriangleSupport = (prevRole == .triangleSupportLeft || prevRole == .triangleSupportRight)

                    // Hysteresis preservation if within hold window (triangle support is re-picked every update instead,
                    // so two players can never hold the same support role at once)
                    if let prev = roleMemory[p.index], (tick - prev.assignedAtTick) < hysteresisTicks,
                       prev.role != .ballCarrier && prev.role != .primaryPresser && !wasTriangleSupport {
                        role = prev.role
                    } else if anchor.slotRole == .fullBack && (teamState == .progression || teamState == .finalThird) && difficulty != .academy && difficulty != .club {
                        // Pro / Elite / Master trigger wide overlaps!
                        if abs(p.position.y - ballXY.y) < 22.0 {
                            role = .overlapRunner
                        }
                    } else if (anchor.slotRole == .striker || anchor.slotRole == .winger) && teamState != .buildup {
                        role = .channelRunner
                    } else if p.index == leftSupportID {
                        role = .triangleSupportLeft
                    } else if p.index == rightSupportID {
                        role = .triangleSupportRight
                    }

                    switch role {
                    case .overlapRunner:
                        let touchlineSign: Float = anchor.yNorm >= 0 ? attackSignX : -attackSignX
                        targetY = touchlineSign * (pitch.halfWidth * 0.88)
                        targetFwd = min(offsideLimitForward - 0.9, max(targetFwd, (ballXY.x * attackSignX) + 11.0))
                    case .channelRunner:
                        // Curved run bending along the offside line without stepping offside!
                        targetFwd = min(offsideLimitForward - 0.85, max(targetFwd, (ballXY.x * attackSignX) + 13.5))
                        targetY = MathUtil.lerp(targetY, ballXY.y * 0.35, t: teamState == .finalThird ? 0.38 : 0.15)
                    case .triangleSupportLeft:
                        targetFwd = MathUtil.clamp((ballXY.x * attackSignX) + 5.5, -pitch.halfLength * 0.8, offsideLimitForward - 1.2)
                        targetY = MathUtil.clamp(ballXY.y + 9.5, -pitch.halfWidth * 0.88, pitch.halfWidth * 0.88)
                    case .triangleSupportRight:
                        targetFwd = MathUtil.clamp((ballXY.x * attackSignX) + 5.5, -pitch.halfLength * 0.8, offsideLimitForward - 1.2)
                        targetY = MathUtil.clamp(ballXY.y - 9.5, -pitch.halfWidth * 0.88, pitch.halfWidth * 0.88)
                    default:
                        if prevRole == .overlapRunner { targetFwd += 3.0 }
                    }
                }

                let worldTarget = Vec2(targetFwd * attackSignX, targetY)
                let assignedTick = (roleMemory[p.index]?.role == role) ? (roleMemory[p.index]?.assignedAtTick ?? tick) : tick
                roleMemory[p.index] = RoleAssignmentEntry(role: role, assignedAtTick: assignedTick, targetPosition: worldTarget)
            }
        } else {
            // ORGANIZED DEFENSE / DEFENSIVE TRANSITION:
            // Strictly limit primaryPresser (1 presser normally; 2 pressers only on Elite/Master wide trap or high counter-press!)
            let ownGoalPos = Vec2(-attackSignX * pitch.halfLength, 0)
            let maxPressers = ((difficulty == .elite || difficulty == .master) &&
                               (abs(ballXY.y) > pitch.halfWidth * 0.58 || (teamState == .transition && tactics.pressingIntensity > 0.68))) ? 2 : 1

            // Score presser candidates with hysteresis bonus (+2.8 m equivalent!) so presser doesn't flicker!
            // Keep center-backs out of wide 2-man touchline press traps so central goal corridor stays protected!
            let presserScored = myOutfielders.map { p -> (athlete: ObservedAthleteSnapshot, score: Float) in
                let dist = p.position.distance(to: ballXY)
                let isCB = (anchors[min(max(1, p.slotIndex), anchors.count - 1)].slotRole == .centerBack)
                let wideCBPenalty: Float = (isCB && abs(ballXY.y) > 15.0) ? 9.5 : 0.0
                let goalSideBonus: Float = (p.position.distance(to: ownGoalPos) < ballXY.distance(to: ownGoalPos) + 3.5) ? -2.2 : 1.6
                let hysteresisBonus: Float = (roleMemory[p.index]?.role == .primaryPresser) ? -2.8 : 0.0
                return (p, dist + goalSideBonus + hysteresisBonus + wideCBPenalty)
            }.sorted { $0.score < $1.score }

            let presserIDs = Set(presserScored.prefix(maxPressers).map { $0.athlete.index })

            // Second defender screens highest-threat passing lane from ball carrier to dangerous opponent receiver!
            let dangerousReceivers = oppOutfielders
                .filter { $0.index != observed.carrierAthleteIndex }
                .sorted { $0.position.distance(to: ownGoalPos) < $1.position.distance(to: ownGoalPos) }
            let primaryThreatReceiver = dangerousReceivers.first

            var screenerID: Int? = nil
            if let threat = primaryThreatReceiver, difficulty != .academy {
                let laneMidpoint = Vec2.lerp(ballXY, threat.position, t: 0.44)
                let candidates = myOutfielders.filter { !presserIDs.contains($0.index) }
                screenerID = candidates.min { a, b in
                    let da = a.position.distance(to: laneMidpoint) - ((roleMemory[a.index]?.role == .laneScreener) ? 2.5 : 0)
                    let db = b.position.distance(to: laneMidpoint) - ((roleMemory[b.index]?.role == .laneScreener) ? 2.5 : 0)
                    return da < db
                }?.index
            }

            let patternShiftY: Float = (difficulty == .master) ? (patternTracker.lateralBiasY * (-attackSignX)) : 0.0

            for p in myOutfielders {
                let slot = min(max(1, p.slotIndex), anchors.count - 1)
                let anchor = anchors[slot]

                if presserIDs.contains(p.index) {
                    // Position goal-side BETWEEN ball and own goal (1.65 m passive cushion on Academy; tight 0.62 m press on Elite/Master!)
                    let toOwnGoal = (ownGoalPos - ballXY).normalized
                    let cushionDist: Float
                    switch difficulty {
                    case .academy: cushionDist = 1.85
                    case .club:    cushionDist = 1.15
                    case .pro:     cushionDist = 0.82
                    case .elite:   cushionDist = 0.65
                    case .master:  cushionDist = 0.55
                    }
                    // A loose slow ball is contested directly; a carrier standing still is closed down to tackle range
                    // (otherwise a passive cushion can wait forever next to an idle dribbler).
                    let ballSpeed = observed.ballVelocity.xy.length
                    let pressPoint: Vec2
                    if ballIsLooseForUs(observed) {
                        pressPoint = ballXY + observed.ballVelocity.xy * 0.35
                    } else if ballSpeed < 1.0 {
                        pressPoint = ballXY + toOwnGoal * min(cushionDist, 0.7)
                    } else {
                        pressPoint = ballXY + toOwnGoal * cushionDist
                    }
                    let assignedTick = (roleMemory[p.index]?.role == .primaryPresser) ? (roleMemory[p.index]?.assignedAtTick ?? tick) : tick
                    roleMemory[p.index] = RoleAssignmentEntry(role: .primaryPresser, assignedAtTick: assignedTick, targetPosition: pressPoint)
                } else if p.index == screenerID, let threat = primaryThreatReceiver {
                    let screenPoint = Vec2.lerp(ballXY, threat.position, t: 0.46)
                    let assignedTick = (roleMemory[p.index]?.role == .laneScreener) ? (roleMemory[p.index]?.assignedAtTick ?? tick) : tick
                    roleMemory[p.index] = RoleAssignmentEntry(role: .laneScreener, assignedAtTick: assignedTick, targetPosition: screenPoint)
                } else {
                    // Compact zonal block with weak-side horizontal tuck & coordinated defensive line height
                    let blockHeight = -0.18 + (tactics.lineHeight - 0.5) * 0.36 + ballForwardProgress * 0.34
                    let fwdMeters = MathUtil.clamp((anchor.xNorm * 0.78 + blockHeight) * pitch.halfLength, -pitch.halfLength * 0.89, pitch.halfLength * 0.25)
                    let compactWidth: Float = 0.56 // Compactness in defense
                    var lateralY = anchor.yNorm * pitch.halfWidth * compactWidth * attackSignX
                    // Shift wide/midfield block laterally toward ball side; keep center-backs protecting central goal corridor!
                    let isCenterBack = (anchor.slotRole == .centerBack)
                    let appliedPatternShift: Float = isCenterBack ? 0.0 : (patternShiftY * 0.45)
                    let ballSideShift: Float = isCenterBack ? (ballXY.y * 0.22) : (ballXY.y * 0.36)
                    lateralY = MathUtil.clamp(lateralY + ballSideShift + appliedPatternShift, -pitch.halfWidth * 0.86, pitch.halfWidth * 0.86)

                    let isWeakSide = (lateralY * ballXY.y < 0) && abs(ballXY.y) > 9.0
                    let role: AthleteTacticalRole = isWeakSide ? .weakSideCover : .zonalShapeHolder
                    roleMemory[p.index] = RoleAssignmentEntry(
                        role: role,
                        assignedAtTick: tick,
                        targetPosition: Vec2(fwdMeters * attackSignX, lateralY)
                    )
                }
            }
        }

        spreadOffBallTargets(
            teammateIndices: myOutfielders.map(\.index),
            carrierIndex: observed.carrierAthleteIndex,
            pitch: pitch
        )
    }

    /// True when the ball is slow and on the ground and no athlete of this team is controlling it.
    private func ballIsLooseForUs(_ observed: ObservedWorldSnapshot) -> Bool {
        guard observed.ballVelocity.xy.length < 3.2, observed.ballPosition.z < 1.6 else { return false }
        guard let carrier = observed.carrierAthleteIndex else { return true }
        let carrierTeam = observed.athletes.first { $0.index == carrier }?.teamIndex
        if carrierTeam == teamIndex { return carrier == humanCursorIndex && observed.possessionTeam != teamIndex }
        return observed.possessionTeam == teamIndex
    }

    /// Nearest outfielder to `point` that the AI drives (never the human cursor), preferring last update's holder of
    /// `stickyRole` by `stickyBonus` metres so the choice does not flicker between two equally close players.
    private func nearestAIOutfielder(to point: Vec2, in outfielders: [ObservedAthleteSnapshot],
                                     stickyRole: AthleteTacticalRole, stickyBonus: Float) -> Int? {
        func score(_ p: ObservedAthleteSnapshot) -> Float {
            p.position.distance(to: point) - (roleMemory[p.index]?.role == stickyRole ? stickyBonus : 0)
        }
        return outfielders
            .filter { $0.index != humanCursorIndex }
            .min { score($0) < score($1) }?.index
    }

    /// Pushes apart any two off-ball teammates whose role targets are closer than `minimumGap`, so players never
    /// stack on the same spot. The ball carrier and the primary presser keep their exact targets. Deterministic:
    /// iterates in index order and breaks exact ties along +/-Y by index.
    private mutating func spreadOffBallTargets(teammateIndices: [Int], carrierIndex: Int?, pitch: PitchDimensions) {
        let minimumGap: Float = 4.0
        let movable = teammateIndices.sorted().filter { idx in
            guard idx != carrierIndex, let entry = roleMemory[idx] else { return false }
            return entry.role != .ballCarrier && entry.role != .primaryPresser && entry.role != .looseBallRecoverer
        }
        guard movable.count >= 2 else { return }

        func clampToPitch(_ v: Vec2) -> Vec2 {
            Vec2(MathUtil.clamp(v.x, -pitch.halfLength * 0.92, pitch.halfLength * 0.92),
                 MathUtil.clamp(v.y, -pitch.halfWidth * 0.92, pitch.halfWidth * 0.92))
        }

        for _ in 0..<2 {
            for a in 0..<(movable.count - 1) {
                for b in (a + 1)..<movable.count {
                    guard var first = roleMemory[movable[a]], var second = roleMemory[movable[b]] else { continue }
                    var separation = second.targetPosition - first.targetPosition
                    var gap = separation.length
                    if gap >= minimumGap { continue }
                    if gap < 0.001 {
                        separation = Vec2(0, 1)
                        gap = 1
                    }
                    let direction = separation / gap
                    let push = (minimumGap - gap) * 0.5
                    first.targetPosition = clampToPitch(first.targetPosition - direction * push)
                    second.targetPosition = clampToPitch(second.targetPosition + direction * push)
                    roleMemory[movable[a]] = first
                    roleMemory[movable[b]] = second
                }
            }
        }
    }

    // MARK: - On-Ball Decision Maker (Evaluates N = difficulty.candidateOptionCount Options From Delayed Snapshot!)

    public mutating func generateAthleteInput(
        for athlete: AthleteState,
        isBallCarrier: Bool,
        observed: ObservedWorldSnapshot,
        attackSignX: Float,
        pitch: PitchDimensions,
        rng: inout DeterministicRNG
    ) -> PlayerInputState {
        if athlete.definition.primaryPosition == .goalkeeper {
            return generateGoalkeeperInput(keeper: athlete, isBallCarrier: isBallCarrier, observed: observed, attackSignX: attackSignX, pitch: pitch)
        }

        if isBallCarrier {
            return generateOnBallCarrierInput(carrier: athlete, observed: observed, attackSignX: attackSignX, pitch: pitch, rng: &rng)
        }

        // Off-ball movement: if friendly pass is traveling toward this teammate, move actively to meet the ball!
        let obsBallSpd = observed.ballVelocity.xy.length
        if observed.possessionTeam == teamIndex && obsBallSpd > 3.2 {
            let bDir = observed.ballVelocity.xy / obsBallSpd
            let toMe = athlete.position.xy - observed.ballPosition.xy
            let along = toMe.dot(bDir)
            let perp = abs(toMe.cross(bDir))
            if along > 1.0 && along < 34.0 && perp < 5.5 {
                let meetPoint = observed.ballPosition.xy + bDir * max(1.5, along * 0.86)
                let dMeet = meetPoint - athlete.position.xy
                let lMeet = dMeet.length
                if lMeet > 0.25 {
                    return PlayerInputState(
                        moveStick: (dMeet / lMeet) * MathUtil.clamp(lMeet / 1.8, 0.4, 1.0),
                        isSprinting: lMeet > 2.2 && athlete.stamina > 0.22,
                        isContaining: false,
                        isShielding: false,
                        triggeredActions: []
                    )
                }
            }
        }

        // Off-ball movement toward hysteresis role target
        let target = roleMemory[athlete.index]?.targetPosition ?? athlete.position.xy
        let role = roleMemory[athlete.index]?.role ?? .zonalShapeHolder
        let delta = target - athlete.position.xy
        let dist = delta.length

        if dist < 0.45 {
            return PlayerInputState(
                moveStick: .zero,
                isSprinting: false,
                isContaining: role == .primaryPresser || role == .laneScreener,
                isShielding: false,
                triggeredActions: []
            )
        }

        let dir = delta / dist
        let mag = MathUtil.clamp(dist / 2.8, 0.22, 1.0)
        var shouldSprint = dist > 5.5 && athlete.stamina > 0.28
        if role == .overlapRunner || role == .channelRunner || role == .looseBallRecoverer || teamState == .transition {
            shouldSprint = dist > 2.2 && athlete.stamina > 0.22
        }

        var actions: [PlayerActionTrigger] = []
        var contain = false

        if role == .primaryPresser {
            let obsBallXY = observed.ballPosition.xy
            let dBall = athlete.position.xy.distance(to: obsBallXY)
            contain = dBall < 3.4
            shouldSprint = dBall > 3.6 && athlete.stamina > 0.25

            // Timed physical standing tackle ONLY when close and facing ball (no cheating reach!)
            if dBall <= 1.28 && observed.possessionTeam != teamIndex && onBallDecisionCooldown <= 0 {
                let facingDot = Vec2.fromAngle(athlete.hipYaw).dot((obsBallXY - athlete.position.xy).normalized)
                let tackleChance: Float = (difficulty == .academy) ? 0.16 : ((difficulty == .club) ? 0.30 : 0.48)
                if facingDot > 0.45 && rng.nextFloat() < tackleChance {
                    actions.append(.standingTackle)
                    onBallDecisionCooldown = 0.45
                }
            }
        } else if role == .laneScreener {
            contain = athlete.position.xy.distance(to: observed.ballPosition.xy) < 7.5
        }

        return PlayerInputState(
            moveStick: dir * mag,
            isSprinting: shouldSprint && !contain,
            isContaining: contain,
            isShielding: false,
            triggeredActions: actions
        )
    }

    private mutating func generateOnBallCarrierInput(
        carrier: AthleteState,
        observed: ObservedWorldSnapshot,
        attackSignX: Float,
        pitch: PitchDimensions,
        rng: inout DeterministicRNG
    ) -> PlayerInputState {
        let oppGoal = Vec2(attackSignX * pitch.halfLength, 0)
        let toGoal = oppGoal - carrier.position.xy
        let distToGoal = toGoal.length
        let opponents = observed.athletes.filter { $0.teamIndex != teamIndex && !$0.isSentOff }
        let teammates = observed.athletes.filter { $0.teamIndex == teamIndex && $0.index != carrier.index && !$0.isSentOff }

        let nearestDefDist = opponents.map { $0.position.distance(to: carrier.position.xy) }.min() ?? 20.0

        // Within carrier range but not touching a ball that has stopped: step onto it first instead of running off
        // toward goal and leaving it behind.
        let toBall = observed.ballPosition.xy - carrier.position.xy
        if toBall.length > 0.75 && observed.ballVelocity.xy.length < 1.0 {
            return PlayerInputState(
                moveStick: toBall.normalized * MathUtil.clamp(toBall.length / 1.5, 0.45, 1.0),
                isSprinting: false,
                isContaining: false,
                isShielding: false,
                triggeredActions: []
            )
        }

        // Build candidate decision pool and cap strictly to `difficulty.candidateOptionCount`!
        struct DecisionOption {
            var utility: Float
            var moveDir: Vec2
            var sprint: Bool
            var shield: Bool
            var action: PlayerActionTrigger?
        }

        var candidates: [DecisionOption] = []

        // Option A: Shoot (standard, finesse curler, or chip if keeper rushed out!)
        // Good strikers look for goal from further out (up to ~27 m) and value a clear sight of goal more
        let shootingNorm = Float(carrier.definition.attributes.shooting) / 100.0
        let shotRange: Float = 23.0 + shootingNorm * 4.2
        if distToGoal < shotRange {
            let oppKeeper = opponents.first(where: \.isGoalkeeper)
            let gkDistFromLine = oppKeeper.map { abs(oppGoal.x - $0.position.x) } ?? 2.0
            // Aim toward open corner away from observed goalkeeper Y
            let gkY = oppKeeper?.position.y ?? 0
            let targetCornerY: Float = (gkY >= 0) ? -2.45 : 2.45
            let shotAim = (Vec2(oppGoal.x, targetCornerY) - carrier.position.xy).normalized

            // How squarely the nearest defender in the first 5 m stands in the shot's path: a body right on the line
            // blocks it, one half a metre off only narrows the target
            let laneOffset = opponents.compactMap { opp -> Float? in
                let d = opp.position - carrier.position.xy
                let proj = d.dot(shotAim)
                guard proj > 0.3 && proj < min(5.0, distToGoal) else { return nil }
                return abs(d.cross(shotAim))
            }.min() ?? 9.0

            var shotUtility: Float = 0.58 + (25.5 - distToGoal) / 13.0 + (shootingNorm - 0.6) * 0.30
            if abs(carrier.position.y) < 13.5 && distToGoal < 19.5 {
                shotUtility += 0.34 // Central penalty-box high-xG zone!
            }
            if laneOffset < 0.40 {
                shotUtility -= 0.72
            } else if laneOffset < 0.75 {
                shotUtility -= 0.30
            }
            // Time and space to set the feet inside ~22 m is a chance in itself
            if nearestDefDist > 2.6 && distToGoal < 22.0 && laneOffset >= 0.75 {
                shotUtility += 0.12
            }

            let action: PlayerActionTrigger
            if gkDistFromLine > 6.8 && distToGoal > 9.5 && distToGoal < 21.0 && difficulty != .academy {
                action = .shoot(charge: 0.48, finesseCurve: 0, chip: true)
                shotUtility += 0.25
            } else if abs(carrier.position.y) > 4.5 && distToGoal > 11.5 {
                // Finesse curler toward far post!
                let curlSign: Float = (targetCornerY * attackSignX > 0) ? 0.85 : -0.85
                action = .shoot(charge: MathUtil.clamp(0.46 + distToGoal * 0.015, 0.35, 0.82), finesseCurve: curlSign, chip: false)
            } else {
                action = .shoot(charge: MathUtil.clamp(0.50 + distToGoal * 0.016, 0.38, 0.88), finesseCurve: 0, chip: false)
            }
            candidates.append(DecisionOption(utility: shotUtility, moveDir: shotAim, sprint: false, shield: false, action: action))
        }

        // Option B: Progressive Carry / Cut-Inside Dribble / Shielding under pressure
        // Academy holds cautious shape rather than solo-sprinting past lines
        let dribbleAggression: Float = (difficulty == .academy) ? 0.14 : ((difficulty == .club) ? 0.24 : 0.32)
        let dribbleAim: Vec2 = distToGoal < 22.0 ? toGoal.normalized : Vec2(attackSignX, -carrier.position.y * 0.015).normalized
        let spaceAhead = opponents
            .filter { ($0.position - carrier.position.xy).dot(dribbleAim) > 0 }
            .map { $0.position.distance(to: carrier.position.xy + dribbleAim * 3.0) }
            .min() ?? 15.0
        // Under pressure a quick release beats a dribble; in the final third with space, attack the goal.
        let underPressure = nearestDefDist < 2.4
        let dribblingNorm = Float(carrier.definition.attributes.dribbling) / 100.0
        let pressurePenalty: Float = underPressure ? (0.20 - 0.14 * dribblingNorm) : 0.0
        let finalThirdDrive: Float = (distToGoal < 32.0 && spaceAhead > 4.0) ? 0.14 : 0.0
        let dribbleUtility = dribbleAggression + MathUtil.clamp((spaceAhead - 2.8) * 0.10, -0.25, 0.46) - pressurePenalty + finalThirdDrive
        let shouldShield = nearestDefDist < 1.55 && spaceAhead < 2.2
        candidates.append(DecisionOption(
            utility: dribbleUtility,
            moveDir: shouldShield ? -dribbleAim * 0.4 + Vec2(0, carrier.position.y >= 0 ? -0.6 : 0.6) : dribbleAim,
            sprint: difficulty != .academy && spaceAhead > 6.5 && distToGoal > 16.0,
            shield: shouldShield,
            action: nil
        ))

        // Option C..N: Evaluate Pass & Through-Ball Candidates by Travel Time vs Interception Arrival, Pressure, Progression & Offside!
        let oppSecondLastFwdX: Float = {
            let xs = opponents.map { $0.position.x * attackSignX }.sorted(by: >)
            return xs.count >= 2 ? xs[1] : pitch.halfLength
        }()

        // Sort teammates so early options cover nearby outlets while wider option budgets (6/9/12) unlock progressive runners & switches
        let sortedTeammates = teammates.sorted { a, b in
            let progA = (a.position.x - carrier.position.x) * attackSignX
            let progB = (b.position.x - carrier.position.x) * attackSignX
            let scoreA = a.position.distance(to: carrier.position.xy) - progA * 0.42
            let scoreB = b.position.distance(to: carrier.position.xy) - progB * 0.42
            return scoreA < scoreB
        }

        for mate in sortedTeammates {
            let mateFwdX = mate.position.x * attackSignX
            let ballFwdX = observed.ballPosition.x * attackSignX
            // Offside legality check!
            let isOffside = (mateFwdX > 0.05) && (mateFwdX > ballFwdX + 0.12) && (mateFwdX > oppSecondLastFwdX + 0.05)
            if isOffside { continue }

            // 1) Direct Pass to Feet, judged against where the receiver will be when the ball arrives (the engine's
            // assisted aim leads moving receivers the same way)
            let rawPassDist = mate.position.distance(to: carrier.position.xy)
            let rawSpeed: Float = MathUtil.clamp(12.0 + rawPassDist * 0.36, 12.5, 25.0)
            let receiverLead = mate.velocity * (min(1.4, rawPassDist / (rawSpeed * 0.8)) * 0.8)
            let receivePoint = mate.position + (receiverLead.length > 7.0 ? receiverLead.normalized * 7.0 : receiverLead)
            let passVec = receivePoint - carrier.position.xy
            let passDist = passVec.length
            if passDist >= 3.2 && passDist <= 42.0 {
                let passSpeed: Float = MathUtil.clamp(12.0 + passDist * 0.36, 12.5, 25.0)
                let ballTravelTime = passDist / (passSpeed * 0.78) // accounts for turf deceleration
                let passDir = passVec / passDist

                var minInterceptionMargin: Float = 10.0
                var receiverPressure: Float = 0.0
                for opp in opponents {
                    // Closest point on pass segment
                    let t = MathUtil.clamp((opp.position - carrier.position.xy).dot(passDir) / passDist, 0.08, 0.96)
                    let lanePoint = carrier.position.xy + passDir * (t * passDist)
                    let defDistToLane = opp.position.distance(to: lanePoint)
                    let defArrivalTime = 0.18 + defDistToLane / 7.4
                    let ballTimeAtT = ballTravelTime * t
                    minInterceptionMargin = min(minInterceptionMargin, defArrivalTime - ballTimeAtT)

                    let dRec = opp.position.distance(to: receivePoint)
                    if dRec < 5.0 {
                        receiverPressure += (5.0 - dRec) * 0.10
                    }
                }

                let progressionGain = (mateFwdX - (carrier.position.x * attackSignX)) / pitch.halfLength
                let backpassPenalty: Float = (progressionGain < -0.04 && (carrier.position.x * attackSignX) > 6.0) ? 0.32 : 0.0
                let switchBonus: Float = (difficulty != .academy && difficulty != .club && abs(mate.position.y - carrier.position.y) > 20.0 && progressionGain > -0.05 && receiverPressure < 0.15) ? 0.26 : 0.0

                if minInterceptionMargin > -0.05 {
                    let lofted = passDist > 26.5 && minInterceptionMargin < 0.35
                    let charge = MathUtil.clamp((passDist - 4.0) / 28.0, 0.20, 0.92)
                    let safeOutletBonus: Float = (underPressure && minInterceptionMargin > 0.2 && receiverPressure < 0.2) ? 0.16 : 0.0
                    let util = 0.26 + min(0.36, minInterceptionMargin * 0.35) + progressionGain * 1.18 - receiverPressure - backpassPenalty + switchBonus + safeOutletBonus
                    candidates.append(DecisionOption(
                        utility: util,
                        moveDir: passDir,
                        sprint: false,
                        shield: false,
                        action: .pass(charge: charge, lofted: lofted)
                    ))
                }
            }

            // 2) Leading Through-Ball into Open Space (for Pro, Elite, Master & forward runners!)
            if !mate.isGoalkeeper && mateFwdX > -10.0 && difficulty != .academy {
                let leadPoint = Vec2(
                    MathUtil.clamp(mate.position.x + attackSignX * 7.5, -pitch.halfLength + 4.0, attackSignX > 0 ? pitch.halfLength - 4.5 : pitch.halfLength - 4.0),
                    MathUtil.clamp(mate.position.y * 0.88, -pitch.halfWidth + 4.0, pitch.halfWidth - 4.0)
                )
                let leadVec = leadPoint - carrier.position.xy
                let leadDist = leadVec.length
                if leadDist >= 7.0 && leadDist <= 36.0 {
                    let ballTime = leadDist / 16.5
                    let mateTime = mate.position.distance(to: leadPoint) / 8.1
                    let bestOppTime = opponents.map { 0.20 + $0.position.distance(to: leadPoint) / 7.8 }.min() ?? 9.0
                    if mateTime <= ballTime + 0.35 && bestOppTime > max(ballTime, mateTime) + 0.24 {
                        let progression = ((leadPoint.x * attackSignX) - (carrier.position.x * attackSignX)) / pitch.halfLength
                        let util = 0.38 + (bestOppTime - mateTime) * 0.35 + progression * 0.95
                        let charge = MathUtil.clamp((leadDist - 6.0) / 26.0, 0.25, 0.88)
                        candidates.append(DecisionOption(
                            utility: util,
                            moveDir: leadVec.normalized,
                            sprint: false,
                            shield: false,
                            action: .throughBall(charge: charge, lofted: leadDist > 24.0)
                        ))
                    }
                }
            }
        }

        // Limit evaluated candidate count strictly to `difficulty.candidateOptionCount` (2 / 4 / 6 / 9 / 12)!
        let cappedPool = Array(candidates.prefix(max(2, difficulty.candidateOptionCount)))
        guard let chosen = cappedPool.max(by: { $0.utility < $1.utility }) else {
            return PlayerInputState(moveStick: dribbleAim, isSprinting: false)
        }

        var actions: [PlayerActionTrigger] = []
        if let act = chosen.action, onBallDecisionCooldown <= 0 {
            actions.append(act)
            // Decision cadence aligns naturally with perception tier while keeping 0.28s minimum touch composure
            onBallDecisionCooldown = max(0.28, Float(difficulty.observationDelayMs) / 1000.0)
        }

        return PlayerInputState(
            moveStick: chosen.moveDir,
            isSprinting: chosen.sprint,
            isContaining: false,
            isShielding: chosen.shield,
            triggeredActions: actions
        )
    }

    // MARK: - Realistic Physical Goalkeeper AI (Angle Bisection, Selective 1v1 Rush, Foot Set & Reach-Bounded Dive)

    private mutating func generateGoalkeeperInput(
        keeper: AthleteState,
        isBallCarrier: Bool,
        observed: ObservedWorldSnapshot,
        attackSignX: Float,
        pitch: PitchDimensions
    ) -> PlayerInputState {
        let ownGoalSignX = -attackSignX
        let ownGoalCenter = Vec2(ownGoalSignX * pitch.halfLength, 0)

        // GK Distribution when holding/controlling ball
        if isBallCarrier {
            let teammates = observed.athletes.filter { $0.teamIndex == teamIndex && !$0.isGoalkeeper && !$0.isSentOff }
            let opponents = observed.athletes.filter { $0.teamIndex != teamIndex && !$0.isSentOff }
            // Find open fullback/CB for short roll/pass, else driven long kick toward striker
            let openShort = teammates.first { mate in
                let d = mate.position.distance(to: keeper.position.xy)
                guard d > 7.0 && d < 26.0 else { return false }
                let nearestOpp = opponents.map { $0.position.distance(to: mate.position) }.min() ?? 20.0
                return nearestOpp > 6.5
            }

            var actions: [PlayerActionTrigger] = []
            let aimDir: Vec2
            if let shortTarget = openShort {
                aimDir = (shortTarget.position - keeper.position.xy).normalized
                if onBallDecisionCooldown <= 0 {
                    actions.append(.pass(charge: 0.45, lofted: false))
                    onBallDecisionCooldown = 0.45
                }
            } else {
                aimDir = Vec2(attackSignX, 0.08).normalized
                if onBallDecisionCooldown <= 0 {
                    actions.append(.pass(charge: 0.85, lofted: true))
                    onBallDecisionCooldown = 0.55
                }
            }
            return PlayerInputState(moveStick: aimDir * 0.4, isSprinting: false, triggeredActions: actions)
        }

        let ballXY = observed.ballPosition.xy
        let goalToBall = ballXY - ownGoalCenter
        let distGoalToBall = goalToBall.length
        let dirFromGoal = distGoalToBall > 0.1 ? (goalToBall / distGoalToBall) : Vec2(attackSignX, 0)

        // Selective 1v1 Rush: only if opponent is inside 14.5 m breakaway with no recovering defender & ball loose/heavy touch!
        let myDefendersCloser = observed.athletes.contains {
            $0.teamIndex == teamIndex && !$0.isGoalkeeper && !$0.isSentOff &&
            $0.position.distance(to: ownGoalCenter) < distGoalToBall - 0.5
        }
        let sweeperBonus: Float = keeper.definition.traits.contains(.sweeperKeeper) ? 2.8 : 0.0
        let shouldRush1v1 = !myDefendersCloser && distGoalToBall < (12.5 + sweeperBonus) && observed.possessionTeam != teamIndex

        let desiredPos: Vec2
        if shouldRush1v1 {
            desiredPos = Vec2.lerp(ownGoalCenter, ballXY, t: 0.68)
        } else {
            // Bisect shooting angle along arc 1.1 m to 4.4 m off goal line
            let arcDepth = MathUtil.clamp(1.15 + (distGoalToBall / 36.0) * 3.1, 1.05, 4.4)
            let rawPos = ownGoalCenter + dirFromGoal * arcDepth
            desiredPos = Vec2(
                rawPos.x,
                MathUtil.clamp(rawPos.y, -pitch.goalHalfInnerWidth + 0.45, pitch.goalHalfInnerWidth - 0.45)
            )
        }

        let moveDelta = desiredPos - keeper.position.xy
        let moveDist = moveDelta.length
        let stick = moveDist > 0.14 ? (moveDelta / moveDist) * MathUtil.clamp(moveDist / 1.4, 0.25, 1.0) : .zero
        return PlayerInputState(
            moveStick: stick,
            isSprinting: shouldRush1v1 && moveDist > 1.8,
            isContaining: !shouldRush1v1 && distGoalToBall < 24.0,
            isShielding: false,
            triggeredActions: []
        )
    }

    /// Evaluates physical goalkeeper pre-shot foot set (`keeperSet`) and reach-bounded dive impulse (`keeperDive`)!
    public static func evaluateGoalkeeperSetAndDive(
        keeper: inout AthleteState,
        observed: ObservedWorldSnapshot,
        defendingGoalSignX: Float,
        pitch: PitchDimensions
    ) {
        guard keeper.definition.primaryPosition == .goalkeeper && !keeper.isSentOff else { return }
        guard keeper.mode != .keeperDive && keeper.keeperReactionCooldown <= 0 else { return }

        let goalX = defendingGoalSignX * pitch.halfLength
        let ballPos = observed.ballPosition
        let ballVel = observed.ballVelocity

        // Is shot traveling rapidly toward this keeper's goal?
        let speedTowardGoal = ballVel.x * defendingGoalSignX
        if speedTowardGoal > 6.5 {
            let distToLine = abs(goalX - ballPos.x)
            let timeToGoal = distToLine / speedTowardGoal
            if timeToGoal > 0.03 && timeToGoal < 0.72 {
                let predictedY = ballPos.y + ballVel.y * timeToGoal
                let predictedZ = max(0.11, ballPos.z + ballVel.z * timeToGoal - 0.5 * BallState.gravity * timeToGoal * timeToGoal)

                // Only dive for shots threatening goal mouth + margin
                if abs(predictedY) <= pitch.goalHalfInnerWidth + 0.85 && predictedZ <= pitch.goalInnerHeight + 0.65 {
                    let interceptTarget = Vec3(keeper.position.x, predictedY, min(2.45, predictedZ))
                    let delta = interceptTarget - Vec3(keeper.position.x, keeper.position.y, 0.90)
                    let lateralDist = abs(predictedY - keeper.position.y)

                    if lateralDist > 0.52 || predictedZ > 1.75 {
                        // Physical push-off dive strictly bounded by athlete leg power (NO teleportation!)
                        let gkNorm = Float(keeper.definition.attributes.goalkeeping) / 100.0
                        let maxDiveHorizSpeed: Float = 5.2 + 1.9 * gkNorm
                        let maxDiveVertSpeed: Float = 3.2 + 1.3 * gkNorm
                        let neededT = max(0.22, min(0.52, timeToGoal))

                        let vy = MathUtil.clamp((predictedY - keeper.position.y) / neededT, -maxDiveHorizSpeed, maxDiveHorizSpeed)
                        let vz = MathUtil.clamp((predictedZ - 0.85) / neededT + 1.4, 0.4, maxDiveVertSpeed)

                        keeper.mode = .keeperDive
                        keeper.modeTimer = 0.54
                        keeper.keeperDiveTarget = interceptTarget
                        keeper.velocity = Vec3(keeper.velocity.x * 0.3, vy, vz)
                        if delta.xy.lengthSquared > 0.04 {
                            keeper.hipYaw = Vec2(-defendingGoalSignX, 0).angle
                        }
                        return
                    }
                }
            }
        }

        // Pre-shot foot set stance when opponent ball carrier is inside shooting range (<= 22 m)
        let distBallToGoal = abs(goalX - ballPos.x)
        if distBallToGoal < 22.0 && keeper.velocity.xy.length < 1.1 {
            keeper.mode = .keeperSet
        } else if keeper.mode == .keeperSet && distBallToGoal > 25.0 {
            keeper.mode = .idle
        }
    }
}
