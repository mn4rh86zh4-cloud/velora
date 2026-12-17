import Foundation

// MARK: - Match Modes, Phases, Restarts, Events & Statistics

public enum MatchMode: Sendable, Codable, Equatable {
    case trainingSlice1v1                       // First Playable: 1 dribbler, 1 defender, 1 keeper, 1 goal (< 20s diagonal cut & finesse)
    case cushionTurnDrill                       // 3-pass interactive Cushion Turn drill with reception timing aid
    case skillMoveTutorial(SkillMoveID)         // Short playable tutorial per skill move (8 moves)
    case scrimmage3v3                           // 3v3 + Keepers small-sided pitch
    case fullMatch11v11                         // Regulation 105 x 68 m 11v11 match

    public var identifierString: String {
        switch self {
        case .trainingSlice1v1: return "trainingSlice1v1"
        case .cushionTurnDrill: return "cushionTurnDrill"
        case .skillMoveTutorial(let id): return "skillTutorial_\(id.rawValue)"
        case .scrimmage3v3: return "scrimmage3v3"
        case .fullMatch11v11: return "fullMatch11v11"
        }
    }

    public static func fromIdentifier(_ id: String) -> MatchMode {
        if id == "trainingSlice1v1" { return .trainingSlice1v1 }
        if id == "cushionTurnDrill" { return .cushionTurnDrill }
        if id == "scrimmage3v3" { return .scrimmage3v3 }
        if id.hasPrefix("skillTutorial_") {
            let raw = String(id.dropFirst("skillTutorial_".count))
            if let move = SkillMoveID(rawValue: raw) {
                return .skillMoveTutorial(move)
            }
        }
        return .fullMatch11v11
    }
}

public enum MatchPhase: String, Sendable, Codable, Equatable {
    case kickoffReady
    case openPlay
    case deadBallRestart
    case penaltyKickReady
    case penaltyKickLive
    case halfTimeBreak
    case penaltyShootout
    case fullTimeCompleted
}

public enum RestartKind: String, Sendable, Codable, Equatable {
    case kickoff
    case throwIn
    case goalKick
    case cornerKick
    case directFreeKick
    case indirectFreeKickOffside
    case penaltyKick

    /// Law 11: No offside offense if player receives ball directly from goal kick, throw-in, or corner kick!
    public var exemptsFromOffsideOnDirectRelease: Bool {
        switch self {
        case .goalKick, .throwIn, .cornerKick: return true
        default: return false
        }
    }
}

public struct PendingRestartState: Sendable, Codable, Equatable {
    public var kind: RestartKind
    public var awardingTeamIndex: Int
    public var spot: Vec2
    public var takerAthleteIndex: Int
    public var countdownSeconds: Float
}

public struct ActiveAdvantageState: Sendable, Codable, Equatable {
    public var beneficiaryTeamIndex: Int
    public var foulSpot: Vec2
    public var offenderAthleteIndex: Int
    public var remainingSeconds: Float
    public var initialForwardBallX: Float
}

public struct OffsideReleaseRecord: Sendable, Codable, Equatable {
    public var passingTeamIndex: Int
    public var releaseTick: Int
    public var flaggedAthleteIndices: Set<Int>
    public var flaggedPositions: [Int: Vec2]
    /// Athlete who played the ball at release (their own follow-through touch never starts a new phase).
    public var passerAthleteIndex: Int? = nil
}

public struct PenaltyShootoutState: Sendable, Codable, Equatable {
    public var currentKickIndex: Int = 0        // 0..9 for 5 rounds ABAB, 10+ sudden death
    public var kickingTeamIndex: Int = 0
    public var homeResults: [Bool] = []
    public var awayResults: [Bool] = []
    public var kickActiveTimer: Float = 0
    public var currentTakerIndex: Int = 0
    public var currentKeeperIndex: Int = 0
    public var winnerTeamIndex: Int? = nil

    public init() {}

    public var homeScored: Int { homeResults.filter { $0 }.count }
    public var awayScored: Int { awayResults.filter { $0 }.count }
}

public enum MatchBroadcastEventKind: String, Sendable, Codable, Equatable {
    case kickoffWhistle
    case goalScored
    case shotSavedCatch
    case shotSavedParry
    case shotHitWoodwork
    case offsideWhistled
    case foulWhistled
    case advantagePlayed
    case advantagePulledBack
    case yellowCardIssued
    case redCardIssued
    case substitutionMade
    case cornerAwarded
    case goalKickAwarded
    case throwInAwarded
    case penaltyAwarded
    case halfTimeWhistle
    case fullTimeWhistle
    case drillCompleted
}

public struct MatchBroadcastEvent: Sendable, Codable, Equatable {
    public var tick: Int
    public var matchMinute: Int
    public var kind: MatchBroadcastEventKind
    public var teamIndex: Int?
    public var athleteIndex: Int?
    public var detail: String
}

public struct TeamMatchStats: Sendable, Codable, Equatable {
    public var goals: Int = 0
    public var shots: Int = 0
    public var shotsOnTarget: Int = 0
    public var expectedGoals: Float = 0
    public var possessionTicks: Int = 0
    public var passesAttempted: Int = 0
    public var passesCompleted: Int = 0
    public var turnoversLost: Int = 0
    public var tacklesWon: Int = 0
    public var interceptions: Int = 0
    public var foulsCommitted: Int = 0
    public var yellowCards: Int = 0
    public var redCards: Int = 0
    public var offsides: Int = 0
    public var corners: Int = 0
    public var saves: Int = 0

    public init() {}

    public var passCompletionPercent: Float {
        guard passesAttempted > 0 else { return 0 }
        return (Float(passesCompleted) / Float(passesAttempted)) * 100.0
    }
}

public struct QueuedSubstitution: Sendable, Codable, Equatable {
    public var teamIndex: Int
    public var outgoingAthleteIndex: Int
    public var incomingDefinition: PlayerDefinition

    public init(teamIndex: Int, outgoingAthleteIndex: Int, incomingDefinition: PlayerDefinition) {
        self.teamIndex = teamIndex
        self.outgoingAthleteIndex = outgoingAthleteIndex
        self.incomingDefinition = incomingDefinition
    }
}

public struct DrillProgressState: Sendable, Codable, Equatable {
    public var passStepIndex: Int = 0           // 0..2 for 3-pass Cushion Turn drill
    public var crispTurnsCompleted: Int = 0
    public var heavyTouchesCount: Int = 0
    public var elapsedSeconds: Float = 0
    public var isCompleted: Bool = false
    public var targetMoveExecuted: Bool = false
    /// Exposed ONLY during Cushion Turn drill (nil during real matches per brief!)
    public var receptionTimingAidETA: Float? = nil

    public init() {}
}

// MARK: - Complete 60 Hz Match & Training Simulation Engine

public final class MatchEngine: @unchecked Sendable {
    public let mode: MatchMode
    public let pitch: PitchDimensions
    public var weather: PitchWeather
    public let homeClub: ClubDefinition
    public let awayClub: ClubDefinition
    public var homeTactics: TacticalProfile
    public var awayTactics: TacticalProfile
    public var matchDurationMinutes: Int        // 3, 5, or 8 real-time minutes for 90' clock

    // Simulation Clock & RNG
    public var clock: FixedStepClock
    public var rng: DeterministicRNG
    public let initialSeed: UInt64

    // World Entities
    public var ball: BallState
    public var athletes: [AthleteState]
    public var homeBench: [PlayerDefinition]
    public var awayBench: [PlayerDefinition]
    public var leftGoalNet: NetPatchSimulator
    public var rightGoalNet: NetPatchSimulator
    public let skillCatalog: [SkillMoveID: SkillMoveDefinition]

    // Match Clock, Halves, Stoppage & Rules State
    public var halfNumber: Int                  // 1 or 2
    public var elapsedMatchSeconds: Float       // Real simulated play seconds in current half
    public var addedStoppageSeconds: Float      // Dynamic stoppage time accumulated in current half
    public var phase: MatchPhase
    public var pendingRestart: PendingRestartState?
    public var activeAdvantage: ActiveAdvantageState?
    public var offsideRecord: OffsideReleaseRecord?
    public var shootout: PenaltyShootoutState?
    public var drillState: DrillProgressState

    // Possession, Stats & Pass Tracking
    public var possessionTeamIndex: Int?
    public var activePassSenderTeam: Int?
    public var activePassSenderAthlete: Int?
    public var activePassIsExemptFromOffside: Bool
    public var stats: [TeamMatchStats]          // [0: Home, 1: Away]
    public var substitutionsUsed: [Int]         // Max 5 per team
    public var queuedSubstitutions: [QueuedSubstitution]

    // Human Control, Input Buffering, AI & Delayed Observation
    public var humanControlledTeams: Set<Int>   // [0] for single-player, [] for AI-vs-AI benchmark!
    public var controlledAthleteIndex: [Int]    // Active user cursor per team [homeCursor, awayCursor]
    public var actionBuffers: [ActionInputBuffer]
    public var touchGuard: PossessionTouchGuard
    public var observationBuffer: WorldObservationBuffer
    public var homeAI: TeamAIController
    public var awayAI: TeamAIController

    // Inspection, Debug Contact Markers & Broadcast Events
    public var debugMarkersEnabled: Bool
    public var recentContactMarkers: [ContactMarker]
    public var events: [MatchBroadcastEvent]

    public init(
        mode: MatchMode,
        homeClub: ClubDefinition,
        awayClub: ClubDefinition,
        skillMoves: [SkillMoveDefinition],
        difficulty: AIDifficulty = .pro,
        homeAIDifficultyOverride: AIDifficulty? = nil,
        humanControlledTeams: Set<Int> = [0],
        weather: PitchWeather = .floodlitClear,
        matchDurationMinutes: Int = 5,
        seed: UInt64 = 0x56454C4F52413236
    ) {
        self.mode = mode
        self.pitch = (mode == .scrimmage3v3) ? .compact3v3 : .regulation11v11
        self.weather = weather
        self.homeClub = homeClub
        self.awayClub = awayClub
        self.homeTactics = homeClub.defaultTactics
        self.awayTactics = awayClub.defaultTactics
        self.matchDurationMinutes = [3, 5, 8].contains(matchDurationMinutes) ? matchDurationMinutes : 5
        self.clock = FixedStepClock()
        self.initialSeed = seed
        self.rng = DeterministicRNG(seed: seed)
        self.ball = BallState()
        self.athletes = []
        self.homeBench = homeClub.roster.filter { !$0.isStarter }
        self.awayBench = awayClub.roster.filter { !$0.isStarter }
        self.leftGoalNet = NetPatchSimulator()
        self.rightGoalNet = NetPatchSimulator()

        var dict: [SkillMoveID: SkillMoveDefinition] = [:]
        for m in skillMoves { dict[m.id] = m }
        self.skillCatalog = dict

        self.halfNumber = 1
        self.elapsedMatchSeconds = 0
        self.addedStoppageSeconds = 4.0
        self.phase = .openPlay
        self.pendingRestart = nil
        self.activeAdvantage = nil
        self.offsideRecord = nil
        self.shootout = nil
        self.drillState = DrillProgressState()
        self.possessionTeamIndex = 0
        self.activePassSenderTeam = nil
        self.activePassSenderAthlete = nil
        self.activePassIsExemptFromOffside = false
        self.stats = [TeamMatchStats(), TeamMatchStats()]
        self.substitutionsUsed = [0, 0]
        self.queuedSubstitutions = []
        self.humanControlledTeams = humanControlledTeams
        self.controlledAthleteIndex = [0, 0]
        self.actionBuffers = [ActionInputBuffer(), ActionInputBuffer()]
        self.touchGuard = PossessionTouchGuard(initialContext: .attacking)
        self.observationBuffer = WorldObservationBuffer()
        self.homeAI = TeamAIController(teamIndex: 0, difficulty: homeAIDifficultyOverride ?? difficulty)
        self.awayAI = TeamAIController(teamIndex: 1, difficulty: difficulty)
        self.debugMarkersEnabled = (mode != .fullMatch11v11)
        self.recentContactMarkers = []
        self.events = []

        setupInitialEntitiesAndScenario()
    }

    /// Attacking X sign for `teamIndex` (+1 attacks Right +X goal; -1 attacks Left -X goal)
    public func attackSignX(forTeam teamIndex: Int) -> Float {
        if mode != .fullMatch11v11 {
            return teamIndex == 0 ? 1.0 : -1.0
        }
        let homeAttacksRight = (halfNumber == 1)
        if teamIndex == 0 {
            return homeAttacksRight ? 1.0 : -1.0
        } else {
            return homeAttacksRight ? -1.0 : 1.0
        }
    }

    public var halfDurationRealSeconds: Float {
        Float(matchDurationMinutes * 60) * 0.5
    }

    /// Displayed 0'..90'+ broadcast match minute
    public var displayMatchMinute: Int {
        let halfProgress = MathUtil.clamp(elapsedMatchSeconds / max(1.0, halfDurationRealSeconds), 0, 1.25)
        let base = (halfNumber == 1) ? 0 : 45
        return base + Int(floor(halfProgress * 45.0))
    }

    // MARK: - Instant Reset & Scenario Setup (1v1 Slice, Cushion Drill, 8 Skill Tutorials, 3v3, 11v11)

    public func instantReset() {
        clock.reset()
        rng = DeterministicRNG(seed: initialSeed)
        leftGoalNet = NetPatchSimulator()
        rightGoalNet = NetPatchSimulator()
        recentContactMarkers.removeAll(keepingCapacity: true)
        events.removeAll(keepingCapacity: true)
        observationBuffer.clear()
        actionBuffers = [ActionInputBuffer(), ActionInputBuffer()]
        activeAdvantage = nil
        offsideRecord = nil
        pendingRestart = nil
        shootout = nil
        drillState = DrillProgressState()
        halfNumber = 1
        elapsedMatchSeconds = 0
        addedStoppageSeconds = 4.0
        stats = [TeamMatchStats(), TeamMatchStats()]
        setupInitialEntitiesAndScenario()
    }

    private func setupInitialEntitiesAndScenario() {
        athletes.removeAll(keepingCapacity: true)
        let homeStarters = homeClub.roster.filter(\.isStarter)
        let awayStarters = awayClub.roster.filter(\.isStarter)

        switch mode {
        case .trainingSlice1v1:
            // First Playable: 1 dribbler (winger/striker), 1 defender (CB), 1 keeper (GK) and +X goal!
            // User receives an incoming diagonal pass, cuts inside and bends a shot around the keeper in < 20s!
            let dribblerDef = homeStarters.first { $0.primaryPosition == .winger && $0.preferredFoot == .right }
                ?? homeStarters.last!
            let defenderDef = awayStarters.first { $0.primaryPosition == .centerBack } ?? awayStarters[2]
            let keeperDef = awayStarters.first { $0.primaryPosition == .goalkeeper } ?? awayStarters[0]

            let dribbler = AthleteState(
                index: 0,
                teamIndex: 0,
                slotIndex: 8,
                definition: dribblerDef,
                spawnPosition: Vec2(25.5, 13.5), // Left half-space/wing ready to cut inside onto right foot!
                facingYaw: -0.35
            )
            let defender = AthleteState(
                index: 1,
                teamIndex: 1,
                slotIndex: 2,
                definition: defenderDef,
                spawnPosition: Vec2(33.5, 9.2),
                facingYaw: .pi
            )
            let keeper = AthleteState(
                index: 2,
                teamIndex: 1,
                slotIndex: 0,
                definition: keeperDef,
                spawnPosition: Vec2(pitch.halfLength - 1.4, 0.8),
                facingYaw: .pi
            )
            athletes = [dribbler, defender, keeper]
            controlledAthleteIndex = [0, 1]
            possessionTeamIndex = 0
            phase = .openPlay

            // Launch crisp incoming diagonal feeder pass toward dribbler's stride (~1.05 s arrival)!
            ball.reset(
                at: Vec3(14.5, 2.0, BallState.radius),
                velocity: Vec3(10.8, 10.6, 0.25),
                spin: Vec3(0, 22.0, -4.0)
            )
            ball.lastTouchTeamIndex = 0

        case .cushionTurnDrill:
            // Teach Cushion Turn with a 3-pass drill, with reception timing ring aid!
            let playerDef = homeStarters.first { $0.primaryPosition == .centralMid } ?? homeStarters.last!
            let defenderDef = awayStarters.first { $0.primaryPosition == .defensiveMid } ?? awayStarters[2]
            let keeperDef = awayStarters.first { $0.primaryPosition == .goalkeeper } ?? awayStarters[0]

            athletes = [
                AthleteState(index: 0, teamIndex: 0, slotIndex: 7, definition: playerDef, spawnPosition: Vec2(22.0, 0.0), facingYaw: .pi),
                AthleteState(index: 1, teamIndex: 1, slotIndex: 5, definition: defenderDef, spawnPosition: Vec2(27.5, -1.8), facingYaw: .pi),
                AthleteState(index: 2, teamIndex: 1, slotIndex: 0, definition: keeperDef, spawnPosition: Vec2(pitch.halfLength - 1.3, 0.0), facingYaw: .pi)
            ]
            controlledAthleteIndex = [0, 1]
            possessionTeamIndex = 0
            phase = .openPlay
            launchNextCushionDrillPass(stepIndex: 0)

        case .skillMoveTutorial(_):
            let dribblerDef = homeStarters.first { $0.skillStars >= 4 } ?? homeStarters.last!
            let defenderDef = awayStarters.first { $0.primaryPosition == .centerBack } ?? awayStarters[2]
            let keeperDef = awayStarters.first { $0.primaryPosition == .goalkeeper } ?? awayStarters[0]

            athletes = [
                AthleteState(index: 0, teamIndex: 0, slotIndex: 9, definition: dribblerDef, spawnPosition: Vec2(24.0, 2.5), facingYaw: 0.0),
                AthleteState(index: 1, teamIndex: 1, slotIndex: 2, definition: defenderDef, spawnPosition: Vec2(31.5, 2.2), facingYaw: .pi),
                AthleteState(index: 2, teamIndex: 1, slotIndex: 0, definition: keeperDef, spawnPosition: Vec2(pitch.halfLength - 1.3, 0.0), facingYaw: .pi)
            ]
            controlledAthleteIndex = [0, 1]
            possessionTeamIndex = 0
            phase = .openPlay
            ball.reset(at: Vec3(24.65, 2.5, BallState.radius), velocity: Vec3(2.2, 0, 0))
            ball.lastTouchAthleteIndex = 0
            ball.lastTouchTeamIndex = 0

        case .scrimmage3v3:
            // 3v3 + Both Keepers (4 per team = 8 athletes) on compact 52 x 36 m pitch!
            let hGK = homeStarters.first { $0.primaryPosition == .goalkeeper }!
            let hField = Array(homeStarters.filter(\.primaryPosition.isOutfield).suffix(3))
            let aGK = awayStarters.first { $0.primaryPosition == .goalkeeper }!
            let aField = Array(awayStarters.filter(\.primaryPosition.isOutfield).suffix(3))

            let homeCoords: [Vec2] = [Vec2(-pitch.halfLength + 1.2, 0), Vec2(-9.0, 0), Vec2(-2.0, 8.5), Vec2(-1.5, -8.5)]
            let awayCoords: [Vec2] = [Vec2(pitch.halfLength - 1.2, 0), Vec2(10.0, 0), Vec2(4.0, 8.0), Vec2(4.0, -8.0)]
            let slots = [0, 5, 8, 9]

            for i in 0..<4 {
                let def = (i == 0) ? hGK : hField[i - 1]
                athletes.append(AthleteState(index: athletes.count, teamIndex: 0, slotIndex: slots[i], definition: def, spawnPosition: homeCoords[i], facingYaw: 0))
            }
            for i in 0..<4 {
                let def = (i == 0) ? aGK : aField[i - 1]
                athletes.append(AthleteState(index: athletes.count, teamIndex: 1, slotIndex: slots[i], definition: def, spawnPosition: awayCoords[i], facingYaw: .pi))
            }
            controlledAthleteIndex = [2, 5]
            possessionTeamIndex = 0
            phase = .openPlay
            ball.reset(at: Vec3(-1.4, 8.2, BallState.radius))
            ball.lastTouchAthleteIndex = 2
            ball.lastTouchTeamIndex = 0

        case .fullMatch11v11:
            spawnFull11v11Formation(kickoffTeamIndex: 0)
        }

        // Seed delayed observation buffer so tick 0 has valid observed state
        let initialSnap = captureObservedSnapshot(tick: 0)
        for _ in 0..<40 {
            observationBuffer.record(initialSnap)
        }
    }

    private func launchNextCushionDrillPass(stepIndex: Int) {
        let angles: [(start: Vec2, vel: Vec2)] = [
            (Vec2(12.0, -9.5), Vec2(9.2, 8.8)),
            (Vec2(13.5, 10.2), Vec2(8.8, -9.4)),
            (Vec2(14.0, -8.0), Vec2(9.8, 7.6))
        ]
        let cfg = angles[stepIndex % angles.count]
        athletes[0].position = Vec3(22.0, 0.0, 0)
        athletes[0].velocity = .zero
        athletes[1].position = Vec3(26.5, (stepIndex % 2 == 0) ? -2.2 : 2.2, 0)
        athletes[1].velocity = .zero
        ball.reset(at: Vec3(cfg.start, z: BallState.radius), velocity: Vec3(cfg.vel, z: 0.20))
        ball.lastTouchTeamIndex = 0
    }

    /// Lines both teams up for a kickoff. The first kickoff of a match builds each eleven from the club's starters,
    /// placing every starter in the formation slot that fits them (goalkeeper in slot 0) whatever order the roster
    /// lists them in. Later kickoffs (after a goal, at half-time, scenario starts) keep whoever is on the pitch:
    /// substitutes stay on, sent-off players stay off, stamina and bookings carry over.
    private func spawnFull11v11Formation(kickoffTeamIndex: Int, staminaRecovery: Float = 0) {
        let onPitch = athletes
        athletes.removeAll(keepingCapacity: true)
        let homeStarters = SquadLineupBuilder.arrange(Array(homeClub.roster.filter(\.isStarter).prefix(11)), formation: homeTactics.formation)
        let awayStarters = SquadLineupBuilder.arrange(Array(awayClub.roster.filter(\.isStarter).prefix(11)), formation: awayTactics.formation)

        for (teamIdx, starters) in [(0, homeStarters), (1, awayStarters)] {
            let tactics = (teamIdx == 0) ? homeTactics : awayTactics
            let anchors = tactics.formation.anchors
            let atkSign = attackSignX(forTeam: teamIdx)
            let facing: Float = atkSign > 0 ? 0.0 : .pi
            // The striker (slot 9) takes kickoffs unless sent off; then the next forward-most player still on
            let sentOffSlots = Set(onPitch.filter { $0.teamIndex == teamIdx && $0.isSentOff }.map(\.slotIndex))
            let takerSlot = [9, 10, 8, 7, 6, 5, 4, 3, 2, 1].first { !sentOffSlots.contains($0) } ?? 9

            for slot in 0..<min(11, starters.count) {
                let anchor = anchors[slot]
                // At kickoff, keep everyone in their own half!
                var fwdMeters = anchor.xNorm * pitch.halfLength
                if slot > 0 {
                    fwdMeters = min(-1.5, fwdMeters * 0.72 - 6.0)
                }
                var latMeters = anchor.yNorm * pitch.halfWidth * 0.72 * atkSign
                // Kickoff taker stands at center spot
                if teamIdx == kickoffTeamIndex && slot == takerSlot {
                    fwdMeters = -0.35
                    latMeters = 0.0
                } else if teamIdx != kickoffTeamIndex && fwdMeters > -9.3 && abs(latMeters) < 9.3 {
                    fwdMeters = -9.6
                }

                let worldPos = Vec2(fwdMeters * atkSign, latMeters)
                let carried = onPitch.first { $0.teamIndex == teamIdx && $0.slotIndex == slot }
                let staysOff = carried?.isSentOff ?? false
                var athlete = AthleteState(
                    index: athletes.count,
                    teamIndex: teamIdx,
                    slotIndex: slot,
                    definition: carried?.definition ?? starters[slot],
                    // A sent-off player is rebuilt where he already is (off the pitch), pose included
                    spawnPosition: staysOff ? (carried?.position.xy ?? worldPos) : worldPos,
                    facingYaw: facing
                )
                if let previous = carried {
                    athlete.stamina = min(1.0, previous.stamina + staminaRecovery)
                    athlete.yellowCards = previous.yellowCards
                    athlete.isSentOff = previous.isSentOff
                }
                athletes.append(athlete)
            }
        }

        func kickoffTaker(team: Int) -> Int? {
            for slot in [9, 10, 8, 7, 6, 5, 4, 3, 2, 1] {
                if let a = athletes.first(where: { $0.teamIndex == team && $0.slotIndex == slot && !$0.isSentOff }) {
                    return a.index
                }
            }
            return nil
        }
        let homeTaker = kickoffTaker(team: 0) ?? 9
        let awayTaker = kickoffTaker(team: 1) ?? 20
        controlledAthleteIndex = [homeTaker, awayTaker]
        possessionTeamIndex = kickoffTeamIndex
        ball.reset(at: Vec3(0, 0, BallState.radius))
        phase = .kickoffReady
        pendingRestart = PendingRestartState(
            kind: .kickoff,
            awardingTeamIndex: kickoffTeamIndex,
            spot: .zero,
            takerAthleteIndex: kickoffTeamIndex == 0 ? homeTaker : awayTaker,
            countdownSeconds: 0.35
        )
    }

    // MARK: - Substitutions (Up to 5 Per Team)

    @discardableResult
    public func queueSubstitution(teamIndex: Int, outgoingAthleteIndex: Int, incomingPlayerID: String) -> Bool {
        guard teamIndex == 0 || teamIndex == 1 else { return false }
        guard substitutionsUsed[teamIndex] + queuedSubstitutions.filter({ $0.teamIndex == teamIndex }).count < 5 else {
            return false
        }
        guard athletes.indices.contains(outgoingAthleteIndex),
              athletes[outgoingAthleteIndex].teamIndex == teamIndex,
              !athletes[outgoingAthleteIndex].isSentOff else {
            return false
        }
        let bench = (teamIndex == 0) ? homeBench : awayBench
        guard let incoming = bench.first(where: { $0.id == incomingPlayerID }) else { return false }
        // Don't sub outfielder for GK or vice versa
        guard incoming.primaryPosition.isOutfield == athletes[outgoingAthleteIndex].definition.primaryPosition.isOutfield else {
            return false
        }
        queuedSubstitutions.append(QueuedSubstitution(
            teamIndex: teamIndex,
            outgoingAthleteIndex: outgoingAthleteIndex,
            incomingDefinition: incoming
        ))
        return true
    }

    private func applyQueuedSubstitutions(tick: Int) {
        guard !queuedSubstitutions.isEmpty else { return }
        for sub in queuedSubstitutions {
            guard substitutionsUsed[sub.teamIndex] < 5 else { continue }
            let idx = sub.outgoingAthleteIndex
            guard athletes.indices.contains(idx) else { continue }
            let oldPos = athletes[idx].position.xy
            let oldYaw = athletes[idx].hipYaw
            let slot = athletes[idx].slotIndex
            let outgoingDef = athletes[idx].definition

            athletes[idx] = AthleteState(
                index: idx,
                teamIndex: sub.teamIndex,
                slotIndex: slot,
                definition: sub.incomingDefinition,
                spawnPosition: oldPos,
                facingYaw: oldYaw
            )
            substitutionsUsed[sub.teamIndex] += 1
            addedStoppageSeconds += 1.2

            if sub.teamIndex == 0 {
                homeBench.removeAll { $0.id == sub.incomingDefinition.id }
            } else {
                awayBench.removeAll { $0.id == sub.incomingDefinition.id }
            }

            events.append(MatchBroadcastEvent(
                tick: tick,
                matchMinute: displayMatchMinute,
                kind: .substitutionMade,
                teamIndex: sub.teamIndex,
                athleteIndex: idx,
                detail: "\(sub.incomingDefinition.displayShortName) ON for \(outgoingDef.displayShortName)"
            ))
        }
        queuedSubstitutions.removeAll()
    }

    // MARK: - Directional Defender Switching (Favors Defenders Between Ball and Own Goal!)

    @discardableResult
    public func switchControlledDefender(teamIndex: Int, directionHint: Vec2?) -> Int {
        let ownGoal = Vec2(-attackSignX(forTeam: teamIndex) * pitch.halfLength, 0)
        let ballXY = ball.position.xy
        let currentIdx = controlledAthleteIndex[teamIndex]
        let candidates = athletes.filter {
            $0.teamIndex == teamIndex &&
            $0.definition.primaryPosition.isOutfield &&
            !$0.isSentOff &&
            $0.index != currentIdx
        }
        guard !candidates.isEmpty else { return currentIdx }

        let currentPos = athletes.indices.contains(currentIdx) ? athletes[currentIdx].position.xy : ballXY
        let ballToGoal = (ownGoal - ballXY)
        let ballToGoalDist = max(0.1, ballToGoal.length)
        let ballToGoalDir = ballToGoal / ballToGoalDist

        let best = candidates.max { a, b in
            scoreSwitchCandidate(a, currentPos: currentPos, ballXY: ballXY, ballToGoalDir: ballToGoalDir, ballToGoalDist: ballToGoalDist, hint: directionHint) <
            scoreSwitchCandidate(b, currentPos: currentPos, ballXY: ballXY, ballToGoalDir: ballToGoalDir, ballToGoalDist: ballToGoalDist, hint: directionHint)
        }

        if let best = best {
            controlledAthleteIndex[teamIndex] = best.index
            actionBuffers[teamIndex].clear()
            return best.index
        }
        return currentIdx
    }

    private func scoreSwitchCandidate(
        _ candidate: AthleteState,
        currentPos: Vec2,
        ballXY: Vec2,
        ballToGoalDir: Vec2,
        ballToGoalDist: Float,
        hint: Vec2?
    ) -> Float {
        let dBall = candidate.position.xy.distance(to: ballXY)
        var score = -dBall

        // Goal-side bonus: strongly favors defenders positioned between ball and own goal!
        let rel = candidate.position.xy - ballXY
        let proj = rel.dot(ballToGoalDir)
        let perp = abs(rel.cross(ballToGoalDir))
        if proj > -0.5 && proj < ballToGoalDist {
            score += 6.5 - min(4.5, perp * 0.25)
        }

        // Directional flick bonus
        if let hint = hint, hint.lengthSquared > 0.08 {
            let hintNorm = hint.normalized
            let fromCurrent = candidate.position.xy - currentPos
            let distFromCurrent = fromCurrent.length
            if distFromCurrent > 0.3 {
                let align = (fromCurrent / distFromCurrent).dot(hintNorm)
                score += align * 11.0 - distFromCurrent * 0.15
            }
        }
        return score
    }

    // MARK: - Main Fixed 60 Hz Simulation Step

    /// Advances variable display frame time through fixed 60 Hz accumulator and returns render interpolation snapshot.
    public func advanceDisplayFrame(
        frameDeltaSeconds: Double,
        humanInputsByTeam: [Int: PlayerInputState]
    ) -> InterpolatedRenderSnapshot {
        let alpha = clock.advance(frameDeltaSeconds: frameDeltaSeconds) { tick in
            self.stepFixedTick(tick: tick, humanInputsByTeam: humanInputsByTeam)
        }
        return makeInterpolatedSnapshot(alpha: alpha)
    }

    /// Executes exactly one 60 Hz simulation tick (`dt = 1/60 s`).
    public func stepFixedTick(
        tick: Int,
        humanInputsByTeam: [Int: PlayerInputState] = [:]
    ) {
        let dt = FixedStepClock.fixedDt
        if phase == .fullTimeCompleted { return }

        // Keep marker ring buffer compact (last 180 markers)
        if recentContactMarkers.count > 180 {
            recentContactMarkers.removeFirst(recentContactMarkers.count - 120)
        }

        // Record current world snapshot into delayed-observation buffer
        observationBuffer.record(captureObservedSnapshot(tick: tick))

        // Step goal net spring meshes
        leftGoalNet.step(dt: dt)
        rightGoalNet.step(dt: dt)

        // Handle Penalty Shootout mode separately if active
        if phase == .penaltyShootout {
            stepPenaltyShootoutTick(tick: tick, dt: dt, humanInputsByTeam: humanInputsByTeam)
            return
        }

        // Handle Half-Time Transition
        if phase == .halfTimeBreak {
            if var restart = pendingRestart {
                restart.countdownSeconds -= dt
                if restart.countdownSeconds <= 0 {
                    halfNumber = 2
                    elapsedMatchSeconds = 0
                    addedStoppageSeconds = 4.0
                    applyQueuedSubstitutions(tick: tick)
                    spawnFull11v11Formation(kickoffTeamIndex: 1, staminaRecovery: 0.3) // half-time rest
                } else {
                    pendingRestart = restart
                }
            }
            return
        }

        // Handle Dead-Ball Restarts & Kickoffs
        if phase == .kickoffReady || phase == .deadBallRestart || phase == .penaltyKickReady {
            stepPendingRestartTick(tick: tick, dt: dt, humanInputsByTeam: humanInputsByTeam)
            return
        }

        // Open Play / Live Penalty Tick
        if mode == .fullMatch11v11 {
            elapsedMatchSeconds += dt
        } else {
            drillState.elapsedSeconds += dt
        }

        // Determine nearest ball carrier & possession updates
        updatePossessionAndPassCompletion(tick: tick)

        // Update PossessionTouchGuard context for human team 0
        if humanControlledTeams.contains(0) {
            let newCtx: PossessionTouchGuard.ControlContext = (possessionTeamIndex == 0) ? .attacking : .defending
            touchGuard.notifyPossessionContext(newCtx)
        }

        // Update Cushion Turn drill reception ETA timing aid (STRICTLY nil in real matches!)
        updateModeSpecificDrillsPreStep(tick: tick, dt: dt)

        // Step Referee Advantage window if active
        stepAdvantageWindow(tick: tick, dt: dt)

        // Update AI controllers using ONLY their delayed world observations!
        let matchNorm = MathUtil.clamp(
            (Float(halfNumber - 1) * halfDurationRealSeconds + elapsedMatchSeconds) / max(1.0, 2.0 * halfDurationRealSeconds),
            0, 1
        )
        homeAI.humanCursorIndex = humanControlledTeams.contains(0) ? controlledAthleteIndex[0] : nil
        awayAI.humanCursorIndex = humanControlledTeams.contains(1) ? controlledAthleteIndex[1] : nil
        if let homeObs = observationBuffer.delayedSnapshot(delayTicks: homeAI.difficulty.observationDelayTicks) {
            let effHomeTac = homeAI.effectiveTactics(base: homeTactics, myGoals: stats[0].goals, oppGoals: stats[1].goals, matchProgressNormalized: matchNorm)
            homeAI.updateTacticalStateAndRoles(dt: dt, tick: tick, observed: homeObs, tactics: effHomeTac, attackSignX: attackSignX(forTeam: 0), pitch: pitch)
        }
        if let awayObs = observationBuffer.delayedSnapshot(delayTicks: awayAI.difficulty.observationDelayTicks) {
            let effAwayTac = awayAI.effectiveTactics(base: awayTactics, myGoals: stats[1].goals, oppGoals: stats[0].goals, matchProgressNormalized: matchNorm)
            awayAI.updateTacticalStateAndRoles(dt: dt, tick: tick, observed: awayObs, tactics: effAwayTac, attackSignX: attackSignX(forTeam: 1), pitch: pitch)
        }

        // Gather per-athlete inputs (Human cursor + AI teammates & AI opponents)
        let carrierIdx = findCurrentCarrierAthleteIndex()
        // Auto-switch human cursor to receiver when friendly teammate takes control of ball
        if let cIdx = carrierIdx {
            let cTeam = athletes[cIdx].teamIndex
            if controlledAthleteIndex[cTeam] != cIdx {
                controlledAthleteIndex[cTeam] = cIdx
            }
        }

        for i in athletes.indices {
            if athletes[i].isSentOff { continue }
            let teamIdx = athletes[i].teamIndex
            let isHumanCursor = humanControlledTeams.contains(teamIdx) && (controlledAthleteIndex[teamIdx] == i)

            let input: PlayerInputState
            if isHumanCursor {
                input = humanInputsByTeam[teamIdx] ?? .neutral
            } else if teamIdx == 0, let obs = observationBuffer.delayedSnapshot(delayTicks: homeAI.difficulty.observationDelayTicks) {
                input = homeAI.generateAthleteInput(
                    for: athletes[i],
                    isBallCarrier: carrierIdx == i,
                    observed: obs,
                    attackSignX: attackSignX(forTeam: 0),
                    pitch: pitch,
                    rng: &rng
                )
            } else if let obs = observationBuffer.delayedSnapshot(delayTicks: awayAI.difficulty.observationDelayTicks) {
                input = awayAI.generateAthleteInput(
                    for: athletes[i],
                    isBallCarrier: carrierIdx == i,
                    observed: obs,
                    attackSignX: attackSignX(forTeam: 1),
                    pitch: pitch,
                    rng: &rng
                )
            } else {
                input = .neutral
            }

            // Goalkeeper pre-shot set & reach-bounded dive evaluation (from delayed observation!)
            if athletes[i].definition.primaryPosition == .goalkeeper {
                let delay = (teamIdx == 0) ? homeAI.difficulty.observationDelayTicks : awayAI.difficulty.observationDelayTicks
                if let gkObs = observationBuffer.delayedSnapshot(delayTicks: delay) {
                    TeamAIController.evaluateGoalkeeperSetAndDive(
                        keeper: &athletes[i],
                        observed: gkObs,
                        defendingGoalSignX: -attackSignX(forTeam: teamIdx),
                        pitch: pitch
                    )
                }
            }

            // Process discrete actions + 100ms action buffer for human/AI
            processAthleteActions(athleteIndex: i, input: input, isHumanCursor: isHumanCursor, tick: tick)

            // Step athlete kinematics, mandatory braking step, gait & 2-bone leg IK
            athletes[i].stepKinematicsAndIK(
                dt: dt,
                moveInput: input.moveStick,
                isSprinting: input.isSprinting,
                isContaining: input.isContaining,
                isShielding: input.isShielding,
                ballPosition: ball.position,
                pitch: pitch,
                tick: tick,
                emitPlantedFootMarkers: debugMarkersEnabled && (i == 0),
                markers: &recentContactMarkers
            )

            // Step active skill move
            if athletes[i].activeSkill != nil {
                athletes[i].stepActiveSkillMove(dt: dt, ball: &ball, tick: tick, markers: &recentContactMarkers)
            }

            // Step active kick swing
            if athletes[i].activeKick != nil {
                let kickKind = athletes[i].activeKick?.kind
                let didStrike = athletes[i].stepActiveKick(dt: dt, ball: &ball, rng: &rng, tick: tick, markers: &recentContactMarkers)
                if didStrike, let kKind = kickKind {
                    recordKickReleasedStatsAndOffside(strikerIndex: i, kind: kKind, exemptOffside: false, tick: tick)
                }
            }

            // Signature Mechanic: Cushion Turn reception check + Individual-touch dribbling!
            if athletes[i].activeKick == nil && athletes[i].activeSkill == nil && athletes[i].definition.primaryPosition.isOutfield || (carrierIdx == i) {
                if let cushionQuality = athletes[i].attemptCushionTurnOrFirstTouch(
                    ball: &ball,
                    moveInput: input.moveStick,
                    isSprinting: input.isSprinting,
                    tick: tick,
                    markers: &recentContactMarkers
                ) {
                    onCushionTurnExecuted(athleteIndex: i, quality: cushionQuality, tick: tick)
                } else {
                    athletes[i].stepDribbleTouches(
                        ball: &ball,
                        moveInput: input.moveStick,
                        isSprinting: input.isSprinting,
                        tick: tick,
                        markers: &recentContactMarkers
                    )
                }
            }
        }

        // Resolve Athlete-vs-Athlete Physical Shoulder Challenges, Standing Tackles, Slide Tackles & Fouls!
        resolvePhysicalDuelsTacklesAndFouls(tick: tick)

        // Resolve Goalkeeper Physical Catch vs Parry Saves!
        for i in athletes.indices where athletes[i].definition.primaryPosition == .goalkeeper && !athletes[i].isSentOff {
            let defSign = -attackSignX(forTeam: athletes[i].teamIndex)
            if let saveKind = athletes[i].attemptGoalkeeperSave(
                ball: &ball,
                weather: weather,
                defendingGoalSignX: defSign,
                tick: tick,
                markers: &recentContactMarkers
            ) {
                stats[athletes[i].teamIndex].saves += 1
                events.append(MatchBroadcastEvent(
                    tick: tick,
                    matchMinute: displayMatchMinute,
                    kind: saveKind == .keeperSaveCatch ? .shotSavedCatch : .shotSavedParry,
                    teamIndex: athletes[i].teamIndex,
                    athleteIndex: i,
                    detail: saveKind == .keeperSaveCatch ? "Clean Catch" : "Parried Save"
                ))
            }
        }

        // Build moving limb capsules for swept ball-vs-defender physical blocking
        var limbCapsules: [(athleteIndex: Int, teamIndex: Int, capsule: Capsule3D)] = []
        limbCapsules.reserveCapacity(athletes.count * 3)
        for i in athletes.indices where !athletes[i].isSentOff {
            let caps = athletes[i].collisionCapsules(includeKeeperHands: false)
            for c in caps {
                limbCapsules.append((i, athletes[i].teamIndex, c))
            }
        }

        // Step Independent 3D Ball Aerodynamics & Swept Collisions
        let prevTouchTeam = ball.lastTouchTeamIndex
        var goalCrossings: [(signX: Float, crossPos: Vec3)] = []
        let markerCountBeforeBall = recentContactMarkers.count

        ball.step(
            dt: dt,
            pitch: pitch,
            weather: weather,
            limbCapsules: limbCapsules,
            leftGoalNet: &leftGoalNet,
            rightGoalNet: &rightGoalNet,
            tick: tick,
            markers: &recentContactMarkers,
            goalLineCrossings: &goalCrossings
        )

        // Check new markers from ball step (woodwork / defender block interception)
        if recentContactMarkers.count > markerCountBeforeBall {
            for m in recentContactMarkers[markerCountBeforeBall..<recentContactMarkers.count] {
                if m.kind == .goalpostOrBar {
                    events.append(MatchBroadcastEvent(tick: tick, matchMinute: displayMatchMinute, kind: .shotHitWoodwork, teamIndex: ball.lastTouchTeamIndex, athleteIndex: ball.lastTouchAthleteIndex, detail: "Struck woodwork"))
                } else if m.kind == .limbBlock, let blockerID = m.athleteID {
                    let blockerTeam = athletes[blockerID].teamIndex
                    if prevTouchTeam != nil && prevTouchTeam != blockerTeam {
                        stats[blockerTeam].interceptions += 1
                    }
                }
            }
        }

        // Check Offside Involvement (whistled ONLY when flagged player touches or challenges for ball!)
        if checkOffsideInvolvementAndWhistle(tick: tick) {
            return
        }

        // Check Full-Ball Goal Line Crossings & Touchline/Goal-Line Out-of-Play Boundaries
        if evaluateGoalAndBoundaryLines(goalCrossings: goalCrossings, tick: tick) {
            return
        }

        // Check Half-Time & Full-Time Whistle in 11v11 (only blows when ball is in safe neutral zone!)
        if mode == .fullMatch11v11 {
            evaluateHalfAndFullTimeClock(tick: tick)
        }
    }

    // MARK: - Action Dispatch & 100ms Action Input Buffer

    private func processAthleteActions(
        athleteIndex: Int,
        input: PlayerInputState,
        isHumanCursor: Bool,
        tick: Int
    ) {
        let teamIdx = athletes[athleteIndex].teamIndex

        for act in input.triggeredActions {
            switch act {
            case .cancelAction:
                _ = athletes[athleteIndex].tryCancelSkillMove()
                if isHumanCursor { actionBuffers[teamIdx].clear() }

            case .switchDefender(let hint):
                if isHumanCursor {
                    _ = switchControlledDefender(teamIndex: teamIdx, directionHint: hint)
                }

            case .standingTackle:
                if athletes[athleteIndex].mode == .run || athletes[athleteIndex].mode == .idle || athletes[athleteIndex].mode == .jockeyContain {
                    athletes[athleteIndex].mode = .standingTackle
                    athletes[athleteIndex].modeTimer = 0.30
                }

            case .slideTackle:
                if athletes[athleteIndex].mode == .run || athletes[athleteIndex].mode == .jockeyContain {
                    let slideDir = input.moveStick.length > 0.2 ? input.moveStick.normalized : Vec2.fromAngle(athletes[athleteIndex].hipYaw)
                    athletes[athleteIndex].hipYaw = slideDir.angle
                    athletes[athleteIndex].velocity = Vec3(slideDir * max(5.6, athletes[athleteIndex].velocity.xy.length * 1.12), z: 0)
                    athletes[athleteIndex].mode = .slideTackle
                    athletes[athleteIndex].modeTimer = 0.56
                    athletes[athleteIndex].stamina = max(0.15, athletes[athleteIndex].stamina - 0.018)
                }

            case .skillMove(let sector):
                if let moveDef = skillCatalog.values.first(where: { $0.gestureSector == (sector & 7) }) {
                    if athletes[athleteIndex].tryStartSkillMove(moveDef, ball: ball) {
                        if case .skillMoveTutorial(let targetID) = mode, moveDef.id == targetID {
                            drillState.targetMoveExecuted = true
                        }
                    } else if isHumanCursor {
                        actionBuffers[teamIdx].enqueue(act, atTick: tick)
                    }
                }

            case .pass, .throughBall, .shoot:
                if canExecuteKickNow(athleteIndex: athleteIndex) {
                    executeKickTrigger(athleteIndex: athleteIndex, trigger: act, moveStick: input.moveStick)
                    if isHumanCursor { actionBuffers[teamIdx].clear() }
                } else if isHumanCursor {
                    // Buffer early action for 100 ms (6 ticks)!
                    actionBuffers[teamIdx].enqueue(act, atTick: tick)
                }
            }
        }

        // Consume buffered action within 100 ms window once ball enters strike range!
        if isHumanCursor {
            actionBuffers[teamIdx].pruneExpired(currentTick: tick)
            if let pending = actionBuffers[teamIdx].pending {
                switch pending.action {
                case .pass, .throughBall, .shoot:
                    if canExecuteKickNow(athleteIndex: athleteIndex) {
                        if let consumed = actionBuffers[teamIdx].consumeIfValid(currentTick: tick) {
                            executeKickTrigger(athleteIndex: athleteIndex, trigger: consumed, moveStick: input.moveStick)
                        }
                    }
                case .skillMove(let sector):
                    if let moveDef = skillCatalog.values.first(where: { $0.gestureSector == (sector & 7) }),
                       athletes[athleteIndex].tryStartSkillMove(moveDef, ball: ball) {
                        _ = actionBuffers[teamIdx].consumeIfValid(currentTick: tick)
                        if case .skillMoveTutorial(let targetID) = mode, moveDef.id == targetID {
                            drillState.targetMoveExecuted = true
                        }
                    }
                default:
                    break
                }
            }
        }
    }

    private func canExecuteKickNow(athleteIndex: Int) -> Bool {
        let a = athletes[athleteIndex]
        guard !a.isSentOff && a.activeKick == nil else { return false }
        let distXY = (ball.position.xy - a.position.xy).length
        return distXY <= 1.28 && ball.position.z <= a.definition.heightMeters + 0.45
    }

    private func executeKickTrigger(athleteIndex: Int, trigger: PlayerActionTrigger, moveStick: Vec2) {
        let teamIdx = athletes[athleteIndex].teamIndex
        let atkSign = attackSignX(forTeam: teamIdx)
        let oppGoal = Vec2(atkSign * pitch.halfLength, 0)

        switch trigger {
        case .pass(let charge, let lofted):
            let aim = selectAssistedPassAim(passerIndex: athleteIndex, stickDir: moveStick, charge: charge, throughLead: false)
            let kind: KickIntentKind = lofted ? .loftedPass : (charge > 0.68 ? .drivenPass : .groundPass)
            athletes[athleteIndex].startKickSwing(kind: kind, aimDirectionXY: aim, chargeNormalized: charge, curveNormalized: 0, ball: ball)

        case .throughBall(let charge, let lofted):
            let aim = selectAssistedPassAim(passerIndex: athleteIndex, stickDir: moveStick, charge: charge, throughLead: true)
            let kind: KickIntentKind = lofted ? .loftedThrough : .throughBall
            athletes[athleteIndex].startKickSwing(kind: kind, aimDirectionXY: aim, chargeNormalized: charge, curveNormalized: 0, ball: ball)

        case .shoot(let charge, let finesseCurve, let chip):
            // Aim toward goal mouth blended with stick directional placement inside posts!
            var targetY: Float = 0
            if moveStick.length > 0.2 {
                // Project stick Y component toward corners (±3.15 m inside 3.66 m post)
                targetY = MathUtil.clamp(moveStick.normalized.y * 3.18, -3.22, 3.22)
            }
            let shotTarget = Vec2(oppGoal.x, targetY)
            let aim = (shotTarget - athletes[athleteIndex].position.xy).normalized
            let kind: KickIntentKind
            if chip {
                kind = .chipShot
            } else if abs(finesseCurve) > 0.12 {
                kind = .finesseShot
            } else if ball.position.z > 0.32 {
                kind = .volleyShot
            } else {
                kind = .standardShot
            }
            athletes[athleteIndex].startKickSwing(kind: kind, aimDirectionXY: aim, chargeNormalized: charge, curveNormalized: finesseCurve, ball: ball)

        default:
            break
        }
    }

    private func selectAssistedPassAim(passerIndex: Int, stickDir: Vec2, charge: Float, throughLead: Bool) -> Vec2 {
        let passer = athletes[passerIndex]
        let atkSign = attackSignX(forTeam: passer.teamIndex)
        let rawDir = stickDir.length > 0.18 ? stickDir.normalized : Vec2.fromAngle(passer.hipYaw)
        let teammates = athletes.filter { $0.teamIndex == passer.teamIndex && $0.index != passerIndex && !$0.isSentOff }
        guard !teammates.isEmpty else { return rawDir }

        let desiredDist: Float = 7.0 + charge * 26.0
        var bestAim = rawDir
        var bestScore: Float = -999
        let groundPassSpeed: Float = 11.5 + 11.5 * charge

        for mate in teammates {
            let targetPos: Vec2
            if throughLead {
                let rawLeadX = mate.position.x + atkSign * (5.5 + charge * 5.0)
                let clampedX = MathUtil.clamp(rawLeadX, -pitch.halfLength + 6.5, pitch.halfLength - 6.5)
                targetPos = Vec2(clampedX, mate.position.y)
            } else {
                // Lead a moving receiver to where he will be when the ball arrives (the ball loses ~20% of its
                // speed on the turf); capped so a sprinting runner is not overhit into space.
                let travelSeconds = (mate.position.xy - passer.position.xy).length / max(6.0, groundPassSpeed * 0.8)
                let lead = mate.velocity.xy * (min(1.4, travelSeconds) * 0.8)
                let leadOffset = lead.length > 7.0 ? lead.normalized * 7.0 : lead
                targetPos = mate.position.xy + leadOffset
            }
            let delta = targetPos - passer.position.xy
            let dist = delta.length
            guard dist > 2.2 && dist < 48.0 else { continue }
            let dir = delta / dist
            let cosAlign = dir.dot(rawDir)
            guard cosAlign > 0.52 else { continue } // Within ~58 deg cone of user's stick intent
            let distScore = -abs(dist - desiredDist) * 0.035
            let score = cosAlign * 2.2 + distScore
            if score > bestScore {
                bestScore = score
                bestAim = dir
            }
        }
        return bestAim
    }

    // MARK: - Offside at Pass Release + Active Involvement Check (FIFA Law 11)

    public func recordKickReleasedStatsAndOffside(
        strikerIndex: Int,
        kind: KickIntentKind,
        exemptOffside: Bool,
        tick: Int
    ) {
        let striker = athletes[strikerIndex]
        let teamIdx = striker.teamIndex
        let atkSign = attackSignX(forTeam: teamIdx)

        switch kind {
        case .groundPass, .drivenPass, .loftedPass, .throughBall, .loftedThrough:
            stats[teamIdx].passesAttempted += 1
            activePassSenderTeam = teamIdx
            activePassSenderAthlete = strikerIndex
        case .standardShot, .finesseShot, .chipShot, .volleyShot:
            stats[teamIdx].shots += 1
            activePassSenderTeam = nil
            activePassSenderAthlete = nil
            // Estimate xG from shot distance & central angle
            let oppGoal = Vec2(atkSign * pitch.halfLength, 0)
            let d = striker.position.xy.distance(to: oppGoal)
            let angleFactor = max(0.2, 1.0 - abs(striker.position.y) / 28.0)
            let xg = MathUtil.clamp(0.76 * exp(-0.11 * max(0, d - 5.5)) * angleFactor, 0.01, 0.88)
            stats[teamIdx].expectedGoals += xg

            // Check if initial velocity projects toward goal frame (on target!)
            if ball.velocity.x * atkSign > 2.0 {
                let t = abs(oppGoal.x - ball.position.x) / abs(ball.velocity.x)
                let projY = ball.position.y + ball.velocity.y * t
                let projZ = ball.position.z + ball.velocity.z * t - 0.5 * BallState.gravity * t * t
                if abs(projY) <= pitch.goalHalfInnerWidth + 0.25 && projZ >= -0.2 && projZ <= pitch.goalInnerHeight + 0.35 {
                    stats[teamIdx].shotsOnTarget += 1
                }
            }
        case .clearance:
            activePassSenderTeam = nil
            activePassSenderAthlete = nil
        }

        // Law 11 Offside Snapshot at Exact Tick of Release!
        guard mode == .fullMatch11v11 && !exemptOffside else {
            offsideRecord = nil
            return
        }

        // Compute second-last opponent goalward playable body part (torso/head/feet radius ~0.16 m; arms excluded!)
        let oppGoalwardCoords = athletes
            .filter { $0.teamIndex != teamIdx && !$0.isSentOff }
            .map { ($0.position.x * atkSign) + 0.16 }
            .sorted(by: >)

        guard oppGoalwardCoords.count >= 2 else {
            offsideRecord = nil
            return
        }

        let secondLastOpponentLine = oppGoalwardCoords[1]
        let ballReleaseLine = (ball.position.x * atkSign) + BallState.radius
        let offsideLine = max(0.0, max(secondLastOpponentLine, ballReleaseLine))

        var flagged = Set<Int>()
        var positions: [Int: Vec2] = [:]

        for mate in athletes where mate.teamIndex == teamIdx && mate.index != strikerIndex && !mate.isSentOff {
            let mateLeadingBodyX = (mate.position.x * atkSign) + 0.16
            // Must be strictly in opponent's half (> 0) and nearer opponent goal line than both ball & second-last opponent!
            if mateLeadingBodyX > 0.05 && mateLeadingBodyX > offsideLine + 0.04 {
                flagged.insert(mate.index)
                positions[mate.index] = mate.position.xy
            }
        }

        if !flagged.isEmpty {
            offsideRecord = OffsideReleaseRecord(
                passingTeamIndex: teamIdx,
                releaseTick: tick,
                flaggedAthleteIndices: flagged,
                flaggedPositions: positions,
                passerAthleteIndex: strikerIndex
            )
        } else {
            offsideRecord = nil
        }
    }

    private func checkOffsideInvolvementAndWhistle(tick: Int) -> Bool {
        guard let record = offsideRecord else { return false }
        guard tick > record.releaseTick else { return false }

        // If an opponent gains clean controlled touch/possession (not an immediate block deflection), offside phase resets!
        if let lastTeam = ball.lastTouchTeamIndex, lastTeam != record.passingTeamIndex {
            // Check if defender had deliberate control (low ball speed or outfield carry)
            if ball.velocity.length < 13.5 {
                offsideRecord = nil
                return false
            }
        }

        // Law 11: a new phase starts when an onside teammate (not the passer, not a flagged player) plays the ball.
        if let toucher = ball.lastTouchAthleteIndex,
           ball.lastTouchTeamIndex == record.passingTeamIndex,
           ball.lastTouchTick > record.releaseTick,
           toucher != record.passerAthleteIndex,
           !record.flaggedAthleteIndices.contains(toucher) {
            offsideRecord = nil
            return false
        }

        // Involvement Check: Flagged attacker touches ball OR challenges opponent within 1.30 m of ball!
        for idx in record.flaggedAthleteIndices.sorted() {
            let p = athletes[idx]
            let touchedBall = (ball.lastTouchAthleteIndex == idx && ball.lastTouchTick >= record.releaseTick)
            let distToBall = (p.position.xy - ball.position.xy).length
            let interferingWithOpponent = distToBall < 1.30 && ball.position.z < 2.2 && athletes.contains {
                $0.teamIndex != record.passingTeamIndex && !$0.isSentOff && ($0.position.xy - ball.position.xy).length < 1.55
            }

            if touchedBall || interferingWithOpponent {
                let spot = record.flaggedPositions[idx] ?? p.position.xy
                let defendingTeam = 1 - record.passingTeamIndex
                stats[record.passingTeamIndex].offsides += 1
                stats[record.passingTeamIndex].turnoversLost += 1
                offsideRecord = nil
                activePassSenderTeam = nil

                events.append(MatchBroadcastEvent(
                    tick: tick,
                    matchMinute: displayMatchMinute,
                    kind: .offsideWhistled,
                    teamIndex: record.passingTeamIndex,
                    athleteIndex: idx,
                    detail: "Offside: \(p.definition.displayShortName)"
                ))
                awardRestart(kind: .indirectFreeKickOffside, teamIndex: defendingTeam, spot: spot, tick: tick)
                return true
            }
        }
        return false
    }

    // MARK: - Physical Shoulder Duels, Tackles, Fouls, Advantage & Cards

    private func resolvePhysicalDuelsTacklesAndFouls(tick: Int) {
        let count = athletes.count
        guard count >= 2 else { return }

        for i in 0..<(count - 1) {
            if athletes[i].isSentOff { continue }
            for j in (i + 1)..<count {
                if athletes[j].isSentOff { continue }

                let delta = athletes[j].position.xy - athletes[i].position.xy
                let dist = delta.length
                let minSep: Float = 0.56
                guard dist < 1.35 else { continue }

                // Check active standing/slide tackle contact between opposing players
                if athletes[i].teamIndex != athletes[j].teamIndex {
                    evaluateTackleChallenge(attackerIdx: i, defenderIdx: j, dist: dist, tick: tick)
                    evaluateTackleChallenge(attackerIdx: j, defenderIdx: i, dist: dist, tick: tick)
                }

                // Physical body separation + shoulder-to-shoulder balance exchange
                if dist < minSep && dist > 1e-4 {
                    let normal = delta / dist
                    let overlap = minSep - dist
                    let massI = athletes[i].definition.weightKg
                    let massJ = athletes[j].definition.weightKg
                    let invTotal = 1.0 / (massI + massJ)

                    athletes[i].position.x -= normal.x * overlap * (massJ * invTotal)
                    athletes[i].position.y -= normal.y * overlap * (massJ * invTotal)
                    athletes[j].position.x += normal.x * overlap * (massI * invTotal)
                    athletes[j].position.y += normal.y * overlap * (massI * invTotal)

                    if athletes[i].teamIndex != athletes[j].teamIndex {
                        let physI = Float(athletes[i].definition.attributes.physical)
                        let physJ = Float(athletes[j].definition.attributes.physical)
                        if physI > physJ + 12 {
                            athletes[j].balance = max(0.30, athletes[j].balance - 0.08)
                        } else if physJ > physI + 12 {
                            athletes[i].balance = max(0.30, athletes[i].balance - 0.08)
                        }
                    }
                }
            }
        }
    }

    private func evaluateTackleChallenge(attackerIdx: Int, defenderIdx: Int, dist: Float, tick: Int) {
        let defMode = athletes[defenderIdx].mode
        guard defMode == .standingTackle || defMode == .slideTackle else { return }
        let reach: Float = (defMode == .slideTackle) ? 1.28 : 1.05
        guard dist <= reach else { return }

        let defender = athletes[defenderIdx]
        let attacker = athletes[attackerIdx]
        let defBallDist = defender.position.xy.distance(to: ball.position.xy)
        let attBallDist = attacker.position.xy.distance(to: ball.position.xy)
        guard attBallDist < 1.35 || defBallDist < 1.25 else { return }

        // Did defender reach the ball cleanly before clipping the attacker's legs from behind?
        let defToBall = (ball.position.xy - defender.position.xy)
        let defToAtt = (attacker.position.xy - defender.position.xy)
        let approachFromBehind = Vec2.fromAngle(attacker.hipYaw).dot(defToAtt.normalized) > 0.55

        // Skill move tackle vulnerability window makes well-timed standing tackles extra crisp (no invulnerability!)
        let skillWindowBonus: Float = (attacker.activeSkill?.isInTackleWindow == true) ? 0.28 : 0.0
        let defSkill = Float(defender.definition.attributes.defending) / 100.0
        let cleanBallWinScore = defSkill + skillWindowBonus - (defBallDist - attBallDist) * 0.65 - (approachFromBehind ? 0.38 : 0.0)

        if cleanBallWinScore >= 0.36 && defBallDist <= reach {
            // CLEAN TACKLE WIN!
            let pokeDir = Vec2.fromAngle(defender.hipYaw)
            let pokeVel = Vec3(pokeDir * (defMode == .slideTackle ? 7.8 : 5.2), z: 0.35)
            let imp = (pokeVel - ball.velocity) * BallState.mass
            ball.applyStrikeImpulse(
                impulse: imp,
                contactOffset: Vec3(-pokeDir * 0.08, z: -0.02),
                athleteIndex: defenderIdx,
                teamIndex: defender.teamIndex,
                tick: tick
            )
            athletes[attackerIdx].activeSkill = nil
            athletes[attackerIdx].mode = .stumble
            athletes[attackerIdx].modeTimer = 0.32
            athletes[defenderIdx].mode = .run
            stats[defender.teamIndex].tacklesWon += 1
            if possessionTeamIndex == attacker.teamIndex {
                stats[attacker.teamIndex].turnoversLost += 1
            }
            possessionTeamIndex = defender.teamIndex
            recentContactMarkers.append(ContactMarker(
                tick: tick,
                kind: .footStrike,
                position: ball.position,
                normalOrImpulse: imp,
                impulseMagnitude: imp.length,
                athleteID: defenderIdx
            ))
        } else if dist < 0.88 && attBallDist < 1.15 && mode == .fullMatch11v11 {
            // CLIPPED ATTACKER LEGS WITHOUT BALL -> FOUL!
            athletes[attackerIdx].mode = .stumble
            athletes[attackerIdx].modeTimer = 0.45
            athletes[defenderIdx].mode = .run
            handleFoulCommitted(offenderIdx: defenderIdx, victimIdx: attackerIdx, isSlide: defMode == .slideTackle, fromBehind: approachFromBehind, tick: tick)
        }
    }

    private func handleFoulCommitted(
        offenderIdx: Int,
        victimIdx: Int,
        isSlide: Bool,
        fromBehind: Bool,
        tick: Int
    ) {
        let offenderTeam = athletes[offenderIdx].teamIndex
        let victimTeam = athletes[victimIdx].teamIndex
        let foulSpot = athletes[victimIdx].position.xy
        stats[offenderTeam].foulsCommitted += 1
        addedStoppageSeconds += 1.5

        // Check if inside offender's own 16.5m x 40.32m penalty area -> PENALTY KICK!
        let victimAtkSign = attackSignX(forTeam: victimTeam)
        let insidePenaltyBox = (foulSpot.x * victimAtkSign >= (pitch.halfLength - 16.5)) && (abs(foulSpot.y) <= 20.16)

        // Card discipline evaluation
        if isSlide && fromBehind {
            // Reckless slide from behind -> Red or Yellow
            if rng.nextFloat() < 0.30 {
                issueRedCard(athleteIndex: offenderIdx, tick: tick, direct: true)
            } else {
                issueYellowCard(athleteIndex: offenderIdx, tick: tick)
            }
        } else if isSlide || fromBehind {
            if rng.nextFloat() < 0.52 {
                issueYellowCard(athleteIndex: offenderIdx, tick: tick)
            }
        }

        if insidePenaltyBox {
            activeAdvantage = nil
            events.append(MatchBroadcastEvent(
                tick: tick,
                matchMinute: displayMatchMinute,
                kind: .penaltyAwarded,
                teamIndex: victimTeam,
                athleteIndex: victimIdx,
                detail: "Penalty Kick awarded!"
            ))
            let penSpot = Vec2(victimAtkSign * (pitch.halfLength - 11.0), 0)
            awardRestart(kind: .penaltyKick, teamIndex: victimTeam, spot: penSpot, tick: tick)
            return
        }

        // Referee Advantage Check: if victim's team still controls/leads ball with open space, play 3.0s advantage!
        let ballMovingForward = (ball.velocity.x * victimAtkSign) > 1.5
        if (ball.lastTouchTeamIndex == victimTeam || ballMovingForward) && activeAdvantage == nil {
            activeAdvantage = ActiveAdvantageState(
                beneficiaryTeamIndex: victimTeam,
                foulSpot: foulSpot,
                offenderAthleteIndex: offenderIdx,
                remainingSeconds: 3.0,
                initialForwardBallX: ball.position.x * victimAtkSign
            )
            events.append(MatchBroadcastEvent(
                tick: tick,
                matchMinute: displayMatchMinute,
                kind: .advantagePlayed,
                teamIndex: victimTeam,
                athleteIndex: victimIdx,
                detail: "Referee plays Advantage"
            ))
        } else {
            activeAdvantage = nil
            events.append(MatchBroadcastEvent(
                tick: tick,
                matchMinute: displayMatchMinute,
                kind: .foulWhistled,
                teamIndex: victimTeam,
                athleteIndex: offenderIdx,
                detail: "Free Kick awarded"
            ))
            awardRestart(kind: .directFreeKick, teamIndex: victimTeam, spot: foulSpot, tick: tick)
        }
    }

    private func issueYellowCard(athleteIndex: Int, tick: Int) {
        let teamIdx = athletes[athleteIndex].teamIndex
        athletes[athleteIndex].yellowCards += 1
        stats[teamIdx].yellowCards += 1
        events.append(MatchBroadcastEvent(
            tick: tick,
            matchMinute: displayMatchMinute,
            kind: .yellowCardIssued,
            teamIndex: teamIdx,
            athleteIndex: athleteIndex,
            detail: "Yellow Card: \(athletes[athleteIndex].definition.displayShortName)"
        ))
        if athletes[athleteIndex].yellowCards >= 2 {
            issueRedCard(athleteIndex: athleteIndex, tick: tick, direct: false)
        }
    }

    private func issueRedCard(athleteIndex: Int, tick: Int, direct: Bool) {
        let teamIdx = athletes[athleteIndex].teamIndex
        athletes[athleteIndex].isSentOff = true
        athletes[athleteIndex].position = Vec3(0, pitch.halfWidth + 6.0, 0)
        athletes[athleteIndex].velocity = .zero
        stats[teamIdx].redCards += 1
        events.append(MatchBroadcastEvent(
            tick: tick,
            matchMinute: displayMatchMinute,
            kind: .redCardIssued,
            teamIndex: teamIdx,
            athleteIndex: athleteIndex,
            detail: "\(direct ? "Direct " : "Second Yellow -> ")Red Card: \(athletes[athleteIndex].definition.displayShortName)"
        ))
        if controlledAthleteIndex[teamIdx] == athleteIndex {
            _ = switchControlledDefender(teamIndex: teamIdx, directionHint: nil)
        }
    }

    private func stepAdvantageWindow(tick: Int, dt: Float) {
        guard var adv = activeAdvantage else { return }
        adv.remainingSeconds -= dt
        let atkSign = attackSignX(forTeam: adv.beneficiaryTeamIndex)

        // If opponent wins possession during advantage window -> pull play back for the free kick!
        if let poss = possessionTeamIndex, poss != adv.beneficiaryTeamIndex {
            let spot = adv.foulSpot
            let team = adv.beneficiaryTeamIndex
            activeAdvantage = nil
            events.append(MatchBroadcastEvent(
                tick: tick,
                matchMinute: displayMatchMinute,
                kind: .advantagePulledBack,
                teamIndex: team,
                athleteIndex: adv.offenderAthleteIndex,
                detail: "No advantage — Free Kick called back"
            ))
            awardRestart(kind: .directFreeKick, teamIndex: team, spot: spot, tick: tick)
            return
        }

        if adv.remainingSeconds <= 0 {
            let gainedMeters = (ball.position.x * atkSign) - adv.initialForwardBallX
            if gainedMeters < -3.0 {
                let spot = adv.foulSpot
                let team = adv.beneficiaryTeamIndex
                activeAdvantage = nil
                awardRestart(kind: .directFreeKick, teamIndex: team, spot: spot, tick: tick)
                return
            }
            activeAdvantage = nil
        } else {
            activeAdvantage = adv
        }
    }

    // MARK: - Goal Line Technology (Full Ball Inside Frame) & Boundary Restarts

    private func evaluateGoalAndBoundaryLines(
        goalCrossings: [(signX: Float, crossPos: Vec3)],
        tick: Int
    ) -> Bool {
        // 1. Check exact swept goal-line crossings (|x| >= halfLength + BallState.radius)
        for crossing in goalCrossings {
            let pos = crossing.crossPos
            // Entire ball must have crossed inside inner post faces (±3.66 m) and under lower crossbar face (2.44 m)!
            let insidePosts = abs(pos.y) <= (pitch.goalHalfInnerWidth - BallState.radius + 0.04)
            let underCrossbar = pos.z >= BallState.radius * 0.5 && pos.z <= (pitch.goalInnerHeight - BallState.radius + 0.04)

            if insidePosts && underCrossbar {
                // GOAL VALIDATED!
                // Determine which team attacks `crossing.signX`
                let scoringTeam = (attackSignX(forTeam: 0) == crossing.signX) ? 0 : 1
                stats[scoringTeam].goals += 1
                activeAdvantage = nil
                offsideRecord = nil
                addedStoppageSeconds += 2.0

                events.append(MatchBroadcastEvent(
                    tick: tick,
                    matchMinute: displayMatchMinute,
                    kind: .goalScored,
                    teamIndex: scoringTeam,
                    athleteIndex: ball.lastTouchAthleteIndex,
                    detail: "GOAL! \(scoringTeam == 0 ? homeClub.code : awayClub.code)"
                ))

                if mode != .fullMatch11v11 && mode != .scrimmage3v3 {
                    drillState.isCompleted = true
                    events.append(MatchBroadcastEvent(tick: tick, matchMinute: 0, kind: .drillCompleted, teamIndex: 0, athleteIndex: 0, detail: String(format: "Completed in %.1fs", drillState.elapsedSeconds)))
                    return true
                }

                let concedingTeam = 1 - scoringTeam
                applyQueuedSubstitutions(tick: tick)
                if mode == .fullMatch11v11 {
                    spawnFull11v11Formation(kickoffTeamIndex: concedingTeam)
                } else {
                    ball.reset(at: Vec3(0, 0, BallState.radius))
                    possessionTeamIndex = concedingTeam
                }
                return true
            }
        }

        // 2. Touchline Out of Bounds (|y| > halfWidth + BallState.radius) -> Throw-In!
        let touchLimit = pitch.halfWidth + BallState.radius
        if abs(ball.position.y) > touchLimit {
            if mode != .fullMatch11v11 && mode != .scrimmage3v3 {
                instantReset()
                return true
            }
            let lastTeam = ball.lastTouchTeamIndex ?? 0
            let throwTeam = 1 - lastTeam
            let clampedX = MathUtil.clamp(ball.position.x, -pitch.halfLength + 1.0, pitch.halfLength - 1.0)
            let sideY: Float = (ball.position.y >= 0 ? 1.0 : -1.0) * (pitch.halfWidth - 0.1)
            events.append(MatchBroadcastEvent(tick: tick, matchMinute: displayMatchMinute, kind: .throwInAwarded, teamIndex: throwTeam, athleteIndex: nil, detail: "Throw-in"))
            awardRestart(kind: .throwIn, teamIndex: throwTeam, spot: Vec2(clampedX, sideY), tick: tick)
            return true
        }

        // 3. Goal-Line Out of Bounds Outside Frame (|x| > halfLength + BallState.radius, when NOT inside goal mouth!)
        let endLimit = pitch.halfLength + BallState.radius
        if abs(ball.position.x) > endLimit {
            let signX: Float = ball.position.x >= 0 ? 1.0 : -1.0
            let insideGoalCavity = abs(ball.position.y) <= pitch.goalHalfInnerWidth && ball.position.z <= pitch.goalInnerHeight
            if !insideGoalCavity {
                if mode != .fullMatch11v11 && mode != .scrimmage3v3 {
                    instantReset()
                    return true
                }
                let defendingTeam = (attackSignX(forTeam: 0) == -signX) ? 0 : 1
                let attackingTeam = 1 - defendingTeam
                let lastTeam = ball.lastTouchTeamIndex ?? attackingTeam

                if lastTeam == defendingTeam {
                    // Corner Kick!
                    stats[attackingTeam].corners += 1
                    let cornerY: Float = (ball.position.y >= 0 ? 1.0 : -1.0) * (pitch.halfWidth - 0.4)
                    let cornerSpot = Vec2(signX * (pitch.halfLength - 0.4), cornerY)
                    events.append(MatchBroadcastEvent(tick: tick, matchMinute: displayMatchMinute, kind: .cornerAwarded, teamIndex: attackingTeam, athleteIndex: nil, detail: "Corner Kick"))
                    awardRestart(kind: .cornerKick, teamIndex: attackingTeam, spot: cornerSpot, tick: tick)
                } else {
                    // Goal Kick!
                    let gkSpot = Vec2(signX * (pitch.halfLength - 5.5), (ball.position.y >= 0 ? 3.5 : -3.5))
                    events.append(MatchBroadcastEvent(tick: tick, matchMinute: displayMatchMinute, kind: .goalKickAwarded, teamIndex: defendingTeam, athleteIndex: nil, detail: "Goal Kick"))
                    awardRestart(kind: .goalKick, teamIndex: defendingTeam, spot: gkSpot, tick: tick)
                }
                return true
            }
        }
        return false
    }

    private func awardRestart(kind: RestartKind, teamIndex: Int, spot: Vec2, tick: Int) {
        activeAdvantage = nil
        offsideRecord = nil
        applyQueuedSubstitutions(tick: tick)

        ball.reset(at: Vec3(spot, z: BallState.radius))
        possessionTeamIndex = teamIndex

        // Pick best taker (GK for goal kicks; striker/CAM for penalty; nearest outfielder otherwise)
        let takerIdx: Int
        if kind == .goalKick {
            takerIdx = athletes.first { $0.teamIndex == teamIndex && $0.definition.primaryPosition == .goalkeeper && !$0.isSentOff }?.index ?? 0
        } else if kind == .penaltyKick {
            takerIdx = athletes
                .filter { $0.teamIndex == teamIndex && $0.definition.primaryPosition.isOutfield && !$0.isSentOff }
                .max { $0.definition.attributes.shooting < $1.definition.attributes.shooting }?.index ?? 0
        } else {
            takerIdx = athletes
                .filter { $0.teamIndex == teamIndex && $0.definition.primaryPosition.isOutfield && !$0.isSentOff }
                .min { $0.position.xy.distance(to: spot) < $1.position.xy.distance(to: spot) }?.index ?? 0
        }

        let atkSign = attackSignX(forTeam: teamIndex)
        let takerBackoff = Vec2(-atkSign * 0.48, 0)
        athletes[takerIdx].position = Vec3(spot + takerBackoff, z: 0)
        athletes[takerIdx].velocity = .zero
        athletes[takerIdx].hipYaw = Vec2(atkSign, 0).angle
        controlledAthleteIndex[teamIndex] = takerIdx

        if kind == .penaltyKick {
            // Position defending keeper on goal line and push all other players outside penalty box & 9.15 m arc!
            let defTeam = 1 - teamIndex
            for i in athletes.indices where !athletes[i].isSentOff && i != takerIdx {
                if athletes[i].teamIndex == defTeam && athletes[i].definition.primaryPosition == .goalkeeper {
                    athletes[i].position = Vec3(atkSign * (pitch.halfLength - 0.15), 0, 0)
                    athletes[i].velocity = .zero
                    athletes[i].hipYaw = Vec2(-atkSign, 0).angle
                    athletes[i].mode = .keeperSet
                } else {
                    let safeX = atkSign * (pitch.halfLength - 18.5)
                    let spreadY = Float((i % 7) - 3) * 3.8
                    athletes[i].position = Vec3(safeX, spreadY, 0)
                    athletes[i].velocity = .zero
                }
            }
            phase = .penaltyKickReady
        } else {
            // Ensure opponents stand >= 9.15 m back from free kick / corner spot
            for i in athletes.indices where athletes[i].teamIndex != teamIndex && !athletes[i].isSentOff && athletes[i].definition.primaryPosition.isOutfield {
                let d = athletes[i].position.xy - spot
                let len = d.length
                if len < 9.15 {
                    let pushDir = len > 0.1 ? (d / len) : Vec2(atkSign, 0)
                    athletes[i].position = Vec3(
                        MathUtil.clamp(spot.x + pushDir.x * 9.3, -pitch.halfLength + 0.5, pitch.halfLength - 0.5),
                        MathUtil.clamp(spot.y + pushDir.y * 9.3, -pitch.halfWidth + 0.5, pitch.halfWidth - 0.5),
                        0
                    )
                    athletes[i].velocity = .zero
                }
            }
            phase = .deadBallRestart
        }

        pendingRestart = PendingRestartState(
            kind: kind,
            awardingTeamIndex: teamIndex,
            spot: spot,
            takerAthleteIndex: takerIdx,
            countdownSeconds: 0.42
        )
    }

    private func stepPendingRestartTick(
        tick: Int,
        dt: Float,
        humanInputsByTeam: [Int: PlayerInputState]
    ) {
        guard var restart = pendingRestart else {
            phase = .openPlay
            return
        }
        restart.countdownSeconds -= dt
        let teamIdx = restart.awardingTeamIndex
        let takerIdx = restart.takerAthleteIndex
        let isHuman = humanControlledTeams.contains(teamIdx)

        // Allow immediate human kick on button trigger, or automatic execution once countdown finishes
        var triggerToFire: PlayerActionTrigger? = nil
        var aimStick: Vec2 = .zero

        if isHuman, let hInput = humanInputsByTeam[teamIdx] {
            aimStick = hInput.moveStick
            triggerToFire = hInput.triggeredActions.first {
                switch $0 {
                case .pass, .throughBall, .shoot: return true
                default: return false
                }
            }
        }

        if triggerToFire == nil && restart.countdownSeconds <= 0 {
            let atkSign = attackSignX(forTeam: teamIdx)
            if restart.kind == .penaltyKick {
                let cornerY: Float = rng.nextFloat() < 0.5 ? 2.65 : -2.65
                aimStick = Vec2(atkSign, cornerY * 0.35).normalized
                triggerToFire = .shoot(charge: 0.68, finesseCurve: 0, chip: false)
            } else if restart.kind == .cornerKick {
                let boxTarget = Vec2(atkSign * (pitch.halfLength - 9.5), 0)
                aimStick = (boxTarget - restart.spot).normalized
                triggerToFire = .pass(charge: 0.72, lofted: true)
            } else {
                aimStick = selectAssistedPassAim(passerIndex: takerIdx, stickDir: Vec2(atkSign, 0), charge: 0.45, throughLead: false)
                triggerToFire = .pass(charge: 0.46, lofted: restart.kind == .goalKick && rng.nextFloat() < 0.35)
            }
        }

        if let trigger = triggerToFire {
            pendingRestart = nil
            phase = (restart.kind == .penaltyKick) ? .openPlay : .openPlay
            activePassIsExemptFromOffside = restart.kind.exemptsFromOffsideOnDirectRelease

            executeKickTrigger(athleteIndex: takerIdx, trigger: trigger, moveStick: aimStick)
            // Step kick immediately to release or let swing connect naturally within 0.08 s
            if restart.kind == .kickoff {
                events.append(MatchBroadcastEvent(tick: tick, matchMinute: displayMatchMinute, kind: .kickoffWhistle, teamIndex: teamIdx, athleteIndex: takerIdx, detail: "Kickoff"))
            }
            if activePassIsExemptFromOffside {
                // Force immediate clean release exemption flag consumption when swing strikes
                offsideRecord = nil
            }
        } else {
            pendingRestart = restart
        }
    }

    // MARK: - Half-Time, Full-Time & ABAB Penalty Shootout

    private func evaluateHalfAndFullTimeClock(tick: Int) {
        let targetSeconds = halfDurationRealSeconds + addedStoppageSeconds
        guard elapsedMatchSeconds >= targetSeconds else { return }
        // Don't blow whistle mid-shot inside penalty area! Wait until ball is outside final 20 m danger zone
        let inFinalBoxDanger = abs(ball.position.x) > (pitch.halfLength - 19.5)
        guard !inFinalBoxDanger || elapsedMatchSeconds >= targetSeconds + 7.5 else { return }

        if halfNumber == 1 {
            phase = .halfTimeBreak
            pendingRestart = PendingRestartState(kind: .kickoff, awardingTeamIndex: 1, spot: .zero, takerAthleteIndex: 0, countdownSeconds: 0.5)
            events.append(MatchBroadcastEvent(tick: tick, matchMinute: 45, kind: .halfTimeWhistle, teamIndex: nil, athleteIndex: nil, detail: "Half-Time"))
        } else {
            phase = .fullTimeCompleted
            events.append(MatchBroadcastEvent(tick: tick, matchMinute: 90, kind: .fullTimeWhistle, teamIndex: nil, athleteIndex: nil, detail: "Full-Time"))
        }
    }

    /// Event challenges: start from a late-game scenario. Sets the score, jumps the clock to `startMinute` (switching
    /// to the second half and its kickoff layout when needed) and sends off up to 3 outfielders per side (never
    /// the kickoff taker). Only applies to full 11v11 matches, before kickoff.
    public func applyScenarioStart(homeGoals: Int, awayGoals: Int, startMinute: Int, homeSentOff: Int = 0, awaySentOff: Int = 0) {
        guard mode == .fullMatch11v11 else { return }
        stats[0].goals = max(0, homeGoals)
        stats[1].goals = max(0, awayGoals)
        let minute = MathUtil.clamp(Float(startMinute), 0, 88)
        if minute >= 45 {
            halfNumber = 2
            spawnFull11v11Formation(kickoffTeamIndex: 1)
            elapsedMatchSeconds = (minute - 45) / 45 * halfDurationRealSeconds
        } else {
            elapsedMatchSeconds = minute / 45 * halfDurationRealSeconds
        }
        for (team, count) in [(0, homeSentOff), (1, awaySentOff)] where count > 0 {
            let candidates = athletes
                .filter { $0.teamIndex == team && $0.definition.primaryPosition.isOutfield && !$0.isSentOff && $0.slotIndex != 9 }
                .sorted { $0.slotIndex > $1.slotIndex }
            for a in candidates.prefix(min(count, 3)) {
                athletes[a.index].isSentOff = true
                athletes[a.index].position = Vec3(0, pitch.halfWidth + 6.0, 0)
                athletes[a.index].velocity = .zero
                stats[team].redCards += 1
            }
        }
    }

    /// Starts an interactive 5-round ABAB + sudden-death Penalty Shootout (used for drawn Knockout Cup ties & optional Quick Match tiebreaker).
    public func startPenaltyShootout() {
        var so = PenaltyShootoutState()
        so.currentKickIndex = 0
        so.kickingTeamIndex = 0
        prepareNextShootoutKick(&so)
        shootout = so
        phase = .penaltyShootout
    }

    private func prepareNextShootoutKick(_ so: inout PenaltyShootoutState) {
        let kickTeam = so.currentKickIndex % 2
        let defTeam = 1 - kickTeam
        so.kickingTeamIndex = kickTeam
        so.kickActiveTimer = 0

        let outfields = athletes.filter { $0.teamIndex == kickTeam && $0.definition.primaryPosition.isOutfield && !$0.isSentOff }
        let round = so.currentKickIndex / 2
        let taker = outfields.isEmpty ? athletes[0] : outfields[round % outfields.count]
        let keeper = athletes.first { $0.teamIndex == defTeam && $0.definition.primaryPosition == .goalkeeper && !$0.isSentOff } ?? athletes[0]

        so.currentTakerIndex = taker.index
        so.currentKeeperIndex = keeper.index

        // Always shoot toward +X right goal during shootout broadcast framing!
        let penSpot = Vec2(pitch.halfLength - 11.0, 0)
        ball.reset(at: Vec3(penSpot, z: BallState.radius))

        for i in athletes.indices {
            if i == taker.index {
                athletes[i].position = Vec3(penSpot.x - 1.6, 0, 0)
                athletes[i].velocity = .zero
                athletes[i].hipYaw = 0
                athletes[i].mode = .idle
            } else if i == keeper.index {
                athletes[i].position = Vec3(pitch.halfLength - 0.12, 0, 0)
                athletes[i].velocity = .zero
                athletes[i].hipYaw = .pi
                athletes[i].mode = .keeperSet
            } else {
                // Line up teammates near center circle!
                athletes[i].position = Vec3(0, Float((i % 11) - 5) * 1.4, 0)
                athletes[i].velocity = .zero
                athletes[i].mode = .idle
            }
        }
        controlledAthleteIndex[kickTeam] = taker.index
        controlledAthleteIndex[defTeam] = keeper.index
    }

    private func stepPenaltyShootoutTick(
        tick: Int,
        dt: Float,
        humanInputsByTeam: [Int: PlayerInputState]
    ) {
        guard var so = shootout else { return }
        if so.winnerTeamIndex != nil {
            phase = .fullTimeCompleted
            return
        }

        so.kickActiveTimer += dt
        let takerIdx = so.currentTakerIndex
        let keeperIdx = so.currentKeeperIndex
        let kickTeam = so.kickingTeamIndex

        // Trigger shot at 0.35 s (either from human shoot input or placed AI corner strike)
        if so.kickActiveTimer >= 0.30 && ball.velocity.length < 0.2 && athletes[takerIdx].activeKick == nil {
            let aimY: Float
            let charge: Float
            if humanControlledTeams.contains(kickTeam), let hIn = humanInputsByTeam[kickTeam], hIn.moveStick.length > 0.15 {
                aimY = MathUtil.clamp(hIn.moveStick.y * 3.25, -3.25, 3.25)
                charge = 0.66
            } else {
                aimY = rng.nextFloat(in: -3.15...3.15)
                charge = rng.nextFloat(in: 0.56...0.80)
            }
            let aim = (Vec2(pitch.halfLength, aimY) - ball.position.xy).normalized
            athletes[takerIdx].position = Vec3(ball.position.x - 0.38, ball.position.y, 0)
            athletes[takerIdx].startKickSwing(kind: .standardShot, aimDirectionXY: aim, chargeNormalized: charge, curveNormalized: 0, ball: ball)
        }

        _ = athletes[takerIdx].stepActiveKick(dt: dt, ball: &ball, rng: &rng, tick: tick, markers: &recentContactMarkers)

        if let gkObs = observationBuffer.delayedSnapshot(delayTicks: awayAI.difficulty.observationDelayTicks) {
            TeamAIController.evaluateGoalkeeperSetAndDive(keeper: &athletes[keeperIdx], observed: gkObs, defendingGoalSignX: 1.0, pitch: pitch)
        }
        athletes[keeperIdx].stepKinematicsAndIK(dt: dt, moveInput: .zero, isSprinting: false, isContaining: true, isShielding: false, ballPosition: ball.position, pitch: pitch, tick: tick, emitPlantedFootMarkers: false, markers: &recentContactMarkers)
        _ = athletes[keeperIdx].attemptGoalkeeperSave(ball: &ball, weather: weather, defendingGoalSignX: 1.0, tick: tick, markers: &recentContactMarkers)

        var crossings: [(signX: Float, crossPos: Vec3)] = []
        ball.step(dt: dt, pitch: pitch, weather: weather, limbCapsules: [], leftGoalNet: &leftGoalNet, rightGoalNet: &rightGoalNet, tick: tick, markers: &recentContactMarkers, goalLineCrossings: &crossings)

        var kickDecided: Bool? = nil
        for c in crossings where c.signX > 0 {
            if abs(c.crossPos.y) <= (pitch.goalHalfInnerWidth - BallState.radius + 0.04) && c.crossPos.z <= (pitch.goalInnerHeight - BallState.radius + 0.04) {
                kickDecided = true
            }
        }
        if kickDecided == nil && (so.kickActiveTimer > 2.6 || ball.velocity.x < -1.0 || abs(ball.position.x) > pitch.halfLength + 0.5) && so.kickActiveTimer > 0.7 {
            kickDecided = false
        }

        if let scored = kickDecided {
            if kickTeam == 0 { so.homeResults.append(scored) } else { so.awayResults.append(scored) }
            so.currentKickIndex += 1

            // Evaluate FIFA 5-round early mathematical clinching + sudden death pairs!
            let hTaken = so.homeResults.count
            let aTaken = so.awayResults.count
            let hScore = so.homeScored
            let aScore = so.awayScored

            if hTaken <= 5 && aTaken <= 5 {
                let hRem = 5 - hTaken
                let aRem = 5 - aTaken
                if hScore > aScore + aRem {
                    so.winnerTeamIndex = 0
                } else if aScore > hScore + hRem {
                    so.winnerTeamIndex = 1
                }
            } else if hTaken == aTaken && hScore != aScore {
                so.winnerTeamIndex = hScore > aScore ? 0 : 1
            }

            if so.winnerTeamIndex == nil {
                prepareNextShootoutKick(&so)
            } else {
                phase = .fullTimeCompleted
            }
        }
        shootout = so
    }

    // MARK: - Possession, Pass Completion & Drill Helpers

    private func findCurrentCarrierAthleteIndex() -> Int? {
        guard ball.position.z < 1.35 else { return nil }
        var bestIdx: Int? = nil
        var bestDist: Float = 1.45
        for a in athletes where !a.isSentOff {
            let d = a.position.xy.distance(to: ball.position.xy)
            if d < bestDist {
                bestDist = d
                bestIdx = a.index
            }
        }
        return bestIdx
    }

    private func updatePossessionAndPassCompletion(tick: Int) {
        if let poss = possessionTeamIndex, poss == 0 || poss == 1 {
            stats[poss].possessionTicks += 1
        }
        guard let lastTouchIdx = ball.lastTouchAthleteIndex, athletes.indices.contains(lastTouchIdx) else { return }
        let touchTeam = athletes[lastTouchIdx].teamIndex

        if let senderTeam = activePassSenderTeam, let senderIdx = activePassSenderAthlete {
            if touchTeam == senderTeam && lastTouchIdx != senderIdx {
                stats[senderTeam].passesCompleted += 1
                activePassSenderTeam = nil
                activePassSenderAthlete = nil
            } else if touchTeam != senderTeam {
                stats[senderTeam].turnoversLost += 1
                activePassSenderTeam = nil
                activePassSenderAthlete = nil
            }
        }

        if possessionTeamIndex != touchTeam {
            if let old = possessionTeamIndex, activePassSenderTeam == nil {
                stats[old].turnoversLost += 1
            }
            possessionTeamIndex = touchTeam
        }
    }

    private func updateModeSpecificDrillsPreStep(tick: Int, dt: Float) {
        if mode == .cushionTurnDrill {
            let dist = athletes[0].position.xy.distance(to: ball.position.xy)
            let spd = ball.velocity.xy.length
            // Expose timing ring aid ONLY in Cushion Turn drill!
            if spd > 1.8 && dist < 8.0 && ball.lastTouchAthleteIndex != 0 {
                drillState.receptionTimingAidETA = dist / spd
            } else {
                drillState.receptionTimingAidETA = nil
            }
        } else {
            // Strictly nil in matches!
            drillState.receptionTimingAidETA = nil
        }
    }

    private func onCushionTurnExecuted(athleteIndex: Int, quality: CushionTurnQuality, tick: Int) {
        guard mode == .cushionTurnDrill && athleteIndex == 0 else { return }
        if quality == .crispInsideWrap || quality == .crispOutsideChop {
            drillState.crispTurnsCompleted += 1
        } else {
            drillState.heavyTouchesCount += 1
        }
        drillState.passStepIndex += 1
        if drillState.passStepIndex < 3 {
            launchNextCushionDrillPass(stepIndex: drillState.passStepIndex)
        } else {
            drillState.isCompleted = true
            drillState.receptionTimingAidETA = nil
            events.append(MatchBroadcastEvent(
                tick: tick,
                matchMinute: 0,
                kind: .drillCompleted,
                teamIndex: 0,
                athleteIndex: 0,
                detail: "Cushion Turn Drill: \(drillState.crispTurnsCompleted)/3 crisp redirects"
            ))
        }
    }

    private func captureObservedSnapshot(tick: Int) -> ObservedWorldSnapshot {
        let carrier = findCurrentCarrierAthleteIndex()
        let obsAthletes = athletes.map { a in
            ObservedAthleteSnapshot(
                index: a.index,
                teamIndex: a.teamIndex,
                slotIndex: a.slotIndex,
                position: a.position.xy,
                velocity: a.velocity.xy,
                hipYaw: a.hipYaw,
                isGoalkeeper: a.definition.primaryPosition == .goalkeeper,
                isSentOff: a.isSentOff
            )
        }
        return ObservedWorldSnapshot(
            tick: tick,
            ballPosition: ball.position,
            ballVelocity: ball.velocity,
            possessionTeam: possessionTeamIndex,
            carrierAthleteIndex: carrier,
            athletes: obsAthletes
        )
    }

    // MARK: - Render Interpolation & Deterministic Replay Verification

    public func makeInterpolatedSnapshot(alpha: Float) -> InterpolatedRenderSnapshot {
        let t = MathUtil.clamp(alpha, 0, 1)
        let interpBallPos = Vec3.lerp(ball.previousPosition, ball.position, t: t)
        let renderedAthletes = athletes.map { a in
            InterpolatedAthleteRenderState(
                index: a.index,
                teamIndex: a.teamIndex,
                position: Vec3.lerp(a.previousPosition, a.position, t: t),
                hipYaw: MathUtil.lerpAngle(from: a.previousHipYaw, to: a.hipYaw, t: t),
                pose: a.pose,
                stamina: a.stamina,
                definition: a.definition
            )
        }
        return InterpolatedRenderSnapshot(
            alpha: t,
            ballPosition: interpBallPos,
            ballOrientation: ball.orientation,
            athletes: renderedAthletes
        )
    }

    /// Computes exact 64-bit FNV-1a state hash across ball, athletes, scores, and clock for multi-display-rate determinism proofs!
    public func computeDeterministicStateHash() -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        // Clock tick deliberately excluded: display-rate catch-up may overshoot the accumulator tick count
        // even though no extra simulation steps are executed past the replay end.
        ChecksumUtil.mixInt(&h, stats[0].goals)
        ChecksumUtil.mixInt(&h, stats[1].goals)
        ChecksumUtil.mixFloat(&h, ball.position.x)
        ChecksumUtil.mixFloat(&h, ball.position.y)
        ChecksumUtil.mixFloat(&h, ball.position.z)
        ChecksumUtil.mixFloat(&h, ball.velocity.x)
        ChecksumUtil.mixFloat(&h, ball.velocity.y)
        ChecksumUtil.mixFloat(&h, ball.velocity.z)
        ChecksumUtil.mixFloat(&h, ball.spin.x)
        ChecksumUtil.mixFloat(&h, ball.spin.y)
        ChecksumUtil.mixFloat(&h, ball.spin.z)
        for a in athletes {
            ChecksumUtil.mixFloat(&h, a.position.x)
            ChecksumUtil.mixFloat(&h, a.position.y)
            ChecksumUtil.mixFloat(&h, a.velocity.x)
            ChecksumUtil.mixFloat(&h, a.velocity.y)
            ChecksumUtil.mixFloat(&h, a.hipYaw)
            ChecksumUtil.mixFloat(&h, a.stamina)
        }
        return h
    }

    /// Executes a `VeloraInputReplay` under any simulated display frame rate (e.g. 30 Hz, 60 Hz, 90 Hz, 120 Hz)
    /// feeding timestamped inputs strictly on their exact simulation tick!
    public static func runReplayAtDisplayRate(
        replay: VeloraInputReplay,
        clubs: [ClubDefinition],
        skillMoves: [SkillMoveDefinition],
        displayHz: Double
    ) -> (finalHash: UInt64, engine: MatchEngine) {
        let home = clubs.first { $0.id == replay.homeClubID } ?? clubs[0]
        let away = clubs.first { $0.id == replay.awayClubID } ?? clubs[min(1, clubs.count - 1)]
        let engine = MatchEngine(
            mode: MatchMode.fromIdentifier(replay.modeIdentifier),
            homeClub: home,
            awayClub: away,
            skillMoves: skillMoves,
            difficulty: replay.difficulty,
            humanControlledTeams: [0],
            weather: replay.weather,
            matchDurationMinutes: replay.matchDurationMinutes,
            seed: replay.seed
        )

        var framesByTick: [Int: PlayerInputState] = [:]
        for f in replay.frames {
            framesByTick[f.tick] = f.input
        }

        let dtFrame = 1.0 / max(15.0, displayHz)
        var latestHeldInput: PlayerInputState = .neutral

        while engine.clock.currentTick < replay.totalTicks {
            _ = engine.clock.advance(frameDeltaSeconds: dtFrame) { tick in
                guard tick < replay.totalTicks else { return }
                if let exactFrame = framesByTick[tick] {
                    latestHeldInput = PlayerInputState(
                        moveStick: exactFrame.moveStick,
                        isSprinting: exactFrame.isSprinting,
                        isContaining: exactFrame.isContaining,
                        isShielding: exactFrame.isShielding,
                        triggeredActions: []
                    )
                    engine.stepFixedTick(tick: tick, humanInputsByTeam: [0: exactFrame])
                } else {
                    engine.stepFixedTick(tick: tick, humanInputsByTeam: [0: latestHeldInput])
                }
            }
        }

        return (engine.computeDeterministicStateHash(), engine)
    }
}
