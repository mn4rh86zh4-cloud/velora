import Foundation

// MARK: - User Settings & Knockout Cup Tournament State

public struct VeloraUserSettings: Sendable, Codable, Equatable {
    public var language: AppLanguage
    public var difficulty: AIDifficulty
    public var matchDurationMinutes: Int    // 3, 5, or 8 minutes
    public var weather: PitchWeather
    public var leftHandedControls: Bool
    public var stickDeadZone: Float         // 0.05 .. 0.25
    public var controlOpacity: Float        // 0.35 .. 1.00
    public var highContrastMode: Bool
    public var reducedMotionMode: Bool
    public var batterySaver30FPS: Bool
    public var crowdAndPitchVolume: Float   // 0.0 .. 1.0
    public var musicMenuVolume: Float       // 0.0 .. 1.0
    public var hapticsIntensity: Float      // 0.0 .. 1.0
    public var crowdDensityTier: Int        // 0 = low, 1 = balanced, 2 = full
    public var shadowsEnabled: Bool

    public static let `default` = VeloraUserSettings(
        language: .english,
        difficulty: .pro,
        matchDurationMinutes: 5,
        weather: .floodlitClear,
        leftHandedControls: false,
        stickDeadZone: 0.10,
        controlOpacity: 0.84,
        highContrastMode: false,
        reducedMotionMode: false,
        batterySaver30FPS: false,
        crowdAndPitchVolume: 0.85,
        musicMenuVolume: 0.70,
        hapticsIntensity: 0.85,
        crowdDensityTier: 2,
        shadowsEnabled: true
    )

    public init(
        language: AppLanguage,
        difficulty: AIDifficulty,
        matchDurationMinutes: Int,
        weather: PitchWeather,
        leftHandedControls: Bool,
        stickDeadZone: Float,
        controlOpacity: Float,
        highContrastMode: Bool,
        reducedMotionMode: Bool,
        batterySaver30FPS: Bool,
        crowdAndPitchVolume: Float,
        musicMenuVolume: Float,
        hapticsIntensity: Float,
        crowdDensityTier: Int,
        shadowsEnabled: Bool
    ) {
        self.language = language
        self.difficulty = difficulty
        self.matchDurationMinutes = [3, 5, 8].contains(matchDurationMinutes) ? matchDurationMinutes : 5
        self.weather = weather
        self.leftHandedControls = leftHandedControls
        self.stickDeadZone = MathUtil.clamp(stickDeadZone, 0.05, 0.25)
        self.controlOpacity = MathUtil.clamp(controlOpacity, 0.30, 1.0)
        self.highContrastMode = highContrastMode
        self.reducedMotionMode = reducedMotionMode
        self.batterySaver30FPS = batterySaver30FPS
        self.crowdAndPitchVolume = MathUtil.clamp(crowdAndPitchVolume, 0, 1)
        self.musicMenuVolume = MathUtil.clamp(musicMenuVolume, 0, 1)
        self.hapticsIntensity = MathUtil.clamp(hapticsIntensity, 0, 1)
        self.crowdDensityTier = MathUtil.clamp(crowdDensityTier, 0, 2)
        self.shadowsEnabled = shadowsEnabled
    }
}

public enum CupRoundStage: Int, Sendable, Codable, CaseIterable {
    case quarterfinals = 0
    case semifinals = 1
    case grandFinal = 2
    case completed = 3
}

public struct CupFixture: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var stage: CupRoundStage
    public var homeClubID: String
    public var awayClubID: String
    public var homeGoals: Int?
    public var awayGoals: Int?
    public var homePenalties: Int?
    public var awayPenalties: Int?
    public var winnerClubID: String?

    public init(id: String, stage: CupRoundStage, homeClubID: String, awayClubID: String) {
        self.id = id
        self.stage = stage
        self.homeClubID = homeClubID
        self.awayClubID = awayClubID
    }

    public var isPlayed: Bool { winnerClubID != nil }
}

public struct KnockoutCupState: Sendable, Codable, Equatable {
    public var userClubID: String
    public var stage: CupRoundStage
    public var quarterfinals: [CupFixture]
    public var semifinals: [CupFixture]
    public var grandFinal: CupFixture?
    public var championClubID: String?
    public var seed: UInt64

    public static func createNew(
        userClubID: String,
        allClubs: [ClubDefinition],
        seed: UInt64 = 0x56454C4F52414355
    ) -> KnockoutCupState {
        var rng = DeterministicRNG(seed: seed)
        var ids = allClubs.map(\.id)
        // Fisher-Yates deterministic shuffle
        if ids.count > 1 {
            for i in stride(from: ids.count - 1, through: 1, by: -1) {
                let j = rng.nextInt(upperBound: i + 1)
                ids.swapAt(i, j)
            }
        }
        while ids.count < 8 {
            ids.append("port_azur")
        }
        // Ensure userClubID is in the 8 participants
        if !ids.prefix(8).contains(userClubID) {
            ids[0] = userClubID
        }

        let qf = (0..<4).map { idx in
            CupFixture(
                id: "QF_\(idx + 1)",
                stage: .quarterfinals,
                homeClubID: ids[idx * 2],
                awayClubID: ids[idx * 2 + 1]
            )
        }

        return KnockoutCupState(
            userClubID: userClubID,
            stage: .quarterfinals,
            quarterfinals: qf,
            semifinals: [],
            grandFinal: nil,
            championClubID: nil,
            seed: seed
        )
    }

    public var currentUserFixture: CupFixture? {
        switch stage {
        case .quarterfinals:
            return quarterfinals.first { !$0.isPlayed && ($0.homeClubID == userClubID || $0.awayClubID == userClubID) }
        case .semifinals:
            return semifinals.first { !$0.isPlayed && ($0.homeClubID == userClubID || $0.awayClubID == userClubID) }
        case .grandFinal:
            if let gf = grandFinal, !gf.isPlayed, (gf.homeClubID == userClubID || gf.awayClubID == userClubID) {
                return gf
            }
            return nil
        case .completed:
            return nil
        }
    }

    public var isUserEliminated: Bool {
        let played = quarterfinals + semifinals + (grandFinal.map { [$0] } ?? [])
        return played.contains {
            $0.isPlayed &&
            ($0.homeClubID == userClubID || $0.awayClubID == userClubID) &&
            $0.winnerClubID != userClubID
        }
    }

    /// Records the user's fixture result, simulates remaining AI ties in the current round, and advances the bracket!
    public mutating func recordResultAndAdvanceRound(
        fixtureID: String,
        homeGoals: Int,
        awayGoals: Int,
        homePenalties: Int?,
        awayPenalties: Int?,
        clubsByID: [String: ClubDefinition]
    ) {
        var rng = DeterministicRNG(seed: seed ^ UInt64(stage.rawValue + 17) &* 0x9E3779B9)

        func resolveWinner(fixture: inout CupFixture, hg: Int, ag: Int, hp: Int?, ap: Int?) {
            fixture.homeGoals = hg
            fixture.awayGoals = ag
            if hg > ag {
                fixture.winnerClubID = fixture.homeClubID
            } else if ag > hg {
                fixture.winnerClubID = fixture.awayClubID
            } else {
                let finalHP = hp ?? 5
                let finalAP = ap ?? (finalHP == 5 ? 4 : 5)
                fixture.homePenalties = finalHP
                fixture.awayPenalties = finalAP
                fixture.winnerClubID = (finalHP >= finalAP) ? fixture.homeClubID : fixture.awayClubID
            }
        }

        func simulateAIFixture(_ fixture: inout CupFixture) {
            guard !fixture.isPlayed else { return }
            let homeRating = KnockoutCupState.clubStrength(clubsByID[fixture.homeClubID]) + 1.5
            let awayRating = KnockoutCupState.clubStrength(clubsByID[fixture.awayClubID])
            let homeLambda = max(0.4, 1.25 + (homeRating - awayRating) * 0.09)
            let awayLambda = max(0.4, 1.10 + (awayRating - homeRating) * 0.09)
            let hg = KnockoutCupState.samplePoisson(lambda: homeLambda, rng: &rng)
            let ag = KnockoutCupState.samplePoisson(lambda: awayLambda, rng: &rng)
            if hg != ag {
                resolveWinner(fixture: &fixture, hg: hg, ag: ag, hp: nil, ap: nil)
            } else {
                let homeWinsPens = rng.nextFloat() < 0.52
                resolveWinner(fixture: &fixture, hg: hg, ag: ag, hp: homeWinsPens ? 5 : 4, ap: homeWinsPens ? 4 : 5)
            }
        }

        switch stage {
        case .quarterfinals:
            for i in quarterfinals.indices {
                if quarterfinals[i].id == fixtureID {
                    resolveWinner(fixture: &quarterfinals[i], hg: homeGoals, ag: awayGoals, hp: homePenalties, ap: awayPenalties)
                } else {
                    simulateAIFixture(&quarterfinals[i])
                }
            }
            if quarterfinals.allSatisfy(\.isPlayed) {
                semifinals = [
                    CupFixture(id: "SF_1", stage: .semifinals, homeClubID: quarterfinals[0].winnerClubID!, awayClubID: quarterfinals[1].winnerClubID!),
                    CupFixture(id: "SF_2", stage: .semifinals, homeClubID: quarterfinals[2].winnerClubID!, awayClubID: quarterfinals[3].winnerClubID!)
                ]
                stage = .semifinals
                // If user was knocked out, auto-finish tournament to crown a champion
                if isUserEliminated {
                    advanceRemainingWhenUserEliminated(sim: simulateAIFixture)
                }
            }

        case .semifinals:
            for i in semifinals.indices {
                if semifinals[i].id == fixtureID {
                    resolveWinner(fixture: &semifinals[i], hg: homeGoals, ag: awayGoals, hp: homePenalties, ap: awayPenalties)
                } else {
                    simulateAIFixture(&semifinals[i])
                }
            }
            if semifinals.allSatisfy(\.isPlayed) {
                grandFinal = CupFixture(id: "FINAL", stage: .grandFinal, homeClubID: semifinals[0].winnerClubID!, awayClubID: semifinals[1].winnerClubID!)
                stage = .grandFinal
                if isUserEliminated {
                    advanceRemainingWhenUserEliminated(sim: simulateAIFixture)
                }
            }

        case .grandFinal:
            if var gf = grandFinal {
                if gf.id == fixtureID {
                    resolveWinner(fixture: &gf, hg: homeGoals, ag: awayGoals, hp: homePenalties, ap: awayPenalties)
                } else {
                    simulateAIFixture(&gf)
                }
                championClubID = gf.winnerClubID
                grandFinal = gf
                stage = .completed
            }

        case .completed:
            break
        }
    }

    private mutating func advanceRemainingWhenUserEliminated(
        sim: (inout CupFixture) -> Void
    ) {
        if stage == .semifinals {
            for i in semifinals.indices { sim(&semifinals[i]) }
            grandFinal = CupFixture(id: "FINAL", stage: .grandFinal, homeClubID: semifinals[0].winnerClubID!, awayClubID: semifinals[1].winnerClubID!)
            stage = .grandFinal
        }
        if stage == .grandFinal, var gf = grandFinal {
            sim(&gf)
            championClubID = gf.winnerClubID
            grandFinal = gf
            stage = .completed
        }
    }

    private static func clubStrength(_ club: ClubDefinition?) -> Float {
        guard let club = club else { return 75.0 }
        let starters = club.roster.filter(\.isStarter)
        guard !starters.isEmpty else { return 75.0 }
        let total = starters.reduce(0) { $0 + $1.attributes.overall(for: $1.primaryPosition) }
        return Float(total) / Float(starters.count)
    }

    private static func samplePoisson(lambda: Float, rng: inout DeterministicRNG) -> Int {
        let L = exp(-lambda)
        var k = 0
        var p: Float = 1.0
        repeat {
            k += 1
            p *= max(1e-5, rng.nextFloat())
        } while p > L && k < 7
        return k - 1
    }
}

// MARK: - Checksummed Persistence & Corrupted-Save Recovery Manager

public protocol KeyValueByteStore: Sendable {
    func readData(forKey key: String) -> Data?
    func writeData(_ data: Data, forKey key: String)
    func removeData(forKey key: String)
}

public final class FileDirectoryByteStore: KeyValueByteStore, @unchecked Sendable {
    public let directoryURL: URL

    public init(directoryURL: URL) {
        self.directoryURL = directoryURL
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
    }

    public static var defaultAppSupportStore: FileDirectoryByteStore {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        return FileDirectoryByteStore(directoryURL: base.appendingPathComponent("VeloraSaves", isDirectory: true))
    }

    public func readData(forKey key: String) -> Data? {
        let url = directoryURL.appendingPathComponent("\(key).velorasave")
        return try? Data(contentsOf: url)
    }

    public func writeData(_ data: Data, forKey key: String) {
        let url = directoryURL.appendingPathComponent("\(key).velorasave")
        try? data.write(to: url, options: .atomic)
    }

    public func removeData(forKey key: String) {
        let url = directoryURL.appendingPathComponent("\(key).velorasave")
        try? FileManager.default.removeItem(at: url)
    }
}

public final class InMemoryByteStore: KeyValueByteStore, @unchecked Sendable {
    private var dict: [String: Data] = [:]
    public init() {}
    public func readData(forKey key: String) -> Data? { dict[key] }
    public func writeData(_ data: Data, forKey key: String) { dict[key] = data }
    public func removeData(forKey key: String) { dict.removeValue(forKey: key) }
}

private struct IntegrityEnvelope: Codable {
    var schemaVersion: Int
    var fnv1aChecksum: UInt64
    var payloadBase64: String
}

/// Persists settings, tactical overrides, knockout cup progress, and mid-match interruption snapshots
/// with FNV-1a integrity verification and safe corrupted-save detection/recovery.
public final class VeloraPersistenceManager: @unchecked Sendable {
    public static let currentSchemaVersion = 1

    public let store: KeyValueByteStore
    public private(set) var didRecoverFromCorruptedSave: Bool = false

    public init(store: KeyValueByteStore) {
        self.store = store
    }

    public func saveCodable<T: Encodable>(_ value: T, key: String) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(value)
        let checksum = ChecksumUtil.fnv1a64(payload)
        let envelope = IntegrityEnvelope(
            schemaVersion: Self.currentSchemaVersion,
            fnv1aChecksum: checksum,
            payloadBase64: payload.base64EncodedString()
        )
        let raw = try encoder.encode(envelope)
        store.writeData(raw, forKey: key)
    }

    public func loadCodable<T: Decodable>(_ type: T.Type, key: String, fallback: @autoclosure () -> T) -> T {
        guard let raw = store.readData(forKey: key) else {
            return fallback()
        }
        do {
            let envelope = try JSONDecoder().decode(IntegrityEnvelope.self, from: raw)
            guard envelope.schemaVersion == Self.currentSchemaVersion,
                  let payload = Data(base64Encoded: envelope.payloadBase64) else {
                return handleCorruption(key: key, fallback: fallback())
            }
            let actualChecksum = ChecksumUtil.fnv1a64(payload)
            guard actualChecksum == envelope.fnv1aChecksum else {
                return handleCorruption(key: key, fallback: fallback())
            }
            return try JSONDecoder().decode(T.self, from: payload)
        } catch {
            return handleCorruption(key: key, fallback: fallback())
        }
    }

    public func clearCorruptionFlag() {
        didRecoverFromCorruptedSave = false
    }

    private func handleCorruption<T>(key: String, fallback: T) -> T {
        didRecoverFromCorruptedSave = true
        store.removeData(forKey: key)
        return fallback
    }
}
