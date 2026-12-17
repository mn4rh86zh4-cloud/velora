import Foundation

// MARK: - Two-Bone Analytical Leg IK & 19-Bone Athlete Pose

public struct LegIKSolution: Sendable, Codable, Equatable {
    public var hip: Vec3
    public var knee: Vec3
    public var ankle: Vec3
    public var toe: Vec3
    public var isTargetWithinReach: Bool

    public init(hip: Vec3, knee: Vec3, ankle: Vec3, toe: Vec3, isTargetWithinReach: Bool) {
        self.hip = hip
        self.knee = knee
        self.ankle = ankle
        self.toe = toe
        self.isTargetWithinReach = isTargetWithinReach
    }
}

public enum LegIKSolver {
    /// Analytical law-of-cosines 2-bone limb IK solver with strict anatomical extension clamping (never stretches bones).
    public static func solveLeg(
        hip: Vec3,
        desiredAnkle: Vec3,
        kneeBendForward: Vec3,
        footForward: Vec3,
        thighLength: Float,
        shinLength: Float,
        footLength: Float
    ) -> LegIKSolution {
        let toTarget = desiredAnkle - hip
        let rawDist = toTarget.length
        let maxReach = (thighLength + shinLength) * 0.996
        let minReach = abs(thighLength - shinLength) + 0.06
        let reachable = rawDist <= (thighLength + shinLength + 0.035)

        let dir = rawDist > 1e-5 ? (toTarget / rawDist) : -Vec3.unitZ
        let clampedDist = MathUtil.clamp(rawDist, minReach, maxReach)
        let solvedAnkle = hip + dir * clampedDist

        // Law of cosines at hip joint: c^2 = a^2 + b^2 - 2ab cos(gamma)
        let cosHipAngle = MathUtil.clamp(
            (thighLength * thighLength + clampedDist * clampedDist - shinLength * shinLength) /
            max(1e-5, 2.0 * thighLength * clampedDist),
            -1.0,
            1.0
        )
        let sinHipAngle = sqrt(max(0.0, 1.0 - cosHipAngle * cosHipAngle))

        // Project kneeBendForward perpendicular to hip->ankle axis
        var bendAxis = kneeBendForward - dir * kneeBendForward.dot(dir)
        if bendAxis.lengthSquared < 1e-6 {
            bendAxis = Vec3.unitX - dir * Vec3.unitX.dot(dir)
        }
        bendAxis = bendAxis.normalized

        let knee = hip + dir * (thighLength * cosHipAngle) + bendAxis * (thighLength * sinHipAngle)
        var flatFootFwd = Vec3(footForward.x, footForward.y, min(0.25, max(-0.35, footForward.z))).normalized
        if flatFootFwd.lengthSquared < 1e-5 {
            flatFootFwd = Vec3.unitX
        }
        let toe = Vec3(
            solvedAnkle.x + flatFootFwd.x * footLength,
            solvedAnkle.y + flatFootFwd.y * footLength,
            max(0.015, solvedAnkle.z - 0.025 + flatFootFwd.z * footLength)
        )
        return LegIKSolution(
            hip: hip,
            knee: knee,
            ankle: solvedAnkle,
            toe: toe,
            isTargetWithinReach: reachable
        )
    }
}

/// 19-bone world joint positions used both for swept limb capsule collision and GPU vertex skinning matrices
public struct AthletePose: Sendable, Codable, Equatable {
    public var pelvis: Vec3
    public var chest: Vec3
    public var head: Vec3
    public var shoulderL: Vec3
    public var elbowL: Vec3
    public var handL: Vec3
    public var shoulderR: Vec3
    public var elbowR: Vec3
    public var handR: Vec3
    public var leftLeg: LegIKSolution
    public var rightLeg: LegIKSolution
    public var torsoLeanPitch: Float
    public var torsoRoll: Float

    public static func neutral(at groundPos: Vec3, yaw: Float = 0, height: Float = 1.80) -> AthletePose {
        let fwd = Vec3(cos(yaw), sin(yaw), 0)
        let left = Vec3(-sin(yaw), cos(yaw), 0)
        let pelvisZ = 0.52 * height
        let pelvis = Vec3(groundPos.x, groundPos.y, pelvisZ)
        let chest = Vec3(groundPos.x, groundPos.y, 0.75 * height)
        let head = Vec3(groundPos.x, groundPos.y, 0.93 * height)
        let shHalf = 0.115 * height
        let hipHalf = 0.056 * height
        let thigh = 0.245 * height
        let shin = 0.245 * height
        let foot = 0.135 * height
        let ankleZ = 0.042 * height

        let hipL = pelvis + left * hipHalf
        let hipR = pelvis - left * hipHalf
        leftStanceActive = leftStanceLocal
        leftPlantedWorldPos = leftAnchorLocal
        rightStanceActive = rightStanceLocal
        rightPlantedWorldPos = rightAnchorLocal

        let legL = LegIKSolver.solveLeg(
            hip: hipL,
            desiredAnkle: Vec3(hipL.x, hipL.y, ankleZ),
            kneeBendForward: fwd,
            footForward: fwd,
            thighLength: thigh,
            shinLength: shin,
            footLength: foot
        )
        let legR = LegIKSolver.solveLeg(
            hip: hipR,
            desiredAnkle: Vec3(hipR.x, hipR.y, ankleZ),
            kneeBendForward: fwd,
            footForward: fwd,
            thighLength: thigh,
            shinLength: shin,
            footLength: foot
        )
        let shL = chest + left * shHalf
        let shR = chest - left * shHalf
        return AthletePose(
            pelvis: pelvis,
            chest: chest,
            head: head,
            shoulderL: shL,
            elbowL: shL + left * 0.03 - Vec3(0, 0, 0.15 * height),
            handL: shL + left * 0.04 + fwd * 0.05 - Vec3(0, 0, 0.29 * height),
            shoulderR: shR,
            elbowR: shR - left * 0.03 - Vec3(0, 0, 0.15 * height),
            handR: shR - left * 0.04 + fwd * 0.05 - Vec3(0, 0, 0.29 * height),
            leftLeg: legL,
            rightLeg: legR,
            torsoLeanPitch: 0.05,
            torsoRoll: 0.0
        )
    }
}

// MARK: - Athlete Action & Locomotion States

public enum AthleteLocomotionMode: String, Sendable, Codable, Equatable {
    case idle
    case run
    case brakingPlant       // Mandatory braking step on high-speed reversal
    case jockeyContain      // Lateral defensive shuffle keeping hips squared to ball
    case backpedal          // Backward defensive steps
    case shielding          // Body between defender and ball
    case skillMove          // Executing 1 of 8 data-driven skill moves
    case kicking            // Aligned swing toward predicted ball contact
    case headingJump        // Aerial header leap
    case standingTackle     // Timed foot lunge
    case slideTackle        // Committed turf slide
    case stumble            // Off-balance recovery after challenge/repetition
    case keeperSet          // Pre-shot lowered stance
    case keeperDive         // Reach-bounded physical dive
}

public enum KickIntentKind: String, Sendable, Codable, Equatable {
    case groundPass
    case drivenPass
    case loftedPass
    case throughBall
    case loftedThrough
    case standardShot
    case finesseShot
    case chipShot
    case volleyShot
    case clearance
}

public struct ActiveSkillState: Sendable, Codable, Equatable {
    public var definition: SkillMoveDefinition
    public var elapsed: Float
    public var entryYaw: Float
    public var entrySpeed: Float
    public var firedContactIndices: [Int]
    public var wasCancelled: Bool

    public init(definition: SkillMoveDefinition, entryYaw: Float, entrySpeed: Float) {
        self.definition = definition
        self.elapsed = 0
        self.entryYaw = entryYaw
        self.entrySpeed = entrySpeed
        self.firedContactIndices = []
        self.wasCancelled = false
    }

    public var isCommitted: Bool {
        elapsed >= definition.commitmentTime
    }

    public var isInTackleWindow: Bool {
        elapsed >= definition.tackleWindowStart && elapsed <= definition.tackleWindowEnd
    }
}

public struct ActiveKickSwing: Sendable, Codable, Equatable {
    public var kind: KickIntentKind
    public var kickingFoot: PreferredFoot
    public var aimDirectionXY: Vec2
    public var chargeNormalized: Float      // 0..1
    public var curveNormalized: Float       // -1..+1 finesse curl
    public var elapsed: Float
    public var contactTime: Float           // e.g., 0.10 s
    public var totalDuration: Float         // e.g., 0.28 s
    public var predictedContactBallPos: Vec3
    public var hasEvaluatedContact: Bool
    public var didMissUnreachable: Bool

    public init(
        kind: KickIntentKind,
        kickingFoot: PreferredFoot,
        aimDirectionXY: Vec2,
        chargeNormalized: Float,
        curveNormalized: Float,
        contactTime: Float = 0.095,
        totalDuration: Float = 0.26,
        predictedContactBallPos: Vec3
    ) {
        self.kind = kind
        self.kickingFoot = kickingFoot
        self.aimDirectionXY = aimDirectionXY.lengthSquared > 1e-6 ? aimDirectionXY.normalized : Vec2.unitX
        self.chargeNormalized = MathUtil.clamp(chargeNormalized, 0, 1)
        self.curveNormalized = MathUtil.clamp(curveNormalized, -1, 1)
        self.elapsed = 0
        self.contactTime = contactTime
        self.totalDuration = totalDuration
        self.predictedContactBallPos = predictedContactBallPos
        self.hasEvaluatedContact = false
        self.didMissUnreachable = false
    }
}

public enum CushionTurnQuality: String, Sendable, Codable, Equatable {
    case crispInsideWrap
    case crispOutsideChop
    case lateHeavyTouch
}

// MARK: - Complete Simulated Athlete State

public struct AthleteState: Sendable, Codable, Equatable {
    public var index: Int
    public var teamIndex: Int           // 0 = Home, 1 = Away
    public var slotIndex: Int           // 0..10 tactical formation slot
    public var definition: PlayerDefinition

    // Metric Kinematics
    public var position: Vec3           // Ground/root XY + jump Z offset
    public var previousPosition: Vec3
    public var velocity: Vec3
    public var hipYaw: Float            // Radians in [-pi, pi]
    public var previousHipYaw: Float
    public var torsoYaw: Float

    // Gait & Planted Foot IK Anchors (eliminates foot sliding)
    public var gaitPhase: Float         // [0, 1): [0, 0.45) left stance, [0.5, 0.95) right stance
    public var leftPlantedWorldPos: Vec3?
    public var rightPlantedWorldPos: Vec3?
    public var leftStanceActive: Bool
    public var rightStanceActive: Bool
    public var pose: AthletePose

    // Action, Balance & Fatigue
    public var mode: AthleteLocomotionMode
    public var modeTimer: Float
    public var brakingTargetDir: Vec2
    public var stamina: Float                   // 0.15 .. 1.0
    public var balance: Float                   // 0.10 .. 1.0
    public var dribbleTouchCooldown: Float
    public var sprintReleasedAgo: Float         // Tracks pre-reception sprint ease-off for Cushion Turn!
    public var wasSprintingLastTick: Bool

    // Repeated Skill Move Chain Fatigue
    public var skillChainCount: Int
    public var skillChainDecayTimer: Float
    public var skillRecoveryTimer: Float
    public var activeSkill: ActiveSkillState?
    public var activeKick: ActiveKickSwing?
    public var lastCushionTurnQuality: CushionTurnQuality?

    // Goalkeeper Dive & Recovery
    public var keeperDiveTarget: Vec3
    public var keeperReactionCooldown: Float

    // Discipline
    public var yellowCards: Int
    public var isSentOff: Bool

    public init(
        index: Int,
        teamIndex: Int,
        slotIndex: Int,
        definition: PlayerDefinition,
        spawnPosition: Vec2,
        facingYaw: Float
    ) {
        self.index = index
        self.teamIndex = teamIndex
        self.slotIndex = slotIndex
        self.definition = definition
        self.position = Vec3(spawnPosition, z: 0)
        self.previousPosition = Vec3(spawnPosition, z: 0)
        self.velocity = .zero
        self.hipYaw = facingYaw
        self.previousHipYaw = facingYaw
        self.torsoYaw = facingYaw
        self.gaitPhase = Float(index % 7) * 0.14
        self.leftPlantedWorldPos = nil
        self.rightPlantedWorldPos = nil
        self.leftStanceActive = false
        self.rightStanceActive = false
        self.pose = AthletePose.neutral(at: Vec3(spawnPosition, z: 0), yaw: facingYaw, height: definition.heightMeters)
        self.mode = .idle
        self.modeTimer = 0
        self.brakingTargetDir = .zero
        self.stamina = 1.0
        self.balance = 1.0
        self.dribbleTouchCooldown = 0
        self.sprintReleasedAgo = 1.0
        self.wasSprintingLastTick = false
        self.skillChainCount = 0
        self.skillChainDecayTimer = 0
        self.skillRecoveryTimer = 0
        self.activeSkill = nil
        self.activeKick = nil
        self.lastCushionTurnQuality = nil
        self.keeperDiveTarget = Vec3(spawnPosition, z: 0.9)
        self.keeperReactionCooldown = 0
        self.yellowCards = 0
        self.isSentOff = false
    }

    // MARK: - Attribute-Scaled Physical Capabilities (Identical for Human & AI!)

    public var topSprintSpeed: Float {
        // 7.5 m/s (pace 50) to 9.25 m/s (pace 95), tapered by severe fatigue
        let base = 6.05 + (Float(definition.attributes.pace) / 100.0) * 3.35
        let fatigueFactor: Float = 0.84 + 0.16 * MathUtil.clamp(stamina, 0.15, 1.0)
        return base * fatigueFactor
    }

    public var cruiseRunSpeed: Float {
        topSprintSpeed * 0.76
    }

    public var peakAcceleration: Float {
        let base = 4.8 + (Float(definition.attributes.acceleration) / 100.0) * 2.8
        let fatigueFactor: Float = 0.80 + 0.20 * stamina
        let recoveryPenalty: Float = skillRecoveryTimer > 0 ? 0.76 : 1.0
        return base * fatigueFactor * recoveryPenalty
    }

    public var brakingDeceleration: Float {
        8.6 + (Float(definition.attributes.dribbling) / 100.0) * 1.9
    }

    public var thighLength: Float { 0.245 * definition.heightMeters }
    public var shinLength: Float { 0.245 * definition.heightMeters }
    public var footLength: Float { 0.138 * definition.heightMeters }
    public var anatomicalLegReach: Float { thighLength + shinLength + 0.10 }

    /// Swept collision capsules for shins, thighs, torso (and hands for Goalkeeper)
    public func collisionCapsules(includeKeeperHands: Bool) -> [Capsule3D] {
        guard !isSentOff else { return [] }
        let scale = definition.buildType.limbThicknessScale
        var caps: [Capsule3D] = []
        caps.reserveCapacity(includeKeeperHands ? 6 : 4)
        // Torso capsule
        caps.append(Capsule3D(a: pose.pelvis, b: pose.chest, radius: 0.155 * scale, velocity: velocity))
        // Left & Right shin-foot defensive block capsules
        caps.append(Capsule3D(a: pose.leftLeg.knee, b: pose.leftLeg.ankle, radius: 0.068 * scale, velocity: velocity))
        caps.append(Capsule3D(a: pose.rightLeg.knee, b: pose.rightLeg.ankle, radius: 0.068 * scale, velocity: velocity))
        if includeKeeperHands {
            caps.append(Capsule3D(a: pose.elbowL, b: pose.handL, radius: 0.085, velocity: velocity))
            caps.append(Capsule3D(a: pose.elbowR, b: pose.handR, radius: 0.085, velocity: velocity))
        }
        return caps
    }

    // MARK: - Locomotion, Braking Step, Gait & Analytical Leg IK Step

    public mutating func stepKinematicsAndIK(
        dt: Float,
        moveInput: Vec2,
        isSprinting: Bool,
        isContaining: Bool,
        isShielding: Bool,
        ballPosition: Vec3,
        pitch: PitchDimensions,
        tick: Int,
        emitPlantedFootMarkers: Bool,
        markers: inout [ContactMarker]
    ) {
        guard !isSentOff else { return }
        previousPosition = position
        previousHipYaw = hipYaw

        // Track sprint release timing for Cushion Turn
        if isSprinting {
            sprintReleasedAgo = 0
        } else {
            sprintReleasedAgo = min(5.0, sprintReleasedAgo + dt)
        }
        wasSprintingLastTick = isSprinting

        // Cooldowns & chain fatigue decay
        if dribbleTouchCooldown > 0 { dribbleTouchCooldown = max(0, dribbleTouchCooldown - dt) }
        if skillRecoveryTimer > 0 { skillRecoveryTimer = max(0, skillRecoveryTimer - dt) }
        if keeperReactionCooldown > 0 { keeperReactionCooldown = max(0, keeperReactionCooldown - dt) }
        if skillChainDecayTimer > 0 {
            skillChainDecayTimer -= dt
            if skillChainDecayTimer <= 0 {
                skillChainCount = max(0, skillChainCount - 1)
                skillChainDecayTimer = skillChainCount > 0 ? 2.5 : 0
            }
        }

        // Balance natural recovery
        balance = min(1.0, balance + (0.65 + 0.35 * Float(definition.attributes.composure) / 100.0) * dt)

        let moveMag = MathUtil.clamp(moveInput.length, 0, 1)
        let moveDir = moveMag > 0.02 ? moveInput.normalized : .zero
        let currentSpeedXY = velocity.xy.length
        let toBallXY = (ballPosition.xy - position.xy)
        let angleToBall = toBallXY.lengthSquared > 1e-4 ? toBallXY.angle : hipYaw

        // Handle committed/timed modes first
        switch mode {
        case .brakingPlant:
            modeTimer -= dt
            let decel = brakingDeceleration * 1.18
            let vxy = velocity.xy
            let spd = vxy.length
            if spd <= decel * dt {
                velocity.x = 0
                velocity.y = 0
            } else {
                let nextV = vxy - (vxy / spd) * (decel * dt)
                velocity.x = nextV.x
                velocity.y = nextV.y
            }
            // Pre-rotate hips toward intended reversal exit during plant
            if brakingTargetDir.lengthSquared > 0.01 {
                let maxTurn: Float = 9.5 * dt
                let delta = MathUtil.clamp(MathUtil.angleDelta(from: hipYaw, to: brakingTargetDir.angle), -maxTurn, maxTurn)
                hipYaw = MathUtil.wrapAngle(hipYaw + delta)
            }
            if modeTimer <= 0 || velocity.xy.length < 1.15 {
                mode = .run
            }

        case .slideTackle:
            modeTimer -= dt
            let slideFriction: Float = 5.4
            let spd = velocity.xy.length
            if spd > 0 {
                let nextSpd = max(0, spd - slideFriction * dt)
                let scaled = velocity.xy * (nextSpd / spd)
                velocity.x = scaled.x
                velocity.y = scaled.y
            }
            if modeTimer <= 0 {
                mode = .stumble
                modeTimer = 0.24
                balance = min(balance, 0.55)
            }

        case .standingTackle:
            modeTimer -= dt
            velocity.x *= max(0, 1.0 - 4.5 * dt)
            velocity.y *= max(0, 1.0 - 4.5 * dt)
            if modeTimer <= 0 {
                mode = .run
            }

        case .stumble:
            modeTimer -= dt
            let targetV = moveDir * (cruiseRunSpeed * 0.48 * moveMag)
            let dv = (targetV - velocity.xy).clamped(maxLength: 4.0 * dt)
            velocity.x += dv.x
            velocity.y += dv.y
            if modeTimer <= 0 {
                mode = .run
            }

        case .keeperDive:
            modeTimer -= dt
            // Parabolic flight & turf slide
            if position.z > 0 || velocity.z > 0 {
                velocity.z -= BallState.gravity * dt
                position.z = max(0, position.z + velocity.z * dt)
            } else {
                velocity.x *= max(0, 1.0 - 5.2 * dt)
                velocity.y *= max(0, 1.0 - 5.2 * dt)
            }
            if modeTimer <= 0 && position.z <= 0.01 {
                position.z = 0
                velocity.z = 0
                mode = .idle
                keeperReactionCooldown = 0.16 // Rebound scramble recovery!
            }

        case .headingJump:
            modeTimer -= dt
            velocity.z -= BallState.gravity * dt
            position.z = max(0, position.z + velocity.z * dt)
            if position.z <= 0 && modeTimer <= 0.12 {
                position.z = 0
                velocity.z = 0
                mode = .run
            }

        case .skillMove:
            if let skill = activeSkill {
                let fwd = Vec2.fromAngle(skill.entryYaw)
                let exitAngle = skill.entryYaw + skill.definition.resolvedExitAngleRadians(for: definition.preferredFoot)
                let progress = MathUtil.clamp(skill.elapsed / max(0.1, skill.definition.totalDuration), 0, 1)
                let blendedDir = Vec2.lerp(fwd, Vec2.fromAngle(exitAngle), t: progress).normalized
                let chainSlowdown = max(0.68, 1.0 - Float(max(0, skillChainCount - 1)) * 0.11)
                let targetSpd = MathUtil.lerp(skill.entrySpeed, min(topSprintSpeed * 0.92, skill.definition.exitBallSpeed * 0.95), t: progress) * chainSlowdown
                let desiredV = blendedDir * targetSpd
                let dv = (desiredV - velocity.xy).clamped(maxLength: 16.0 * dt)
                velocity.x += dv.x
                velocity.y += dv.y
                let maxTurn = 11.0 * dt
                let delta = MathUtil.clamp(MathUtil.angleDelta(from: hipYaw, to: blendedDir.angle), -maxTurn, maxTurn)
                hipYaw = MathUtil.wrapAngle(hipYaw + delta)
            } else {
                mode = .run
            }

        case .kicking:
            // Slight deceleration through plant foot during kick swing
            velocity.x *= max(0, 1.0 - 2.6 * dt)
            velocity.y *= max(0, 1.0 - 2.6 * dt)

        case .keeperSet, .idle, .run, .jockeyContain, .backpedal, .shielding:
            // Check mandatory braking step on high-speed reversal (> 4.2 m/s and > 115 deg reversal)
            if moveMag > 0.35 && currentSpeedXY > 4.2 {
                let cosAngle = velocity.xy.normalized.dot(moveDir)
                if cosAngle < -0.4226 { // cos(115 deg) = -0.4226
                    mode = .brakingPlant
                    modeTimer = 0.19 + (currentSpeedXY - 4.2) * 0.015
                    brakingTargetDir = moveDir
                    stamina = max(0.15, stamina - 0.0025)
                    break
                }
            }

            if isShielding && toBallXY.lengthSquared < 4.5 {
                mode = .shielding
                // Face away from nearest pressure or hold lateral stance at low speed
                let desiredV = moveDir * min(2.6, cruiseRunSpeed * 0.42) * moveMag
                let dv = (desiredV - velocity.xy).clamped(maxLength: peakAcceleration * dt)
                velocity.x += dv.x
                velocity.y += dv.y
                let maxTurn: Float = 7.0 * dt
                let targetYaw = moveMag > 0.2 ? moveDir.angle : hipYaw
                hipYaw = MathUtil.wrapAngle(hipYaw + MathUtil.clamp(MathUtil.angleDelta(from: hipYaw, to: targetYaw), -maxTurn, maxTurn))
            } else if isContaining {
                mode = .jockeyContain
                // Hips stay squared to the ball while shuffling laterally/diagonally up to 4.15 m/s
                let jockeyMaxSpeed: Float = 3.35 + (Float(definition.attributes.defending) / 100.0) * 0.95
                let desiredV = moveDir * (jockeyMaxSpeed * moveMag)
                let dv = (desiredV - velocity.xy).clamped(maxLength: (peakAcceleration * 1.15) * dt)
                velocity.x += dv.x
                velocity.y += dv.y
                let maxTurn: Float = 10.5 * dt
                let delta = MathUtil.clamp(MathUtil.angleDelta(from: hipYaw, to: angleToBall), -maxTurn, maxTurn)
                hipYaw = MathUtil.wrapAngle(hipYaw + delta)
            } else if moveMag > 0.03 {
                // Check if stepping backward briefly relative to ball when near play
                let facingVec = Vec2.fromAngle(hipYaw)
                let alignment = facingVec.dot(moveDir)
                let targetTopSpeed = isSprinting ? topSprintSpeed : cruiseRunSpeed

                if !isSprinting && alignment < -0.45 && toBallXY.length < 11.0 && moveMag < 0.72 {
                    mode = .backpedal
                    let backSpeed: Float = min(3.45, cruiseRunSpeed * 0.52) * moveMag
                    let desiredV = moveDir * backSpeed
                    let dv = (desiredV - velocity.xy).clamped(maxLength: peakAcceleration * 0.85 * dt)
                    velocity.x += dv.x
                    velocity.y += dv.y
                    let maxTurn: Float = 7.5 * dt
                    let delta = MathUtil.clamp(MathUtil.angleDelta(from: hipYaw, to: angleToBall), -maxTurn, maxTurn)
                    hipYaw = MathUtil.wrapAngle(hipYaw + delta)
                } else {
                    mode = .run
                    // Hip rotation rate tapers as sprint velocity climbs (prevents instant robotic snaps)
                    let speedRatio = MathUtil.clamp(currentSpeedXY / max(1.0, topSprintSpeed), 0, 1)
                    let maxYawRate = MathUtil.lerp(12.5, 5.2, t: speedRatio)
                    let deltaYaw = MathUtil.clamp(MathUtil.angleDelta(from: hipYaw, to: moveDir.angle), -maxYawRate * dt, maxYawRate * dt)
                    hipYaw = MathUtil.wrapAngle(hipYaw + deltaYaw)

                    // Forward vs lateral acceleration anisotropy
                    let newFacing = Vec2.fromAngle(hipYaw)
                    let turnAlignment = max(0.35, (newFacing.dot(moveDir) + 1.0) * 0.5)
                    let desiredSpeed = targetTopSpeed * moveMag * (0.62 + 0.38 * turnAlignment)
                    let desiredV = moveDir * desiredSpeed
                    let dv = desiredV - velocity.xy
                    let isDecelerating = desiredV.lengthSquared < velocity.xy.lengthSquared
                    let maxAcc = isDecelerating ? brakingDeceleration : (peakAcceleration * (1.0 - 0.32 * speedRatio * speedRatio))
                    let clampedDv = dv.clamped(maxLength: maxAcc * dt)
                    velocity.x += clampedDv.x
                    velocity.y += clampedDv.y
                }
            } else {
                // Smooth stop deceleration
                let spd = velocity.xy.length
                let decel = brakingDeceleration * dt
                if spd <= decel {
                    velocity.x = 0
                    velocity.y = 0
                    if mode != .keeperSet { mode = .idle }
                } else {
                    let nextV = velocity.xy * ((spd - decel) / spd)
                    velocity.x = nextV.x
                    velocity.y = nextV.y
                }
            }
        }

        // Integrate XY position and clamp to stadium perimeter apron
        position.x = MathUtil.clamp(position.x + velocity.x * dt, -pitch.halfLength - 3.2, pitch.halfLength + 3.2)
        position.y = MathUtil.clamp(position.y + velocity.y * dt, -pitch.halfWidth - 3.0, pitch.halfWidth + 3.0)

        // Continuous stamina consumption & recovery
        let groundSpd = velocity.xy.length
        if groundSpd > cruiseRunSpeed * 1.03 {
            let drainRate: Float = 0.0068 * (groundSpd / max(1.0, topSprintSpeed))
            stamina = max(0.15, stamina - drainRate * dt)
        } else if groundSpd < 2.2 {
            stamina = min(1.0, stamina + 0.0032 * dt)
        }

        // Advance gait phase strictly proportional to ground travel (1:1 stride matching, zero foot sliding!)
        let strideLength = MathUtil.clamp(0.95 + 0.24 * groundSpd, 0.95, 2.85) * (definition.heightMeters / 1.80)
        if groundSpd > 0.08 && position.z <= 0.05 {
            gaitPhase = fmod(gaitPhase + (groundSpd / strideLength) * dt, 1.0)
        }

        // Solve 19-bone pose + planted foot 2-bone analytical leg IK
        updatePoseWithLegIK(
            dt: dt,
            strideLength: strideLength,
            ballPosition: ballPosition,
            tick: tick,
            emitPlantedFootMarkers: emitPlantedFootMarkers,
            markers: &markers
        )
    }

    // MARK: - Procedural Animation Blending + Two-Bone Planted-Foot Leg IK

    private mutating func updatePoseWithLegIK(
        dt: Float,
        strideLength: Float,
        ballPosition: Vec3,
        tick: Int,
        emitPlantedFootMarkers: Bool,
        markers: inout [ContactMarker]
    ) {
        let H = definition.heightMeters
        let fwd = Vec3(cos(hipYaw), sin(hipYaw), 0)
        let left = Vec3(-sin(hipYaw), cos(hipYaw), 0)
        let groundSpd = velocity.xy.length
        let speedNorm = MathUtil.clamp(groundSpd / max(1.0, topSprintSpeed), 0, 1)

        // Pelvis vertical oscillation & crouched drop (clamped to <= 0.11 m per brief!)
        var pelvisDrop: Float = 0.0
        switch mode {
        case .brakingPlant:  pelvisDrop = 0.085
        case .jockeyContain: pelvisDrop = 0.075
        case .keeperSet:     pelvisDrop = 0.095
        case .shielding:     pelvisDrop = 0.065
        case .stumble:       pelvisDrop = 0.060
        case .slideTackle:   pelvisDrop = 0.110
        default:
            let bob = groundSpd > 0.2 ? abs(sin(gaitPhase * 2.0 * .pi)) * 0.028 * speedNorm : 0.0
            pelvisDrop = 0.025 * speedNorm + bob
        }
        pelvisDrop = MathUtil.clamp(pelvisDrop, 0.0, 0.11)

        let basePelvisZ = 0.52 * H + position.z - pelvisDrop
        let pelvis = Vec3(position.x, position.y, max(0.18 * H, basePelvisZ))
        let leanPitch: Float = (mode == .brakingPlant) ? -0.14 : (0.04 + 0.18 * speedNorm)
        let chestOffset = fwd * (0.23 * H * sin(leanPitch)) + Vec3(0, 0, 0.23 * H * cos(leanPitch))
        let chest = pelvis + chestOffset
        let head = chest + fwd * 0.03 + Vec3(0, 0, 0.175 * H)

        let hipHalf = 0.056 * H * definition.buildType.shoulderWidthScale
        let hipL = pelvis + left * hipHalf
        let hipR = pelvis - left * hipHalf
        let ankleBaseZ: Float = 0.042 * H

        // Determine left/right stance phases: Left [0.00, 0.44), Right [0.50, 0.94)
        let isGroundedLocomotion = (position.z < 0.04) && (mode != .keeperDive) && (mode != .slideTackle)
        let inLeftStance = isGroundedLocomotion && (groundSpd < 0.15 || (gaitPhase >= 0.0 && gaitPhase < 0.44))
        let inRightStance = isGroundedLocomotion && (groundSpd < 0.15 || (gaitPhase >= 0.50 && gaitPhase < 0.94))

        // Copy stance state into locals: passing stored properties inout to a method on self is an exclusivity violation.
        var leftStanceLocal = leftStanceActive
        var leftAnchorLocal = leftPlantedWorldPos
        var rightStanceLocal = rightStanceActive
        var rightAnchorLocal = rightPlantedWorldPos

        // Left Foot Target (world-locked during stance; arc trajectory during swing or active left-foot kick)
        let desiredAnkleL = computeFootAnkleTarget(
            isLeft: true,
            inStance: inLeftStance,
            wasInStance: &leftStanceLocal,
            plantedAnchor: &leftAnchorLocal,
            hipPos: hipL,
            fwd: fwd,
            left: left,
            ankleBaseZ: ankleBaseZ,
            strideLength: strideLength,
            groundSpd: groundSpd,
            phaseOffset: 0.0,
            tick: tick,
            emitMarker: emitPlantedFootMarkers,
            markers: &markers
        )

        // Right Foot Target
        let desiredAnkleR = computeFootAnkleTarget(
            isLeft: false,
            inStance: inRightStance,
            wasInStance: &rightStanceLocal,
            plantedAnchor: &rightAnchorLocal,
            hipPos: hipR,
            fwd: fwd,
            left: left,
            ankleBaseZ: ankleBaseZ,
            strideLength: strideLength,
            groundSpd: groundSpd,
            phaseOffset: 0.5,
            tick: tick,
            emitMarker: emitPlantedFootMarkers,
            markers: &markers
        )

        leftStanceActive = leftStanceLocal
        leftPlantedWorldPos = leftAnchorLocal
        rightStanceActive = rightStanceLocal
        rightPlantedWorldPos = rightAnchorLocal

        let legL = LegIKSolver.solveLeg(
            hip: hipL,
            desiredAnkle: desiredAnkleL,
            kneeBendForward: fwd + left * 0.08,
            footForward: fwd,
            thighLength: thighLength,
            shinLength: shinLength,
            footLength: footLength
        )
        let legR = LegIKSolver.solveLeg(
            hip: hipR,
            desiredAnkle: desiredAnkleR,
            kneeBendForward: fwd - left * 0.08,
            footForward: fwd,
            thighLength: thighLength,
            shinLength: shinLength,
            footLength: footLength
        )

        // Counter-swinging arms (or goalkeeper reach extension during dive/save!)
        let shHalf = 0.118 * H * definition.buildType.shoulderWidthScale
        let shL = chest + left * shHalf
        let shR = chest - left * shHalf
        let armSwing = sin(gaitPhase * 2.0 * .pi) * (0.18 * H * speedNorm)

        let elbowL: Vec3
        let handL: Vec3
        let elbowR: Vec3
        let handR: Vec3

        if definition.primaryPosition == .goalkeeper && (mode == .keeperDive || (ballPosition - chest).length < 2.2) {
            let reachDirL = (ballPosition + left * 0.11 - shL).normalized
            let reachDirR = (ballPosition - left * 0.11 - shR).normalized
            let armExtension: Float = (mode == .keeperDive) ? 0.34 * H : 0.24 * H
            elbowL = shL + reachDirL * (armExtension * 0.52)
            handL = shL + reachDirL * armExtension
            elbowR = shR + reachDirR * (armExtension * 0.52)
            handR = shR + reachDirR * armExtension
        } else {
            elbowL = shL + left * 0.035 - fwd * (armSwing * 0.5) - Vec3(0, 0, 0.15 * H)
            handL = elbowL + fwd * (0.09 * H - armSwing * 0.65) - Vec3(0, 0, 0.12 * H)
            elbowR = shR - left * 0.035 + fwd * (armSwing * 0.5) - Vec3(0, 0, 0.15 * H)
            handR = elbowR + fwd * (0.09 * H + armSwing * 0.65) - Vec3(0, 0, 0.12 * H)
        }

        pose = AthletePose(
            pelvis: pelvis,
            chest: chest,
            head: head,
            shoulderL: shL,
            elbowL: elbowL,
            handL: handL,
            shoulderR: shR,
            elbowR: elbowR,
            handR: handR,
            leftLeg: legL,
            rightLeg: legR,
            torsoLeanPitch: leanPitch,
            torsoRoll: 0
        )
    }

    private func computeFootAnkleTarget(
        isLeft: Bool,
        inStance: Bool,
        wasInStance: inout Bool,
        plantedAnchor: inout Vec3?,
        hipPos: Vec3,
        fwd: Vec3,
        left: Vec3,
        ankleBaseZ: Float,
        strideLength: Float,
        groundSpd: Float,
        phaseOffset: Float,
        tick: Int,
        emitMarker: Bool,
        markers: inout [ContactMarker]
    ) -> Vec3 {
        let footSide: PreferredFoot = isLeft ? .left : .right

        // 1. Kicking swing overrides the kicking foot to align directly with predicted ball contact!
        if let kick = activeKick, kick.kickingFoot == footSide {
            let total = max(0.05, kick.totalDuration)
            let cTime = max(0.02, kick.contactTime)
            if kick.elapsed <= cTime {
                let t = kick.elapsed / cTime
                let backswingPos = Vec3(hipPos.x, hipPos.y, ankleBaseZ + 0.22) - fwd * 0.34
                // smoothly swing through backswing -> predicted ball contact point
                let swingT = t * t * (3.0 - 2.0 * t)
                return Vec3.lerp(backswingPos, kick.predictedContactBallPos, t: swingT)
            } else {
                let t = MathUtil.clamp((kick.elapsed - cTime) / max(0.02, total - cTime), 0, 1)
                let followThrough = kick.predictedContactBallPos + Vec3(kick.aimDirectionXY * 0.35, z: 0.14)
                let restPos = Vec3(hipPos.x, hipPos.y, ankleBaseZ) + fwd * 0.12
                return Vec3.lerp(followThrough, restPos, t: t)
            }
        }

        // 2. Slide tackle lead leg extension
        if mode == .slideTackle {
            if footSide == definition.preferredFoot {
                return Vec3(hipPos.x, hipPos.y, ankleBaseZ) + fwd * (thighLength + shinLength) * 0.88
            } else {
                return Vec3(hipPos.x, hipPos.y, ankleBaseZ + 0.04) - fwd * 0.12
            }
        }

        // 3. Standing tackle lunge extension
        if mode == .standingTackle && footSide == definition.preferredFoot {
            return Vec3(hipPos.x, hipPos.y, ankleBaseZ + 0.03) + fwd * (thighLength + shinLength) * 0.78
        }

        // 4. Planted Stance Phase (locks world XY foot position on turf — eliminates foot sliding!)
        let maxStepReach = (thighLength + shinLength) * 0.94
        if inStance {
            if !wasInStance || plantedAnchor == nil {
                // Heel strike placement slightly ahead of moving hip
                let leadFactor: Float = groundSpd > 0.25 ? min(0.42, strideLength * 0.22) : 0.0
                let moveDir3 = groundSpd > 0.25 ? Vec3(velocity.xy.normalized, z: 0) : fwd
                let anchor = Vec3(
                    hipPos.x + moveDir3.x * leadFactor,
                    hipPos.y + moveDir3.y * leadFactor,
                    ankleBaseZ
                )
                plantedAnchor = anchor
                wasInStance = true
                if emitMarker && groundSpd > 0.5 {
                    markers.append(ContactMarker(
                        tick: tick,
                        kind: .plantedFootIK,
                        position: Vec3(anchor.x, anchor.y, 0),
                        normalOrImpulse: Vec3.unitZ,
                        impulseMagnitude: groundSpd * 0.5,
                        athleteID: index
                    ))
                }
                return anchor
            } else if let existing = plantedAnchor {
                // Re-step only if hip has traveled past anatomical leg extension (e.g. sudden pivot)
                if (existing - hipPos).length > maxStepReach {
                    let reAnchor = Vec3(hipPos.x, hipPos.y, ankleBaseZ)
                    plantedAnchor = reAnchor
                    return reAnchor
                }
                return existing
            }
        }

        // 5. Swing Phase: smooth cycloid arc from trailing toe-off to forward heel-strike
        wasInStance = false
        plantedAnchor = nil
        let localPhase = fmod(gaitPhase - phaseOffset + 1.0, 1.0)
        // Swing occurs during [0.44, 1.0)
        let swingProgress = MathUtil.clamp((localPhase - 0.44) / 0.56, 0, 1)
        let moveDir3 = groundSpd > 0.25 ? Vec3(velocity.xy.normalized, z: 0) : fwd
        let halfSpan = min(0.48, strideLength * 0.24)
        let foreAft = MathUtil.lerp(-halfSpan, halfSpan, t: swingProgress)
        let liftHeight = sin(swingProgress * .pi) * (0.06 + 0.16 * MathUtil.clamp(groundSpd / 8.0, 0, 1))
        return Vec3(
            hipPos.x + moveDir3.x * foreAft,
            hipPos.y + moveDir3.y * foreAft,
            ankleBaseZ + liftHeight
        )
    }

    // MARK: - Signature Mechanic: Cushion Turn

    /// Evaluates & executes a Cushion Turn when receiving an incoming pass!
    /// "Just before reception, ease off sprint and angle the stick across the incoming ball.
    ///  Redirect it with the inside or outside foot using momentum and body orientation.
    ///  A late input produces a heavier touch that a defender can contest."
    public mutating func attemptCushionTurnOrFirstTouch(
        ball: inout BallState,
        moveInput: Vec2,
        isSprinting: Bool,
        tick: Int,
        markers: inout [ContactMarker]
    ) -> CushionTurnQuality? {
        let toPlayer = position.xy - ball.position.xy
        let distXY = toPlayer.length
        let ballSpdXY = ball.velocity.xy.length
        guard distXY <= 0.92 && ball.position.z <= 0.65 && ballSpdXY >= 2.2 else { return nil }
        // Incoming ball must be moving toward this athlete
        guard ball.velocity.xy.dot(toPlayer.normalized) > 0.8 else { return nil }
        guard dribbleTouchCooldown <= 0 else { return nil }

        let stickMag = moveInput.length
        guard stickMag > 0.28 else { return nil }
        let stickDir = moveInput.normalized
        let incomingOpposition = (-ball.velocity.xy).normalized
        let crossAngleRad = acos(MathUtil.clamp(incomingOpposition.dot(stickDir), -1.0, 1.0))
        let crossAngleDeg = crossAngleRad * 180.0 / .pi

        // Angle across incoming ball: 30 deg .. 155 deg
        guard crossAngleDeg >= 28.0 && crossAngleDeg <= 158.0 else { return nil }

        // Was sprint eased off cleanly before reception (>= 0.075 s prior and not holding sprint)?
        let crispSprintEase = !isSprinting && sprintReleasedAgo >= 0.075
        let closeEnoughForCleanWrap = distXY >= 0.24 && distXY <= 0.82
        let dribblingSkill = Float(definition.attributes.dribbling) / 100.0

        let crossSign = ball.velocity.xy.cross(stickDir) // + left redirect, - right redirect
        let quality: CushionTurnQuality
        let targetExitSpeed: Float
        let angularJitter: Float

        if crispSprintEase && closeEnoughForCleanWrap {
            // Inside foot vs Outside foot selection based on preferred foot & cross sign
            let usesInsideFoot = (definition.preferredFoot == .right && crossSign > 0) ||
                                 (definition.preferredFoot == .left && crossSign < 0)
            quality = usesInsideFoot ? .crispInsideWrap : .crispOutsideChop
            // Soft cushioned exit speed (~3.4 - 4.5 m/s) keeping ball ~1.0-1.35 m ahead of pivoting hips!
            targetExitSpeed = 3.35 + 1.05 * stickMag + 0.35 * (1.0 - dribblingSkill)
            angularJitter = 0.0
            // Smoothly pre-open pelvis toward new exit lane
            hipYaw = MathUtil.lerpAngle(from: hipYaw, to: stickDir.angle, t: 0.62)
            dribbleTouchCooldown = 0.22
        } else {
            // Late sprint release or late lunge input -> stiff ankle, heavy touch 2.4-3.3 m out that a defender can contest!
            quality = .lateHeavyTouch
            targetExitSpeed = 6.3 + 0.24 * ballSpdXY
            angularJitter = (crossSign >= 0 ? 1.0 : -1.0) * 0.22
            dribbleTouchCooldown = 0.38
        }

        let exitDir = stickDir.rotated(by: angularJitter)
        let desiredVel = Vec3(exitDir * targetExitSpeed, z: min(0.35, ball.velocity.z * 0.15))
        let deltaV = desiredVel - ball.velocity
        let impulse = deltaV * BallState.mass
        // Tangential foot wrap imparts natural rolling/curling spin
        let contactOffset = Vec3(-exitDir * (BallState.radius * 0.75), z: -0.02)

        ball.applyStrikeImpulse(
            impulse: impulse,
            contactOffset: contactOffset,
            athleteIndex: index,
            teamIndex: teamIndex,
            tick: tick
        )
        lastCushionTurnQuality = quality

        markers.append(ContactMarker(
            tick: tick,
            kind: .cushionTurn,
            position: ball.position + contactOffset,
            normalOrImpulse: impulse,
            impulseMagnitude: impulse.length,
            athleteID: index
        ))
        return quality
    }

    // MARK: - Individual-Touch Dribbling (NEVER Welds Ball to Runner!)

    public mutating func stepDribbleTouches(
        ball: inout BallState,
        moveInput: Vec2,
        isSprinting: Bool,
        tick: Int,
        markers: inout [ContactMarker]
    ) {
        guard mode == .run || mode == .idle || mode == .shielding else { return }
        guard activeKick == nil && activeSkill == nil else { return }
        guard dribbleTouchCooldown <= 0 else { return }

        let toBall = ball.position.xy - position.xy
        let distXY = toBall.length
        guard distXY <= 0.86 && ball.position.z <= 0.48 else { return }

        let desiredDir = moveInput.length > 0.18 ? moveInput.normalized : Vec2.fromAngle(hipYaw)
        let runnerSpd = velocity.xy.length
        let dribblingNorm = Float(definition.attributes.dribbling) / 100.0

        // Sprint increases stride and touch distance; easing off keeps close control!
        let touchLeadSpeed: Float
        if isSprinting {
            touchLeadSpeed = max(runnerSpd + 2.15, topSprintSpeed * (0.94 - 0.10 * dribblingNorm))
            dribbleTouchCooldown = 0.34
        } else {
            touchLeadSpeed = max(runnerSpd + 0.95, 2.8 + 1.1 * moveInput.length)
            dribbleTouchCooldown = 0.24
        }

        // Balance & fatigue add slight touch scatter if off-balance
        let balanceScatter = (1.0 - balance) * 0.18
        let finalDir = desiredDir.rotated(by: balanceScatter * (definition.preferredFoot == .right ? 1 : -1))
        let targetBallVel = Vec3(finalDir * touchLeadSpeed, z: isSprinting ? 0.25 : 0.08)
        let impulse = (targetBallVel - ball.velocity) * BallState.mass
        let contactOffset = Vec3(-finalDir * (BallState.radius * 0.8), z: -0.025)

        ball.applyStrikeImpulse(
            impulse: impulse,
            contactOffset: contactOffset,
            athleteIndex: index,
            teamIndex: teamIndex,
            tick: tick
        )
        markers.append(ContactMarker(
            tick: tick,
            kind: .footStrike,
            position: ball.position + contactOffset,
            normalOrImpulse: impulse,
            impulseMagnitude: impulse.length,
            athleteID: index
        ))
    }

    // MARK: - 8 Data-Driven Skill Moves (Start, Cancel Before Commitment, Contact Impulses, Chain Penalty)

    public mutating func tryStartSkillMove(
        _ moveDef: SkillMoveDefinition,
        ball: BallState
    ) -> Bool {
        guard !isSentOff && activeKick == nil && activeSkill == nil else { return false }
        guard mode == .run || mode == .idle || mode == .shielding else { return false }
        let distToBall = (ball.position.xy - position.xy).length
        guard distToBall <= 1.25 && ball.position.z <= 0.55 else { return false }

        let speed = velocity.xy.length
        // Clamp/permit entry within tolerance band of move's minEntrySpeed..maxEntrySpeed
        guard speed >= max(0.0, moveDef.minEntrySpeed - 0.45) && speed <= moveDef.maxEntrySpeed + 0.85 else {
            return false
        }

        activeSkill = ActiveSkillState(definition: moveDef, entryYaw: hipYaw, entrySpeed: speed)
        mode = .skillMove
        return true
    }

    /// Cancels an active skill move ONLY if elapsed < commitmentTime! Returns true if cancelled.
    public mutating func tryCancelSkillMove() -> Bool {
        guard let skill = activeSkill else { return false }
        guard !skill.isCommitted else { return false }
        activeSkill = nil
        mode = .run
        return true
    }

    public mutating func stepActiveSkillMove(
        dt: Float,
        ball: inout BallState,
        tick: Int,
        markers: inout [ContactMarker]
    ) {
        guard var skill = activeSkill else { return }
        let prevElapsed = skill.elapsed
        skill.elapsed += dt

        // Apply stamina & repetition penalty exactly once upon crossing commitmentTime!
        if prevElapsed < skill.definition.commitmentTime && skill.elapsed >= skill.definition.commitmentTime {
            skillChainCount += 1
            skillChainDecayTimer = 4.0
            let repeatMultiplier: Float = 1.0 + Float(max(0, skillChainCount - 1)) * 0.45
            stamina = max(0.15, stamina - skill.definition.staminaCost * repeatMultiplier)
            if skillChainCount >= 2 {
                // Penalize repeated moves through balance degradation
                let balanceDrop: Float = 0.18 * Float(skillChainCount - 1)
                balance = max(0.22, balance - balanceDrop)
            }
        }

        // Fire physical ball touch impulses at editable contactTimestamps (NEVER welds ball, NO invulnerability!)
        let prefSign = definition.preferredFoot.localLateralSign
        let fwd = Vec2.fromAngle(skill.entryYaw)
        let lat = Vec2(-fwd.y, fwd.x) * prefSign // +lat points toward preferred foot side

        for (cIdx, timestamp) in skill.definition.contactTimestamps.enumerated() {
            if !skill.firedContactIndices.contains(cIdx) && skill.elapsed >= timestamp {
                skill.firedContactIndices.append(cIdx)
                let distToBall = (ball.position.xy - position.xy).length
                // Only connects if ball hasn't been tackled away!
                if distToBall <= 1.35 && ball.position.z <= 0.65 {
                    let isFinalTouch = (cIdx == skill.definition.contactTimestamps.count - 1)
                    let latOffset: Float = cIdx < skill.definition.touchLateralOffsets.count
                        ? skill.definition.touchLateralOffsets[cIdx]
                        : 0.35
                    let scatter = (1.0 - balance) * 0.25

                    let desiredBallVelXY: Vec2
                    if isFinalTouch {
                        let exitRad = skill.entryYaw + skill.definition.resolvedExitAngleRadians(for: definition.preferredFoot) + scatter
                        let fatigueSpeedScale = max(0.70, 1.0 - Float(max(0, skillChainCount - 1)) * 0.10)
                        desiredBallVelXY = Vec2.fromAngle(exitRad) * (skill.definition.exitBallSpeed * fatigueSpeedScale)
                    } else {
                        let targetSpot = position.xy + fwd * 0.55 + lat * latOffset
                        let remainingToNext = max(0.10, (skill.definition.contactTimestamps.last ?? (timestamp + 0.16)) - timestamp)
                        desiredBallVelXY = ((targetSpot - ball.position.xy) / remainingToNext).clamped(maxLength: 7.5)
                    }

                    let liftZ: Float = (skill.definition.id == .heelFlick && isFinalTouch) ? 1.55 : 0.12
                    let targetVel = Vec3(desiredBallVelXY, z: liftZ)
                    let impulse = (targetVel - ball.velocity) * BallState.mass
                    let offset = Vec3(-desiredBallVelXY.normalized * (BallState.radius * 0.75), z: -0.02)
                    ball.applyStrikeImpulse(
                        impulse: impulse,
                        contactOffset: offset,
                        athleteIndex: index,
                        teamIndex: teamIndex,
                        tick: tick
                    )
                    markers.append(ContactMarker(
                        tick: tick,
                        kind: .footStrike,
                        position: ball.position + offset,
                        normalOrImpulse: impulse,
                        impulseMagnitude: impulse.length,
                        athleteID: index
                    ))
                }
            }
        }

        if skill.elapsed >= skill.definition.totalDuration {
            let recoveryMult: Float = 1.0 + Float(max(0, skillChainCount - 1)) * 0.35
            skillRecoveryTimer = skill.definition.recoveryDuration * recoveryMult
            hipYaw = MathUtil.wrapAngle(skill.entryYaw + skill.definition.resolvedExitAngleRadians(for: definition.preferredFoot))
            activeSkill = nil
            mode = balance < 0.36 ? .stumble : .run
            if mode == .stumble { modeTimer = 0.28 }
        } else {
            activeSkill = skill
        }
    }

    // MARK: - Kicking Swing, Reach Alignment, Unreachable Miss & Weak-Foot / Volley / Finesse / Chip Impulses

    public mutating func startKickSwing(
        kind: KickIntentKind,
        aimDirectionXY: Vec2,
        chargeNormalized: Float,
        curveNormalized: Float,
        ball: BallState
    ) {
        guard !isSentOff && activeKick == nil else { return }
        if activeSkill != nil {
            _ = tryCancelSkillMove()
            if activeSkill != nil { return }
        }

        let contactDelay: Float = (kind == .groundPass || kind == .throughBall) ? 0.075 : 0.095
        let predictedBall = ball.position + ball.velocity * contactDelay

        // Select preferred vs weak foot based on ball lateral position & body angle
        let aimNorm = aimDirectionXY.lengthSquared > 1e-5 ? aimDirectionXY.normalized : Vec2.fromAngle(hipYaw)
        let leftOfAim = Vec2(-aimNorm.y, aimNorm.x)
        let ballLateral = (predictedBall.xy - position.xy).dot(leftOfAim)
        let foot: PreferredFoot
        if abs(ballLateral) < 0.22 {
            foot = definition.preferredFoot
        } else if ballLateral > 0 {
            foot = (definition.weakFootStars >= 3 || ballLateral > 0.38) ? .left : definition.preferredFoot
        } else {
            foot = (definition.weakFootStars >= 3 || ballLateral < -0.38) ? .right : definition.preferredFoot
        }

        // Handle jumping header if ball is high (>= 1.35 m)
        if predictedBall.z >= 1.35 && predictedBall.z <= definition.heightMeters + 0.65 && (predictedBall.xy - position.xy).length < 1.35 {
            mode = .headingJump
            modeTimer = 0.42
            velocity.z = 3.45
        } else {
            mode = .kicking
        }

        hipYaw = MathUtil.lerpAngle(from: hipYaw, to: aimNorm.angle, t: 0.70)
        activeKick = ActiveKickSwing(
            kind: kind,
            kickingFoot: foot,
            aimDirectionXY: aimNorm,
            chargeNormalized: chargeNormalized,
            curveNormalized: curveNormalized,
            contactTime: contactDelay,
            totalDuration: contactDelay + 0.17,
            predictedContactBallPos: predictedBall
        )
    }

    public mutating func stepActiveKick(
        dt: Float,
        ball: inout BallState,
        rng: inout DeterministicRNG,
        tick: Int,
        markers: inout [ContactMarker]
    ) -> Bool {
        guard var kick = activeKick else { return false }
        kick.elapsed += dt
        kick.predictedContactBallPos = ball.position

        var didStrike = false
        if !kick.hasEvaluatedContact && kick.elapsed >= kick.contactTime {
            kick.hasEvaluatedContact = true

            // Header vs Foot reach validation ("Limit pelvis and reach corrections. Miss the ball when unreachable.")
            if mode == .headingJump {
                let headDist = (ball.position - pose.head).length
                if headDist <= 0.46 {
                    let headerSpeed: Float = 11.5 + 9.5 * kick.chargeNormalized
                    let zTarget: Float = (kick.kind == .standardShot || kick.kind == .finesseShot) ? -1.4 : 2.2
                    let targetVel = Vec3(kick.aimDirectionXY * headerSpeed, z: zTarget)
                    let imp = (targetVel - ball.velocity) * BallState.mass
                    ball.applyStrikeImpulse(impulse: imp, contactOffset: Vec3(0, 0, 0.04), athleteIndex: index, teamIndex: teamIndex, tick: tick)
                    markers.append(ContactMarker(tick: tick, kind: .footStrike, position: ball.position, normalOrImpulse: imp, impulseMagnitude: imp.length, athleteID: index))
                    didStrike = true
                } else {
                    kick.didMissUnreachable = true
                }
            } else {
                let kickingHip = (kick.kickingFoot == .left) ? (pose.pelvis + Vec3(-sin(hipYaw), cos(hipYaw), 0) * 0.10) : (pose.pelvis - Vec3(-sin(hipYaw), cos(hipYaw), 0) * 0.10)
                let distHipToBallSurface = (ball.position - kickingHip).length - BallState.radius

                if distHipToBallSurface <= anatomicalLegReach {
                    let strike = computeFootStrikeImpulse(kick: kick, ball: ball, rng: &rng)
                    ball.applyStrikeImpulse(
                        impulse: strike.impulse,
                        contactOffset: strike.contactOffset,
                        athleteIndex: index,
                        teamIndex: teamIndex,
                        tick: tick
                    )
                    markers.append(ContactMarker(
                        tick: tick,
                        kind: .footStrike,
                        position: ball.position + strike.contactOffset,
                        normalOrImpulse: strike.impulse,
                        impulseMagnitude: strike.impulse.length,
                        athleteID: index
                    ))
                    dribbleTouchCooldown = 0.25
                    didStrike = true
                } else {
                    // Ball moved outside anatomical leg reach — swing misses cleanly through empty air!
                    kick.didMissUnreachable = true
                }
            }
        }

        if kick.elapsed >= kick.totalDuration {
            activeKick = nil
            if mode == .kicking { mode = .run }
        } else {
            activeKick = kick
        }
        return didStrike
    }

    private func computeFootStrikeImpulse(
        kick: ActiveKickSwing,
        ball: BallState,
        rng: inout DeterministicRNG
    ) -> (impulse: Vec3, contactOffset: Vec3) {
        let isWeakFoot = (kick.kickingFoot != definition.preferredFoot)
        let weakFootQuality: Float = isWeakFoot ? (0.64 + 0.072 * Float(definition.weakFootStars)) : 1.0
        let fatigueAccuracy: Float = 0.82 + 0.18 * stamina
        let balanceAccuracy: Float = 0.75 + 0.25 * balance
        let isVolley = ball.position.z > 0.28

        let skillAttr: Float
        switch kick.kind {
        case .groundPass, .drivenPass, .loftedPass, .throughBall, .loftedThrough:
            skillAttr = Float(definition.attributes.passing) / 100.0
        default:
            skillAttr = Float(definition.attributes.shooting) / 100.0
        }

        let maxErrorRad: Float = (1.0 - skillAttr * weakFootQuality * fatigueAccuracy * balanceAccuracy) * (isVolley ? 0.16 : 0.10)
        let errAngle = rng.nextFloat(in: -maxErrorRad...maxErrorRad)
        let dirXY = kick.aimDirectionXY.rotated(by: errAngle)
        let leftOrtho = Vec2(-dirXY.y, dirXY.x)

        var speedXY: Float = 14.0
        var speedZ: Float = 0.4
        // Contact offset relative to ball center generates real physical spin via r_c x J!
        var lateralOffset: Float = 0.0 // +leftOrtho or -leftOrtho
        var verticalOffset: Float = -0.015

        switch kick.kind {
        case .groundPass:
            speedXY = (11.5 + 11.5 * kick.chargeNormalized) * (0.88 + 0.12 * weakFootQuality)
            speedZ = 0.18
            verticalOffset = 0.005 // slight topspin/neutral hugging turf
        case .drivenPass:
            speedXY = (18.0 + 9.0 * kick.chargeNormalized) * weakFootQuality
            speedZ = 0.55
            verticalOffset = -0.012
        case .loftedPass:
            speedXY = (13.5 + 12.0 * kick.chargeNormalized) * (0.90 + 0.10 * weakFootQuality)
            speedZ = 6.2 + 5.8 * kick.chargeNormalized
            verticalOffset = -0.052 // under-ball backspin
        case .throughBall:
            speedXY = (12.5 + 11.0 * kick.chargeNormalized) * (0.90 + 0.10 * weakFootQuality)
            speedZ = 0.22
            // Subtle curling weight into runner's stride
            lateralOffset = (kick.kickingFoot == .right ? -0.025 : 0.025)
        case .loftedThrough:
            speedXY = (13.0 + 11.5 * kick.chargeNormalized) * (0.90 + 0.10 * weakFootQuality)
            speedZ = 6.8 + 4.8 * kick.chargeNormalized
            verticalOffset = -0.048
        case .standardShot, .volleyShot:
            speedXY = (21.0 + 13.5 * kick.chargeNormalized) * (0.84 + 0.16 * weakFootQuality)
            speedZ = (isVolley ? 2.4 : 2.9) + 4.8 * kick.chargeNormalized
            verticalOffset = isVolley ? 0.022 : -0.012 // volley dips with topspin!
        case .finesseShot:
            let traitBonus: Float = definition.traits.contains(.finesseSpecialist) ? 1.14 : 1.0
            speedXY = (18.5 + 9.8 * kick.chargeNormalized) * (0.86 + 0.14 * weakFootQuality)
            speedZ = 3.2 + 3.9 * kick.chargeNormalized
            // Default curl wraps toward inside of kicking foot unless user explicitly curved slider direction
            let curlDir: Float = abs(kick.curveNormalized) > 0.12
                ? (kick.curveNormalized >= 0 ? 1.0 : -1.0)
                : (kick.kickingFoot == .right ? 1.0 : -1.0)
            let curlMag = max(0.65, abs(kick.curveNormalized)) * traitBonus * weakFootQuality
            // Striking right face (-leftOrtho) with +dirXY impulse gives +Z spin -> +leftOrtho Magnus curl!
            lateralOffset = -curlDir * min(0.088, 0.068 * curlMag)
            verticalOffset = -0.018
        case .chipShot:
            speedXY = 10.5 + 6.0 * kick.chargeNormalized
            speedZ = 7.4 + 3.6 * kick.chargeNormalized
            verticalOffset = -0.072 // steep wedge under ball -> heavy backspin check!
        case .clearance:
            speedXY = 20.0 + 10.0 * kick.chargeNormalized
            speedZ = 9.5 + 5.0 * kick.chargeNormalized
            verticalOffset = -0.045
        }

        let desiredVel = Vec3(dirXY * speedXY, z: speedZ)
        let impulse = (desiredVel - ball.velocity) * BallState.mass
        let contactOffset = Vec3(
            -dirXY * 0.065 + leftOrtho * lateralOffset,
            z: verticalOffset
        ).clamped(maxLength: BallState.radius)

        return (impulse, contactOffset)
    }

    // MARK: - Goalkeeper Physical Catch vs Parry Model

    /// Evaluates goalkeeper save attempt strictly within physical arm/dive reach, deciding Catch vs Parry from reach, hand speed & shot kinetic energy!
    public mutating func attemptGoalkeeperSave(
        ball: inout BallState,
        weather: PitchWeather,
        defendingGoalSignX: Float,
        tick: Int,
        markers: inout [ContactMarker]
    ) -> ContactMarkerKind? {
        guard definition.primaryPosition == .goalkeeper && !isSentOff else { return nil }
        guard keeperReactionCooldown <= 0 else { return nil }
        // Prevent double-touching right after own distribution
        if ball.lastTouchAthleteIndex == index && (tick - ball.lastTouchTick) < 10 { return nil }

        // Physical reach envelope from chest center: max arm span + fingertip extension (~0.56 * H)
        let maxArmReach = 0.56 * definition.heightMeters
        let chestToBall = ball.position - pose.chest
        let distFromChest = chestToBall.length
        guard distFromChest <= maxArmReach + BallState.radius else { return nil }

        let shotSpeed = ball.velocity.length
        guard shotSpeed > 0.8 else { return nil }

        // Shot kinetic + rotational energy: E = 0.5 m v^2 + 0.5 I w^2
        let kineticEnergy = 0.5 * BallState.mass * shotSpeed * shotSpeed +
                            0.5 * BallState.momentOfInertia * ball.spin.lengthSquared
        let reachRatio = distFromChest / (maxArmReach + BallState.radius) // 0 = body pocket, 1 = full fingertip stretch
        let handClosingSpeed = (velocity - ball.velocity).length
        let gkSkill = Float(definition.attributes.goalkeeping) / 100.0

        // Catch threshold: clean two-hand pocket (< 0.72 reach), manageable kinetic energy & spin, dry weather bonus
        let catchScore = (1.0 - reachRatio * 0.92) * (0.65 + 0.55 * gkSkill)
            - (kineticEnergy / 240.0)
            - (handClosingSpeed / 85.0)
            - weather.keeperCatchPenalty

        if catchScore >= 0.16 {
            // Secure two-hand catch!
            let holdPos = pose.chest + Vec3(-defendingGoalSignX * 0.32, 0, 0)
            let catchImpulse = -ball.velocity * BallState.mass
            ball.position = Vec3(holdPos.x, holdPos.y, max(BallState.radius, holdPos.z))
            ball.velocity = velocity * 0.25
            ball.spin = .zero
            ball.lastTouchAthleteIndex = index
            ball.lastTouchTeamIndex = teamIndex
            ball.lastTouchTick = tick
            keeperReactionCooldown = 0.20

            markers.append(ContactMarker(
                tick: tick,
                kind: .keeperSaveCatch,
                position: ball.position,
                normalOrImpulse: catchImpulse,
                impulseMagnitude: catchImpulse.length,
                athleteID: index
            ))
            return .keeperSaveCatch
        } else {
            // Fingertip / high-energy Parry! Deflect outward toward touchline / over bar away from central rebound zone!
            let sideSign: Float = ball.position.y >= 0 ? 1.0 : -1.0
            let fieldSign: Float = -defendingGoalSignX // away from own goal line
            let parryDir = Vec3(fieldSign * 0.38, sideSign * 0.82, ball.position.z > 1.85 ? 0.55 : 0.24).normalized
            let reboundSpeed = max(5.5, min(14.5, shotSpeed * (0.42 + 0.18 * reachRatio)))
            let desiredVel = parryDir * reboundSpeed
            let impulse = (desiredVel - ball.velocity) * BallState.mass
            let rOffset = -parryDir * BallState.radius
            ball.applyStrikeImpulse(
                impulse: impulse,
                contactOffset: rOffset,
                athleteIndex: index,
                teamIndex: teamIndex,
                tick: tick
            )
            keeperReactionCooldown = 0.18

            markers.append(ContactMarker(
                tick: tick,
                kind: .keeperSaveParry,
                position: ball.position,
                normalOrImpulse: impulse,
                impulseMagnitude: impulse.length,
                athleteID: index
            ))
            return .keeperSaveParry
        }
    }
}
