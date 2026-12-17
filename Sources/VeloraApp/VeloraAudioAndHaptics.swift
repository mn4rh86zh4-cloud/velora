#if canImport(UIKit) && canImport(AVFoundation) && canImport(CoreHaptics)
import UIKit
import AVFoundation
import CoreHaptics
#if canImport(VeloraCore)
import VeloraCore
#endif

/// Synthesizes Velora's offline spatial stadium soundscape (boot contact, net ripple, post ring, dual-tone whistle,
/// crowd anticipation swell, and home-end chants) alongside impulse-scaled CoreHaptics feedback.
public final class VeloraAcousticDirector {
    private let audioGraph = AVAudioEngine()
    private let spatialMixer = AVAudioEnvironmentNode()
    private let contactVoice = AVAudioPlayerNode()
    private let whistleVoice = AVAudioPlayerNode()
    private let crowdBedVoice = AVAudioPlayerNode()
    private let chantVoice = AVAudioPlayerNode()

    private let pcmFormat: AVAudioFormat
    private var clipBank: [String: AVAudioPCMBuffer] = [:]
    private var hapticDriver: CHHapticEngine?
    private var supportsHapticsHardware: Bool = false

    public var pitchVolume: Float = 0.85 {
        didSet { updateGainStaging() }
    }
    public var vibrationScale: Float = 0.85

    private var lastProcessedMarkerTick: Int = -1
    private var lastProcessedEventCount: Int = 0
    private var activeHomeMidiRoot: Int = 53

    public init() {
        self.pcmFormat = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        configureAudioFocusAndGraph()
        synthesizeOfflineAcousticClips(rootMidi: activeHomeMidiRoot)
        prepareHapticActuator()
        registerLifecycleNotifications()
    }

    // MARK: - Audio Focus, Interruption & Graph Setup

    private func configureAudioFocusAndGraph() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.ambient, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        audioGraph.attach(spatialMixer)
        for node in [contactVoice, whistleVoice, crowdBedVoice, chantVoice] {
            audioGraph.attach(node)
            audioGraph.connect(node, to: spatialMixer, format: pcmFormat)
        }
        let stereoOut = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)!
        audioGraph.connect(spatialMixer, to: audioGraph.mainMixerNode, format: stereoOut)
        spatialMixer.listenerPosition = AVAudio3DPoint(x: 0, y: -32, z: 15)

        try? audioGraph.start()
        updateGainStaging()
    }

    private func registerLifecycleNotifications() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            guard let self = self,
                  let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let kind = AVAudioSession.InterruptionType(rawValue: raw) else { return }
            if kind == .began {
                self.audioGraph.pause()
            } else if kind == .ended {
                try? AVAudioSession.sharedInstance().setActive(true)
                try? self.audioGraph.start()
                self.resumeStadiumAmbienceIfNeeded()
            }
        }
    }

    public func pauseForAppBackground() {
        audioGraph.pause()
        hapticDriver?.stop(completionHandler: nil)
    }

    public func resumeFromAppForeground() {
        try? AVAudioSession.sharedInstance().setActive(true)
        if !audioGraph.isRunning {
            try? audioGraph.start()
        }
        try? hapticDriver?.start()
        resumeStadiumAmbienceIfNeeded()
    }

    private func updateGainStaging() {
        let clamped = MathUtil.clamp(pitchVolume, 0, 1)
        audioGraph.mainMixerNode.outputVolume = clamped
        crowdBedVoice.volume = 0.34 * clamped
        chantVoice.volume = 0.22 * clamped
    }

    // MARK: - Offline Acoustic Buffer Synthesis (Zero External Licensed Samples Required)

    public func setHomeClubChantRoot(midiNote: Int) {
        guard midiNote != activeHomeMidiRoot else { return }
        activeHomeMidiRoot = midiNote
        clipBank["chantLoop"] = buildChantLoopBuffer(midiRoot: midiNote)
    }

    private func synthesizeOfflineAcousticClips(rootMidi: Int) {
        clipBank["bootSoft"]   = buildPercussiveClip(duration: 0.11, fStart: 135, fEnd: 48, noiseMix: 0.20, decay: 26)
        clipBank["bootHeavy"]  = buildPercussiveClip(duration: 0.16, fStart: 175, fEnd: 42, noiseMix: 0.34, decay: 19)
        clipBank["postRing"]   = buildMetallicPostClip()
        clipBank["netRipple"]  = buildNetCordClip()
        clipBank["whistleShort"] = buildPeaWhistleClip(pulses: [(0.00, 0.22)])
        clipBank["whistleLong"]  = buildPeaWhistleClip(pulses: [(0.00, 0.22), (0.30, 0.22), (0.60, 0.52)])
        clipBank["crowdRoar"]  = buildCrowdBurstClip(duration: 2.1, bright: true)
        clipBank["crowdLoop"]  = buildCrowdBurstClip(duration: 3.2, bright: false)
        clipBank["chantLoop"]  = buildChantLoopBuffer(midiRoot: rootMidi)
    }

    private func allocateMonoBuffer(seconds: Float) -> (AVAudioPCMBuffer, UnsafeMutablePointer<Float>, Int) {
        let frames = AVAudioFrameCount(max(64, Int(seconds * 44_100)))
        let buf = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: frames)!
        buf.frameLength = frames
        return (buf, buf.floatChannelData![0], Int(frames))
    }

    private func buildPercussiveClip(duration: Float, fStart: Float, fEnd: Float, noiseMix: Float, decay: Float) -> AVAudioPCMBuffer {
        let (buf, ptr, count) = allocateMonoBuffer(seconds: duration)
        var rng = DeterministicRNG(seed: 0xACE1)
        var phase: Float = 0
        for i in 0..<count {
            let t = Float(i) / 44_100.0
            let progress = t / duration
            let freq = MathUtil.lerp(fStart, fEnd, t: min(1.0, progress * 1.8))
            phase += (2.0 * .pi * freq) / 44_100.0
            let env = exp(-decay * t)
            let leatherNoise = rng.nextFloat(in: -1...1) * exp(-decay * 1.9 * t)
            ptr[i] = (sin(phase) * (1.0 - noiseMix) + leatherNoise * noiseMix) * env * 0.85
        }
        return buf
    }

    private func buildMetallicPostClip() -> AVAudioPCMBuffer {
        let (buf, ptr, count) = allocateMonoBuffer(seconds: 0.55)
        for i in 0..<count {
            let t = Float(i) / 44_100.0
            let thud = sin(2.0 * .pi * 92.0 * t) * exp(-22.0 * t) * 0.65
            let ringA = sin(2.0 * .pi * 584.0 * t) * exp(-7.5 * t) * 0.24
            let ringB = sin(2.0 * .pi * 1192.0 * t) * exp(-10.5 * t) * 0.14
            ptr[i] = thud + ringA + ringB
        }
        return buf
    }

    private func buildNetCordClip() -> AVAudioPCMBuffer {
        let (buf, ptr, count) = allocateMonoBuffer(seconds: 0.36)
        var rng = DeterministicRNG(seed: 0x4E4554)
        var lp: Float = 0
        for i in 0..<count {
            let t = Float(i) / 44_100.0
            let white = rng.nextFloat(in: -1...1)
            lp = lp * 0.62 + white * 0.38
            let cordSnap = exp(-9.5 * t) * (0.6 + 0.4 * sin(2.0 * .pi * 34.0 * t))
            ptr[i] = lp * cordSnap * 0.65
        }
        return buf
    }

    private func buildPeaWhistleClip(pulses: [(start: Float, len: Float)]) -> AVAudioPCMBuffer {
        let total = (pulses.last.map { $0.start + $0.len } ?? 0.3) + 0.08
        let (buf, ptr, count) = allocateMonoBuffer(seconds: total)
        for i in 0..<count {
            let t = Float(i) / 44_100.0
            var gate: Float = 0
            for p in pulses where t >= p.start && t <= p.start + p.len {
                let local = t - p.start
                let attack = min(1.0, local / 0.012)
                let release = min(1.0, (p.len - local) / 0.025)
                gate = max(gate, attack * release)
            }
            let peaTrill = 0.68 + 0.32 * sin(2.0 * .pi * 46.0 * t)
            let dualTone = sin(2.0 * .pi * 2780.0 * t) * 0.55 + sin(2.0 * .pi * 3045.0 * t) * 0.45
            ptr[i] = dualTone * peaTrill * gate * 0.45
        }
        return buf
    }

    private func buildCrowdBurstClip(duration: Float, bright: Bool) -> AVAudioPCMBuffer {
        let (buf, ptr, count) = allocateMonoBuffer(seconds: duration)
        var rng = DeterministicRNG(seed: bright ? 0x90A1 : 0xBED0)
        var bandA: Float = 0
        var bandB: Float = 0
        let alpha: Float = bright ? 0.16 : 0.06
        for i in 0..<count {
            let t = Float(i) / 44_100.0
            let raw = rng.nextFloat(in: -1...1)
            bandA += alpha * (raw - bandA)
            bandB += (alpha * 0.4) * (bandA - bandB)
            // Seamless cross-fade envelope at loop edges
            let edge = min(1.0, min(t / 0.18, (duration - t) / 0.25))
            let swell = bright ? exp(-0.85 * max(0, t - 0.22)) : 1.0
            ptr[i] = (bandA - bandB * 0.5) * edge * swell * (bright ? 0.95 : 0.55)
        }
        return buf
    }

    private func buildChantLoopBuffer(midiRoot: Int) -> AVAudioPCMBuffer {
        let duration: Float = 2.4
        let (buf, ptr, count) = allocateMonoBuffer(seconds: duration)
        let rootHz = 440.0 * pow(2.0, Float(midiRoot - 69) / 12.0)
        let intervals: [Float] = [1.0, 1.12246, 1.25992, 1.49831] // Stadium anthem 1-2-3-5 motif
        for i in 0..<count {
            let t = Float(i) / 44_100.0
            let beat = Int((t / duration) * 4.0) % 4
            let localT = fmod(t, duration * 0.25)
            let drum = sin(2.0 * .pi * 68.0 * localT) * exp(-16.0 * localT) * 0.42
            let f = rootHz * intervals[beat]
            let choir = (sin(2.0 * .pi * f * t) + 0.5 * sin(2.0 * .pi * f * 2.003 * t)) * exp(-2.2 * localT) * 0.18
            ptr[i] = drum + choir
        }
        return buf
    }

    // MARK: - Live Match Acoustic & Haptic Synchronization

    public func startMatchAmbience(homeClub: ClubDefinition) {
        setHomeClubChantRoot(midiNote: homeClub.chantBaseMidiNote)
        lastProcessedMarkerTick = -1
        lastProcessedEventCount = 0
        resumeStadiumAmbienceIfNeeded()
    }

    public func stopMatchAmbience() {
        crowdBedVoice.stop()
        chantVoice.stop()
    }

    private func resumeStadiumAmbienceIfNeeded() {
        guard audioGraph.isRunning else { return }
        if !crowdBedVoice.isPlaying, let bed = clipBank["crowdLoop"] {
            crowdBedVoice.scheduleBuffer(bed, at: nil, options: .loops, completionHandler: nil)
            crowdBedVoice.play()
        }
        if !chantVoice.isPlaying, let chant = clipBank["chantLoop"] {
            chantVoice.position = AVAudio3DPoint(x: -52, y: 0, z: 6) // Spatialized behind Home end!
            chantVoice.scheduleBuffer(chant, at: nil, options: .loops, completionHandler: nil)
            chantVoice.play()
        }
    }

    /// Updates spatial audio & impulse-scaled haptics from simulation events and 3D contact markers!
    public func syncWithMatchEngine(_ engine: MatchEngine) -> Float {
        // Dynamic crowd anticipation swell as ball approaches either penalty area!
        let boxProximity = MathUtil.clamp((abs(engine.ball.position.x) - 24.0) / 28.0, 0.0, 1.0)
        let excitement = MathUtil.clamp(0.22 + boxProximity * 0.58, 0.20, 1.0)
        crowdBedVoice.volume = (0.26 + 0.42 * excitement) * pitchVolume

        // Process newly emitted physical contact markers
        for marker in engine.recentContactMarkers where marker.tick > lastProcessedMarkerTick {
            lastProcessedMarkerTick = max(lastProcessedMarkerTick, marker.tick)
            if marker.kind == .plantedFootIK || marker.kind == .turfBounce && marker.impulseMagnitude < 0.8 {
                continue
            }
            contactVoice.position = AVAudio3DPoint(x: marker.position.x, y: marker.position.y, z: marker.position.z)

            switch marker.kind {
            case .footStrike, .cushionTurn, .limbBlock, .keeperSaveCatch, .keeperSaveParry:
                let clipKey = marker.impulseMagnitude > 5.2 ? "bootHeavy" : "bootSoft"
                if let buf = clipBank[clipKey] {
                    contactVoice.volume = MathUtil.clamp(marker.impulseMagnitude / 11.0, 0.22, 1.0) * pitchVolume
                    contactVoice.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
                    contactVoice.play()
                }
                fireImpulseHaptic(impulseNewtonsSec: marker.impulseMagnitude, sharpness: 0.62)

            case .goalpostOrBar:
                if let buf = clipBank["postRing"] {
                    contactVoice.volume = pitchVolume
                    contactVoice.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
                    contactVoice.play()
                }
                fireImpulseHaptic(impulseNewtonsSec: marker.impulseMagnitude * 1.25, sharpness: 0.92)

            case .goalNetImpact:
                if let buf = clipBank["netRipple"] {
                    contactVoice.volume = 0.85 * pitchVolume
                    contactVoice.scheduleBuffer(buf, at: nil, options: .interrupts, completionHandler: nil)
                    contactVoice.play()
                }
                fireImpulseHaptic(impulseNewtonsSec: 4.5, sharpness: 0.35)

            default:
                break
            }
        }

        // Process referee whistles & goal roars
        if engine.events.count > lastProcessedEventCount {
            for ev in engine.events[lastProcessedEventCount..<engine.events.count] {
                switch ev.kind {
                case .goalScored:
                    if let roar = clipBank["crowdRoar"] {
                        whistleVoice.volume = pitchVolume
                        whistleVoice.scheduleBuffer(roar, at: nil, options: .interrupts, completionHandler: nil)
                        whistleVoice.play()
                    }
                    fireImpulseHaptic(impulseNewtonsSec: 12.0, sharpness: 0.75)
                case .kickoffWhistle, .foulWhistled, .offsideWhistled, .penaltyAwarded, .advantagePulledBack:
                    if let w = clipBank["whistleShort"] {
                        whistleVoice.volume = 0.75 * pitchVolume
                        whistleVoice.scheduleBuffer(w, at: nil, options: .interrupts, completionHandler: nil)
                        whistleVoice.play()
                    }
                case .halfTimeWhistle, .fullTimeWhistle:
                    if let w = clipBank["whistleLong"] {
                        whistleVoice.volume = 0.85 * pitchVolume
                        whistleVoice.scheduleBuffer(w, at: nil, options: .interrupts, completionHandler: nil)
                        whistleVoice.play()
                    }
                default:
                    break
                }
            }
            lastProcessedEventCount = engine.events.count
        }
        return excitement
    }

    // MARK: - Impulse-Scaled CoreHaptics

    private func prepareHapticActuator() {
        supportsHapticsHardware = CHHapticEngine.capabilitiesForHardware().supportsHaptics
        guard supportsHapticsHardware else { return }
        hapticDriver = try? CHHapticEngine()
        try? hapticDriver?.start()
    }

    public func fireImpulseHaptic(impulseNewtonsSec: Float, sharpness: Float) {
        guard vibrationScale > 0.02, supportsHapticsHardware, let driver = hapticDriver else { return }
        let normIntensity = MathUtil.clamp((impulseNewtonsSec / 12.5) * vibrationScale, 0.15, 1.0)
        let pIntensity = CHHapticEventParameter(parameterID: .hapticIntensity, value: normIntensity)
        let pSharpness = CHHapticEventParameter(parameterID: .hapticSharpness, value: MathUtil.clamp(sharpness, 0.1, 1.0))
        let transient = CHHapticEvent(eventType: .hapticTransient, parameters: [pIntensity, pSharpness], relativeTime: 0)
        if let pattern = try? CHHapticPattern(events: [transient], parameters: []),
           let player = try? driver.makePlayer(with: pattern) {
            try? player.start(atTime: 0)
        }
    }
}
#endif
