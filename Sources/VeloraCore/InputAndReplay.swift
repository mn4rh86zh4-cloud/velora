import Foundation

// MARK: - Player Actions, 100ms Input Buffer & Possession-Flip Touch Safety

public enum PlayerActionTrigger: Sendable, Codable, Equatable {
    case pass(charge: Float, lofted: Bool)
    case throughBall(charge: Float, lofted: Bool)
    case shoot(charge: Float, finesseCurve: Float, chip: Bool)
    case skillMove(gestureSector: Int)
    case cancelAction
    case switchDefender(directionHint: Vec2?)
    case standingTackle
    case slideTackle
}

public struct PlayerInputState: Sendable, Codable, Equatable {
    public var moveStick: Vec2              // Dead-zone filtered [-1, 1] vector
    public var isSprinting: Bool
    public var isContaining: Bool
    public var isShielding: Bool
    public var triggeredActions: [PlayerActionTrigger]

    public static let neutral = PlayerInputState(
        moveStick: .zero,
        isSprinting: false,
        isContaining: false,
        isShielding: false,
        triggeredActions: []
    )

    public init(
        moveStick: Vec2 = .zero,
        isSprinting: Bool = false,
        isContaining: Bool = false,
        isShielding: Bool = false,
        triggeredActions: [PlayerActionTrigger] = []
    ) {
        self.moveStick = moveStick.clamped(maxLength: 1.0)
        self.isSprinting = isSprinting
        self.isContaining = isContaining
        self.isShielding = isShielding
        self.triggeredActions = triggeredActions
    }

    /// Applies adjustable radial floating-stick dead zone in [0.02, 0.35] with smooth re-normalization
    public static func applyDeadZone(rawStick: Vec2, deadZone: Float) -> Vec2 {
        let dz = MathUtil.clamp(deadZone, 0.02, 0.35)
        let mag = rawStick.length
        guard mag > dz else { return .zero }
        let remapped = MathUtil.clamp((mag - dz) / (1.0 - dz), 0.0, 1.0)
        return (rawStick / mag) * remapped
    }
}

/// Buffers early player action triggers for 100 ms (6 ticks at 60 Hz)
public struct ActionInputBuffer: Sendable, Codable, Equatable {
    public static let defaultBufferWindowTicks: Int = 6 // 100.0 ms at 60 Hz

    public struct BufferedItem: Sendable, Codable, Equatable {
        public var action: PlayerActionTrigger
        public var enqueuedTick: Int
        public var expiresAtTick: Int
    }

    public private(set) var pending: BufferedItem?

    public init() {
        self.pending = nil
    }

    public mutating func enqueue(_ action: PlayerActionTrigger, atTick tick: Int, windowTicks: Int = defaultBufferWindowTicks) {
        if case .cancelAction = action {
            pending = nil
            return
        }
        pending = BufferedItem(action: action, enqueuedTick: tick, expiresAtTick: tick + windowTicks)
    }

    public mutating func pruneExpired(currentTick: Int) {
        if let item = pending, currentTick > item.expiresAtTick {
            pending = nil
        }
    }

    public mutating func consumeIfValid(currentTick: Int) -> PlayerActionTrigger? {
        pruneExpired(currentTick: currentTick)
        let out = pending?.action
        pending = nil
        return out
    }

    public mutating func clear() {
        pending = nil
    }
}

/// Preserves an active thumb touch across sudden possession changes (Attack <-> Defense)
/// without accidentally firing a tackle from a held shot charge or vice versa!
public struct PossessionTouchGuard: Sendable, Codable, Equatable {
    public enum ControlContext: String, Sendable, Codable, Equatable {
        case attacking
        case defending
    }

    public private(set) var currentContext: ControlContext
    private var activeActionTouchContext: [Int: ControlContext]

    public init(initialContext: ControlContext = .attacking) {
        self.currentContext = initialContext
        self.activeActionTouchContext = [:]
    }

    public mutating func notifyPossessionContext(_ newContext: ControlContext) {
        currentContext = newContext
    }

    public mutating func beginActionTouch(touchID: Int) {
        activeActionTouchContext[touchID] = currentContext
    }

    /// Returns true ONLY if this touch began in the same possession context as the current one.
    /// Held touches carried across a possession flip keep Sprint/Contain movement alive without misfiring discrete actions!
    public mutating func canFireDiscreteActionOnReleaseOrHold(touchID: Int) -> Bool {
        guard let startedContext = activeActionTouchContext[touchID] else {
            return true
        }
        return startedContext == currentContext
    }

    public mutating func endActionTouch(touchID: Int) {
        activeActionTouchContext.removeValue(forKey: touchID)
    }
}

// MARK: - Fixed 60 Hz Simulation Clock & Render State Interpolation

public struct FixedStepClock: Sendable, Codable, Equatable {
    public static let fixedDt: Float = 1.0 / 60.0
    public static let fixedDtDouble: Double = 1.0 / 60.0
    public static let maxCatchUpSteps: Int = 4

    public private(set) var accumulator: Double = 0.0
    public private(set) var currentTick: Int = 0
    public var timeScale: Double = 1.0 // 1.0 normal, 0.25 / 0.50 for slow-mo debug camera!

    public init() {}

    /// Advances clock by display frame delta `frameDeltaSeconds`, invoking `stepTick(tick)` at exact 60 Hz intervals
    /// and returning render interpolation `alpha` in [0, 1).
    public mutating func advance(
        frameDeltaSeconds: Double,
        stepTick: (Int) -> Void
    ) -> Float {
        let clampedFrame = max(0.0, min(0.25, frameDeltaSeconds)) * max(0.0, timeScale)
        accumulator += clampedFrame

        var stepsExecuted = 0
        while accumulator >= Self.fixedDtDouble && stepsExecuted < Self.maxCatchUpSteps {
            stepTick(currentTick)
            currentTick += 1
            accumulator -= Self.fixedDtDouble
            stepsExecuted += 1
        }

        // Limit catch-up after severe stalls so simulation never spirals
        if accumulator >= Self.fixedDtDouble {
            accumulator = fmod(accumulator, Self.fixedDtDouble)
        }

        return Float(accumulator / Self.fixedDtDouble)
    }

    public mutating func reset() {
        accumulator = 0.0
        currentTick = 0
    }
}

public struct InterpolatedAthleteRenderState: Sendable, Equatable {
    public var index: Int
    public var teamIndex: Int
    public var position: Vec3
    public var hipYaw: Float
    public var pose: AthletePose
    public var stamina: Float
    public var definition: PlayerDefinition
}

public struct InterpolatedRenderSnapshot: Sendable, Equatable {
    public var alpha: Float
    public var ballPosition: Vec3
    public var ballOrientation: Quat
    public var athletes: [InterpolatedAthleteRenderState]
}

// MARK: - Deterministic Input Replay Format & State Checksum

public struct TimestampedInputFrame: Sendable, Codable, Equatable {
    public var tick: Int
    public var humanTeamIndex: Int
    public var input: PlayerInputState

    public init(tick: Int, humanTeamIndex: Int = 0, input: PlayerInputState) {
        self.tick = tick
        self.humanTeamIndex = humanTeamIndex
        self.input = input
    }
}

public struct VeloraInputReplay: Sendable, Codable, Equatable {
    public var formatVersion: Int
    public var seed: UInt64
    public var modeIdentifier: String
    public var homeClubID: String
    public var awayClubID: String
    public var difficulty: AIDifficulty
    public var weather: PitchWeather
    public var matchDurationMinutes: Int
    public var totalTicks: Int
    public var frames: [TimestampedInputFrame]
    public var expectedStateHash: UInt64?

    public init(
        formatVersion: Int = 1,
        seed: UInt64,
        modeIdentifier: String,
        homeClubID: String,
        awayClubID: String,
        difficulty: AIDifficulty,
        weather: PitchWeather = .floodlitClear,
        matchDurationMinutes: Int = 3,
        totalTicks: Int,
        frames: [TimestampedInputFrame],
        expectedStateHash: UInt64? = nil
    ) {
        self.formatVersion = formatVersion
        self.seed = seed
        self.modeIdentifier = modeIdentifier
        self.homeClubID = homeClubID
        self.awayClubID = awayClubID
        self.difficulty = difficulty
        self.weather = weather
        self.matchDurationMinutes = matchDurationMinutes
        self.totalTicks = totalTicks
        self.frames = frames
        self.expectedStateHash = expectedStateHash
    }
}

public enum ChecksumUtil {
    /// Deterministic 64-bit FNV-1a hash over raw bytes
    public static func fnv1a64(_ bytes: Data) -> UInt64 {
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 0x100000001b3
        }
        return hash
    }

    public static func mixFloat(_ hash: inout UInt64, _ value: Float) {
        // Canonicalize -0.0 to +0.0 for deterministic bit hashing
        let bits: UInt32 = (value == 0.0) ? 0 : value.bitPattern
        for shift in stride(from: 0, to: 32, by: 8) {
            hash ^= UInt64((bits >> shift) & 0xFF)
            hash &*= 0x100000001b3
        }
    }

    public static func mixInt(_ hash: inout UInt64, _ value: Int) {
        let u = UInt64(bitPattern: Int64(value))
        for shift in stride(from: 0, to: 64, by: 8) {
            hash ^= (u >> shift) & 0xFF
            hash &*= 0x100000001b3
        }
    }
}
