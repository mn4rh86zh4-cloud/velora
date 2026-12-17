#if canImport(UIKit) && canImport(Metal)
import UIKit
import Foundation
import simd
#if canImport(VeloraCore)
import VeloraCore
#endif

// MARK: - Broadcast, Celebration, Replay, Slow-Mo Debug & Home Vignette Camera

public enum VeloraCameraPresentationMode: Equatable {
    case homeBootTighteningVignette
    case broadcastSideline
    case stoppageOrCelebrationCloseup
    case instantReplayCinematic
    case slowMoDebugOrbit
}

public struct ReplayVisualFrame {
    public var ballPosition: Vec3
    public var ballOrientation: Quat
    public var athletes: [InterpolatedAthleteRenderState]
}

public final class VeloraCameraController {
    public var mode: VeloraCameraPresentationMode = .homeBootTighteningVignette {
        didSet {
            // Changing to or from a close-up, replay or the home vignette is a hard cut, like a TV director's.
            // Gliding there would fly the camera through the stands, dugouts or boards for a few frames.
            let cutModes: [VeloraCameraPresentationMode] = [.stoppageOrCelebrationCloseup, .instantReplayCinematic, .homeBootTighteningVignette]
            if oldValue != mode && (cutModes.contains(oldValue) || cutModes.contains(mode)) {
                pendingCut = true
            }
        }
    }
    /// Set when the next camera update should jump straight to its target instead of easing toward it
    private var pendingCut = false
    public private(set) var eyePosition: Vec3 = Vec3(0, -39.0, 17.5)
    public private(set) var lookTarget: Vec3 = Vec3(0, 0, 0.9)
    public private(set) var fovYRadians: Float = 36.0 * .pi / 180.0

    // Interactive Slow-Mo Debug Orbit parameters
    public var debugOrbitAzimuth: Float = -1.25
    public var debugOrbitElevation: Float = 0.42
    public var debugOrbitDistance: Float = 11.5

    // Rolling 5-second visual instant replay buffer (300 frames at 60fps)
    public private(set) var replayFrames: [ReplayVisualFrame] = []
    public var isPlayingInstantReplay: Bool = false
    public var replayPlaybackCursor: Int = 0
    private var celebrationTimer: Float = 0
    /// The replay starts when this much of the celebration is left
    private var replayPhaseSeconds: Float = 2.4

    public init() {
        replayFrames.reserveCapacity(320)
    }

    public func recordReplayFrame(from snapshot: InterpolatedRenderSnapshot) {
        guard !isPlayingInstantReplay else { return }
        if replayFrames.count >= 300 {
            replayFrames.removeFirst()
        }
        replayFrames.append(ReplayVisualFrame(
            ballPosition: snapshot.ballPosition,
            ballOrientation: snapshot.ballOrientation,
            athletes: snapshot.athletes
        ))
    }

    /// Moves the camera toward its target, or jumps there on a cut
    private func approach(eye: Vec3, look: Vec3, eyeRate: Float, lookRate: Float, fov: Float) {
        if pendingCut {
            eyePosition = eye
            lookTarget = look
            fovYRadians = fov
            pendingCut = false
        } else {
            eyePosition = Vec3.lerp(eyePosition, eye, t: min(1.0, eyeRate))
            lookTarget = Vec3.lerp(lookTarget, look, t: min(1.0, lookRate))
            fovYRadians = fov
        }
    }

    /// Close-up on the scorer, then an instant replay. The durations are only changed by the CI camera probe, which
    /// holds each shot long enough for the simulator's slow screenshot tool to catch it.
    public func triggerGoalCelebrationAndReplay(closeupSeconds: Float = 1.8, replaySeconds: Float = 2.4) {
        replayPhaseSeconds = replaySeconds
        celebrationTimer = closeupSeconds + replaySeconds
        mode = .stoppageOrCelebrationCloseup
    }

    public func step(
        dt: Float,
        engine: MatchEngine?,
        snapshot: InterpolatedRenderSnapshot?,
        reducedMotion: Bool,
        timeSeconds: Float
    ) {
        // 1. Home Screen Vignette: Floodlit player on pitch tightening boot laces
        if mode == .homeBootTighteningVignette || engine == nil {
            let subtleSway = reducedMotion ? 0.0 : sin(timeSeconds * 0.42) * 0.28
            eyePosition = Vec3(-2.6 + subtleSway, -2.35, 1.18)
            lookTarget = Vec3(0.15, 0.05, 0.58)
            fovYRadians = 34.0 * .pi / 180.0
            return
        }

        guard let engine = engine, let snap = snapshot else { return }

        // Step celebration -> instant replay transition
        if celebrationTimer > 0 {
            celebrationTimer -= dt
            if celebrationTimer <= replayPhaseSeconds && !isPlayingInstantReplay && replayFrames.count > 60 {
                isPlayingInstantReplay = true
                replayPlaybackCursor = max(0, replayFrames.count - 150)
                mode = .instantReplayCinematic
            }
            if celebrationTimer <= 0 {
                isPlayingInstantReplay = false
                mode = .broadcastSideline
            }
        }

        // 2. Slow-Motion Debug Camera (focuses closely on ball + 3D contact markers!)
        if mode == .slowMoDebugOrbit {
            let focus = snap.ballPosition + Vec3(0, 0, 0.35)
            let cosEl = cos(debugOrbitElevation)
            let offset = Vec3(
                cos(debugOrbitAzimuth) * cosEl * debugOrbitDistance,
                sin(debugOrbitAzimuth) * cosEl * debugOrbitDistance,
                sin(debugOrbitElevation) * debugOrbitDistance
            )
            eyePosition = Vec3.lerp(eyePosition, focus + offset, t: min(1.0, 12.0 * dt))
            lookTarget = Vec3.lerp(lookTarget, focus, t: min(1.0, 14.0 * dt))
            fovYRadians = 40.0 * .pi / 180.0
            return
        }

        // 3. Cinematic Instant Replay Camera
        if mode == .instantReplayCinematic && isPlayingInstantReplay && !replayFrames.isEmpty {
            let frame = replayFrames[min(replayPlaybackCursor, replayFrames.count - 1)]
            replayPlaybackCursor = min(replayFrames.count - 1, replayPlaybackCursor + 1)
            let goalEndSign: Float = frame.ballPosition.x >= 0 ? 1.0 : -1.0
            // Behind the goal line, in front of the boards (which stand 7.1-7.5 m back) and above their 1.05 m top
            let lowAngleEye = Vec3(goalEndSign * (engine.pitch.halfLength + 6.5), frame.ballPosition.y * 0.4 - 9.5, 2.8)
            approach(eye: lowAngleEye, look: frame.ballPosition + Vec3(0, 0, 0.55),
                     eyeRate: 6.0 * dt, lookRate: 9.0 * dt, fov: 38.0 * .pi / 180.0)
            return
        }

        // 4. Stoppage / Goal Celebration Low-Angle Closeup (reserved strictly for stoppages!)
        if mode == .stoppageOrCelebrationCloseup || engine.phase == .penaltyShootout || engine.phase == .penaltyKickReady {
            if engine.phase == .penaltyShootout || engine.phase == .penaltyKickReady {
                // Behind-the-taker penalty drama camera
                let atkSign: Float = engine.ball.position.x >= 0 ? 1.0 : -1.0
                let desiredEye = Vec3(engine.ball.position.x - atkSign * 9.5, engine.ball.position.y * 0.4 - 2.2, 3.1)
                let desiredLook = Vec3(atkSign * engine.pitch.halfLength, 0, 1.25)
                approach(eye: desiredEye, look: desiredLook, eyeRate: 6.5 * dt, lookRate: 8.0 * dt, fov: 42.0 * .pi / 180.0)
                return
            }
            if let scorerIdx = engine.ball.lastTouchAthleteIndex, snap.athletes.indices.contains(scorerIdx) {
                let heroState = snap.athletes[scorerIdx]
                let hero = heroState.position
                // In front of the scorer and a little to one side, at eye height, so the face is in shot
                let forward = Vec3(cos(heroState.hipYaw), sin(heroState.hipYaw), 0)
                let side = Vec3(-forward.y, forward.x, 0)
                let offset = hero + forward * 4.4 + side * 1.5 + Vec3(0, 0, 1.6)
                // Stay between the touchline and the dugouts/boards (dugouts start 3.9 m off the line) and out of
                // the goal mouth, so nothing solid sits between the lens and the scorer
                let desiredEye = Vec3(
                    MathUtil.clamp(offset.x, -engine.pitch.halfLength + 0.5, engine.pitch.halfLength - 0.5),
                    MathUtil.clamp(offset.y, -engine.pitch.halfWidth - 2.0, engine.pitch.halfWidth + 2.0),
                    max(1.4, offset.z)
                )
                approach(eye: desiredEye, look: hero + Vec3(0, 0, 1.3), eyeRate: 5.0 * dt, lookRate: 7.5 * dt, fov: 30.0 * .pi / 180.0)
                return
            }
        }

        // 5. Damped Sideline Broadcast Camera with Velocity Look-Ahead, Receiver Framing & Long-Switch Zoom!
        let ballPos = snap.ballPosition
        let ballVel = engine.ball.velocity
        let lookAheadScale: Float = reducedMotion ? 0.16 : 0.44
        var focusXY = ballPos.xy + ballVel.xy.clamped(maxLength: 22.0) * lookAheadScale

        // Keep intended pass receiver and ball simultaneously visible!
        if let senderTeam = engine.activePassSenderTeam {
            let potentialReceiver = snap.athletes
                .filter { $0.teamIndex == senderTeam }
                .min { $0.position.xy.distance(to: ballPos.xy + ballVel.xy * 0.65) < $1.position.xy.distance(to: ballPos.xy + ballVel.xy * 0.65) }
            if let rec = potentialReceiver {
                focusXY = Vec2.lerp(focusXY, rec.position.xy, t: 0.30)
            }
        }

        // Wider framing automatically on long switches / high lofted balls
        let ballSpeed = ballVel.length
        let switchZoomOut = MathUtil.clamp((ballSpeed - 13.0) * 0.42 + max(0, ballPos.z - 1.5) * 1.15, 0.0, 8.5)
        let isCompactMode = (engine.mode != .fullMatch11v11)
        let baseSidelineDist: Float = (isCompactMode ? 24.5 : 36.5) + switchZoomOut
        let baseHeight: Float       = (isCompactMode ? 12.2 : 17.8) + switchZoomOut * 0.46

        let clampedFocusX = MathUtil.clamp(focusXY.x, -engine.pitch.halfLength * 0.80, engine.pitch.halfLength * 0.80)
        let clampedFocusY = MathUtil.clamp(focusXY.y * 0.52, -engine.pitch.halfWidth * 0.48, engine.pitch.halfWidth * 0.48)

        let desiredTarget = Vec3(clampedFocusX, clampedFocusY, 0.65)
        let desiredEye = Vec3(clampedFocusX * 0.92, clampedFocusY - baseSidelineDist, baseHeight)

        let springRate: Float = reducedMotion ? 4.2 : 6.4
        let alphaLerp = 1.0 - exp(-springRate * dt)
        let targetFov = (34.5 + switchZoomOut * 0.35) * .pi / 180.0
        approach(eye: desiredEye, look: desiredTarget, eyeRate: alphaLerp, lookRate: alphaLerp,
                 fov: pendingCut ? targetFov : MathUtil.lerp(fovYRadians, targetFov, t: alphaLerp))
    }

    /// Builds View-Projection matrix with rock-stable world +Z up horizon (zero camera roll!)
    public func viewProjectionMatrix(aspect: Float) -> simd_float4x4 {
        let view = Mat4.lookAt(eye: eyePosition, target: lookTarget, up: .unitZ)
        let proj = Mat4.perspectiveMetal(fovYRadians: fovYRadians, aspect: max(0.5, aspect), nearZ: 0.35, farZ: 240.0)
        let vp = proj * view
        return simd_float4x4(
            SIMD4<Float>(vp.m[0],  vp.m[1],  vp.m[2],  vp.m[3]),
            SIMD4<Float>(vp.m[4],  vp.m[5],  vp.m[6],  vp.m[7]),
            SIMD4<Float>(vp.m[8],  vp.m[9],  vp.m[10], vp.m[11]),
            SIMD4<Float>(vp.m[12], vp.m[13], vp.m[14], vp.m[15])
        )
    }
}

// MARK: - A12 Bionic Dynamic Resolution Scaler & 20-Min Hardware Telemetry Logger

public struct TelemetrySessionSummary: Codable {
    public var deviceHardwareModel: String
    public var osVersion: String
    public var thermalState: String
    public var sampleCount: Int
    public var frameTimeP50Ms: Double
    public var frameTimeP95Ms: Double
    public var frameTimeP99Ms: Double
    public var droppedFramesOverBudget: Int
    public var peakResidentMemoryMB: Double
    public var avgTouchToMotionLatencyMs: Double
    public var activeInternalResolution: String
}

public final class VeloraTelemetryLogger {
    // Base internal 3D Metal render target per brief: 1280 x 592 (19.5:9 XS Max aspect)
    public static let baseRenderWidth: Int = 1280
    public static let baseRenderHeight: Int = 592

    public private(set) var resolutionScale: Float = 1.0       // Dynamically scaled in [0.72, 1.12]
    public private(set) var dynamicCrowdFraction: Float = 1.0  // Degrades FIRST before shadows & resolution!
    public private(set) var dynamicShadowActiveCount: Int = 22 // Degrades SECOND before resolution!

    private var frameTimesMs: [Double] = []
    private var rollingWindowMs: [Double] = []
    private var workWindowMs: [Double] = []
    private var touchLatenciesMs: [Double] = []
    public private(set) var droppedFrameCount: Int = 0
    public private(set) var peakResidentMemoryMB: Double = 0.0
    private var lastTouchTimestamp: CFTimeInterval? = nil
    private var adjustCooldownFrames: Int = 0

    public init() {
        frameTimesMs.reserveCapacity(4096)
        rollingWindowMs.reserveCapacity(32)
    }

    /// Average measured CPU/GPU cost of the last 30 frames (ms), the load the quality governor reacts to
    public var recentWorkMs: Double {
        workWindowMs.isEmpty ? 0 : workWindowMs.reduce(0, +) / Double(workWindowMs.count)
    }

    /// Average display interval of the last 30 frames (ms)
    public var recentIntervalMs: Double {
        rollingWindowMs.isEmpty ? 0 : rollingWindowMs.reduce(0, +) / Double(rollingWindowMs.count)
    }

    public var currentInternalWidth: Int {
        max(640, Int(round(Float(Self.baseRenderWidth) * resolutionScale)) & ~1)
    }

    public var currentInternalHeight: Int {
        max(320, Int(round(Float(Self.baseRenderHeight) * resolutionScale)) & ~1)
    }

    public func recordTouchTimestamp(_ timestamp: CFTimeInterval) {
        lastTouchTimestamp = timestamp
    }

    /// Records frame time, updates dynamic A12 degradation hierarchy (Crowds -> Shadows -> Resolution), and samples memory.
    public func recordFrameCompleted(
        frameDurationSeconds: Double,
        workSeconds: Double = 0,
        targetFPS: Int,
        userCrowdTier: Int,
        userShadowsEnabled: Bool
    ) {
        let ms = frameDurationSeconds * 1000.0
        let budgetMs = (targetFPS == 30) ? 33.34 : 16.67

        if frameTimesMs.count >= 36000 { // Keep 10+ minutes rolling ring
            frameTimesMs.removeFirst(1000)
        }
        frameTimesMs.append(ms)
        if ms > budgetMs * 1.15 {
            droppedFrameCount += 1
        }

        if let touchT = lastTouchTimestamp {
            let latencyMs = max(1.0, (CACurrentMediaTime() - touchT) * 1000.0)
            if latencyMs < 120.0 {
                if touchLatenciesMs.count >= 1024 { touchLatenciesMs.removeFirst(256) }
                touchLatenciesMs.append(latencyMs)
            }
            lastTouchTimestamp = nil
        }

        rollingWindowMs.append(ms)
        if rollingWindowMs.count > 30 {
            rollingWindowMs.removeFirst()
        }
        workWindowMs.append(workSeconds * 1000.0)
        if workWindowMs.count > 30 {
            workWindowMs.removeFirst()
        }

        if frameTimesMs.count % 60 == 0 {
            peakResidentMemoryMB = max(peakResidentMemoryMB, Self.queryResidentMemoryMB())
        }

        // Dynamic Quality & Resolution Governor (Order: 1. Crowds -> 2. Shadows -> 3. Resolution; NEVER animation/physics!)
        if adjustCooldownFrames > 0 {
            adjustCooldownFrames -= 1
            return
        }
        guard rollingWindowMs.count == 30 else { return }
        let avgIntervalMs = rollingWindowMs.reduce(0, +) / 30.0
        let avgWorkMs = workWindowMs.reduce(0, +) / Double(max(1, workWindowMs.count))
        let userMaxCrowd: Float = (userCrowdTier == 0) ? 0.25 : ((userCrowdTier == 1) ? 0.60 : 1.0)
        // Load = measured CPU/GPU work per frame. The display interval sits at the budget whenever frames are on
        // time, so it only counts as overload when frames are really being missed.
        let hasWorkTiming = avgWorkMs > 0.05
        let overloaded = (hasWorkTiming && avgWorkMs > budgetMs * 0.88) || avgIntervalMs > budgetMs * 1.12
        let hasHeadroom = hasWorkTiming && avgWorkMs < budgetMs * 0.62 && avgIntervalMs < budgetMs * 1.06

        if overloaded {
            if dynamicCrowdFraction > 0.30 {
                dynamicCrowdFraction = max(0.25, dynamicCrowdFraction - 0.20)
            } else if dynamicShadowActiveCount > 8 {
                dynamicShadowActiveCount = 8
            } else if resolutionScale > 0.74 {
                resolutionScale = max(0.72, resolutionScale - 0.07)
            }
            adjustCooldownFrames = 45
        } else if hasHeadroom && ProcessInfo.processInfo.thermalState != .serious && ProcessInfo.processInfo.thermalState != .critical {
            if resolutionScale < 1.0 {
                resolutionScale = min(1.0, resolutionScale + 0.05)
                adjustCooldownFrames = 90
            } else if userShadowsEnabled && dynamicShadowActiveCount < 22 {
                dynamicShadowActiveCount = 22
                adjustCooldownFrames = 90
            } else if dynamicCrowdFraction < userMaxCrowd {
                dynamicCrowdFraction = min(userMaxCrowd, dynamicCrowdFraction + 0.15)
                adjustCooldownFrames = 90
            }
        }
        dynamicCrowdFraction = min(dynamicCrowdFraction, userMaxCrowd)
        if !userShadowsEnabled { dynamicShadowActiveCount = 0 }
    }

    public func buildSummary() -> TelemetrySessionSummary {
        let sorted = frameTimesMs.sorted()
        func percentile(_ p: Double) -> Double {
            guard !sorted.isEmpty else { return 0.0 }
            let idx = min(sorted.count - 1, max(0, Int(Double(sorted.count - 1) * p)))
            return sorted[idx]
        }

        let avgTouch = touchLatenciesMs.isEmpty ? 0.0 : (touchLatenciesMs.reduce(0, +) / Double(touchLatenciesMs.count))
        let thermal: String
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  thermal = "Nominal"
        case .fair:     thermal = "Fair"
        case .serious:  thermal = "Serious"
        case .critical: thermal = "Critical"
        @unknown default: thermal = "Unknown"
        }

        return TelemetrySessionSummary(
            deviceHardwareModel: Self.hardwareIdentifier(),
            osVersion: UIDevice.current.systemVersion,
            thermalState: thermal,
            sampleCount: sorted.count,
            frameTimeP50Ms: percentile(0.50),
            frameTimeP95Ms: percentile(0.95),
            frameTimeP99Ms: percentile(0.99),
            droppedFramesOverBudget: droppedFrameCount,
            peakResidentMemoryMB: max(peakResidentMemoryMB, Self.queryResidentMemoryMB()),
            avgTouchToMotionLatencyMs: avgTouch,
            activeInternalResolution: "\(currentInternalWidth)x\(currentInternalHeight)"
        )
    }

    private static func hardwareIdentifier() -> String {
        var sysinfo = utsname()
        uname(&sysinfo)
        return withUnsafePointer(to: &sysinfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) {
                String(validatingUTF8: $0) ?? "arm64-iOS"
            }
        }
    }

    private static func queryResidentMemoryMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kerr: kern_return_t = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        guard kerr == KERN_SUCCESS else { return 0.0 }
        return Double(info.resident_size) / (1024.0 * 1024.0)
    }
}
#endif
