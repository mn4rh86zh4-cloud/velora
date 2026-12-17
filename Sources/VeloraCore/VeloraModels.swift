import Foundation

// MARK: - Language & Localization

public enum AppLanguage: String, Sendable, Codable, CaseIterable {
    case english = "en"
    case french = "fr"
    case arabic = "ar"

    public var isRightToLeft: Bool {
        self == .arabic
    }

    public var displayName: String {
        switch self {
        case .english: return "English"
        case .french: return "Français"
        case .arabic: return "العربية"
        }
    }
}

public struct LocalizationCatalog: Sendable, Codable {
    public var strings: [String: [String: String]]

    public init(strings: [String: [String: String]]) {
        self.strings = strings
    }

    public func text(_ key: String, language: AppLanguage) -> String {
        if let entry = strings[key] {
            if let localized = entry[language.rawValue] {
                return localized
            }
            if let fallback = entry[AppLanguage.english.rawValue] {
                return fallback
            }
        }
        return key
    }
}

// MARK: - Color & Kit Contrast Validation

public struct RGBColor: Sendable, Codable, Equatable, Hashable {
    public var r: Float
    public var g: Float
    public var b: Float

    public init(_ r: Float, _ g: Float, _ b: Float) {
        self.r = MathUtil.clamp(r, 0, 1)
        self.g = MathUtil.clamp(g, 0, 1)
        self.b = MathUtil.clamp(b, 0, 1)
    }

    public init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        if cleaned.count == 6 {
            self.r = Float((int >> 16) & 0xFF) / 255.0
            self.g = Float((int >> 8) & 0xFF) / 255.0
            self.b = Float(int & 0xFF) / 255.0
        } else {
            self.r = 0.5
            self.g = 0.5
            self.b = 0.5
        }
    }

    public var hexString: String {
        String(
            format: "#%02X%02X%02X",
            Int(round(r * 255)),
            Int(round(g * 255)),
            Int(round(b * 255))
        )
    }

    /// WCAG 2.1 relative luminance
    public var relativeLuminance: Float {
        func linearize(_ c: Float) -> Float {
            c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    public func wcagContrastRatio(against other: RGBColor) -> Float {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    /// Perceptual weighted RGB Euclidean distance in [0, ~3.0]
    public func perceptualDistance(to other: RGBColor) -> Float {
        let rMean = (r + other.r) * 0.5
        let dr = r - other.r
        let dg = g - other.g
        let db = b - other.b
        let wr = 2.0 + rMean
        let wg: Float = 4.0
        let wb = 3.0 - rMean
        return sqrt(wr * dr * dr + wg * dg * dg + wb * db * db)
    }
}

public enum KitPatternStyle: String, Sendable, Codable, CaseIterable {
    case solid
    case verticalStripes
    case diagonalSash
    case chestBand
    case halves
    case pinstripes
}

public struct ClubKit: Sendable, Codable, Equatable {
    public var name: String
    public var shirtPrimaryHex: String
    public var shirtSecondaryHex: String
    public var shortsHex: String
    public var socksHex: String
    public var numberHex: String
    public var pattern: KitPatternStyle

    public init(
        name: String,
        shirtPrimaryHex: String,
        shirtSecondaryHex: String,
        shortsHex: String,
        socksHex: String,
        numberHex: String,
        pattern: KitPatternStyle
    ) {
        self.name = name
        self.shirtPrimaryHex = shirtPrimaryHex
        self.shirtSecondaryHex = shirtSecondaryHex
        self.shortsHex = shortsHex
        self.socksHex = socksHex
        self.numberHex = numberHex
        self.pattern = pattern
    }

    public var primaryColor: RGBColor { RGBColor(hex: shirtPrimaryHex) }
    public var secondaryColor: RGBColor { RGBColor(hex: shirtSecondaryHex) }
    public var shortsColor: RGBColor { RGBColor(hex: shortsHex) }
    public var socksColor: RGBColor { RGBColor(hex: socksHex) }
    public var numberColor: RGBColor { RGBColor(hex: numberHex) }
}

public enum KitContrastChecker {
    /// Evaluates whether two kits are cleanly distinguishable on a green pitch, optionally stricter in High Contrast mode.
    public static func areKitsDistinct(_ a: ClubKit, _ b: ClubKit, highContrast: Bool = false) -> Bool {
        let pDist = a.primaryColor.perceptualDistance(to: b.primaryColor)
        let lumRatio = a.primaryColor.wcagContrastRatio(against: b.primaryColor)
        let minPerceptual: Float = highContrast ? 1.15 : 0.85
        let minLuminanceRatio: Float = highContrast ? 2.2 : 1.55
        return pDist >= minPerceptual || lumRatio >= minLuminanceRatio
    }

    /// Selects clash-free outfield & goalkeeper kits for Home and Away clubs.
    public static func resolveMatchKits(
        homeClub: ClubDefinition,
        awayClub: ClubDefinition,
        preferHomeAlternate: Bool = false,
        highContrast: Bool = false
    ) -> (homeOutfield: ClubKit, awayOutfield: ClubKit, homeGK: ClubKit, awayGK: ClubKit) {
        let homeKit = preferHomeAlternate ? homeClub.awayKit : homeClub.homeKit
        var awayKit = awayClub.homeKit
        if !areKitsDistinct(homeKit, awayKit, highContrast: highContrast) {
            awayKit = awayClub.awayKit
        }
        // High-contrast fallback override if custom matchup still sits too close
        if !areKitsDistinct(homeKit, awayKit, highContrast: highContrast) {
            let homeBright = homeKit.primaryColor.relativeLuminance > 0.35
            awayKit = ClubKit(
                name: "High-Contrast Alternate",
                shirtPrimaryHex: homeBright ? "#0A1122" : "#F4EFE6",
                shirtSecondaryHex: "#C87544",
                shortsHex: homeBright ? "#0A1122" : "#18243D",
                socksHex: homeBright ? "#101B33" : "#F4EFE6",
                numberHex: homeBright ? "#F4EFE6" : "#0A1122",
                pattern: .solid
            )
        }

        let gkCandidates: [ClubKit] = [
            homeClub.gkKit,
            awayClub.gkKit,
            ClubKit(name: "Volt Citrus GK", shirtPrimaryHex: "#D4F238", shirtSecondaryHex: "#101B33", shortsHex: "#1A252C", socksHex: "#D4F238", numberHex: "#0A1122", pattern: .solid),
            ClubKit(name: "Coral Ember GK", shirtPrimaryHex: "#FF5E4D", shirtSecondaryHex: "#F4EFE6", shortsHex: "#2B1418", socksHex: "#FF5E4D", numberHex: "#FFFFFF", pattern: .solid),
            ClubKit(name: "Glacier Cyan GK", shirtPrimaryHex: "#38D9F5", shirtSecondaryHex: "#0A1122", shortsHex: "#0D2430", socksHex: "#38D9F5", numberHex: "#0A1122", pattern: .solid),
            ClubKit(name: "Charcoal Graphite GK", shirtPrimaryHex: "#232730", shirtSecondaryHex: "#C87544", shortsHex: "#181B22", socksHex: "#232730", numberHex: "#F4EFE6", pattern: .solid)
        ]

        let homeGK = gkCandidates.first {
            areKitsDistinct($0, homeKit, highContrast: false) && areKitsDistinct($0, awayKit, highContrast: false)
        } ?? gkCandidates[2]

        let awayGK = gkCandidates.first {
            areKitsDistinct($0, homeKit, highContrast: false) &&
            areKitsDistinct($0, awayKit, highContrast: false) &&
            areKitsDistinct($0, homeGK, highContrast: false)
        } ?? gkCandidates[3]

        return (homeKit, awayKit, homeGK, awayGK)
    }
}

// MARK: - Club Crest, Players & Tactical Profiles

public enum BadgeSilhouette: String, Sendable, Codable, CaseIterable {
    case lighthouseCircle      // Port Azur: copper lighthouse on navy circle
    case duneLozenge           // Sirocco Vale: ivory dune on rust lozenge
    case cedarOpenArch         // Atlas Bloom: violet cedar in open arch
    case heronDoubleWave       // Northmere: teal heron over two waves
    case anvilHexShield        // Caldera Forge: gold anvil spark in hexagonal basalt shield
    case spireDiamond          // Veridian Crown: emerald three-leaf spire on diamond escutcheon
    case sunburstPillars       // Solstice Reyes: ochre sunburst wheel framing twin pillars
    case compassOctagon        // Brumeux Harbor: silver anchor-compass rose inside octagonal crest
}

public enum PreferredFoot: String, Sendable, Codable, CaseIterable {
    case right
    case left

    /// Lateral sign in right-handed pitch local frame (+X forward, +Y left, -Y right)
    public var localLateralSign: Float {
        self == .right ? -1.0 : 1.0
    }

    public var opposite: PreferredFoot {
        self == .right ? .left : .right
    }
}

public enum PlayerPositionGroup: String, Sendable, Codable, CaseIterable {
    case goalkeeper = "GK"
    case centerBack = "CB"
    case fullBack = "FB"
    case defensiveMid = "DM"
    case centralMid = "CM"
    case winger = "WG"
    case striker = "ST"

    public var isOutfield: Bool {
        self != .goalkeeper
    }
}

public enum AthleteBuildType: String, Sendable, Codable, CaseIterable {
    case lean
    case athletic
    case stocky
    case towering

    public var shoulderWidthScale: Float {
        switch self {
        case .lean: return 0.93
        case .athletic: return 1.00
        case .stocky: return 1.09
        case .towering: return 1.04
        }
    }

    public var limbThicknessScale: Float {
        switch self {
        case .lean: return 0.91
        case .athletic: return 1.00
        case .stocky: return 1.11
        case .towering: return 1.02
        }
    }
}

public enum HairStyleType: String, Sendable, Codable, CaseIterable {
    case buzz
    case fade
    case curls
    case locs
    case texturedCrop
    case sweptWaves
    case headband
    case topKnot
}

public enum PlayingTrait: String, Sendable, Codable, CaseIterable {
    case finesseSpecialist
    case earlyCrosser
    case pressResistant
    case sweeperKeeper
    case overlappingEngine
    case aerialTarget
    case laneInterceptor
    case ankleBreaker
}

public struct PlayerAttributes: Sendable, Codable, Equatable {
    public var pace: Int           // 50-95
    public var acceleration: Int   // 50-95
    public var dribbling: Int      // 40-95
    public var passing: Int        // 45-95
    public var shooting: Int       // 35-95
    public var defending: Int      // 30-95
    public var physical: Int       // 45-95
    public var goalkeeping: Int    // 15-92
    public var composure: Int      // 50-95

    public init(
        pace: Int,
        acceleration: Int,
        dribbling: Int,
        passing: Int,
        shooting: Int,
        defending: Int,
        physical: Int,
        goalkeeping: Int,
        composure: Int
    ) {
        self.pace = pace
        self.acceleration = acceleration
        self.dribbling = dribbling
        self.passing = passing
        self.shooting = shooting
        self.defending = defending
        self.physical = physical
        self.goalkeeping = goalkeeping
        self.composure = composure
    }

    public func overall(for role: PlayerPositionGroup) -> Int {
        switch role {
        case .goalkeeper:
            return (goalkeeping * 6 + composure * 2 + passing + physical) / 10
        case .centerBack:
            return (defending * 5 + physical * 3 + pace + passing) / 10
        case .fullBack:
            return (pace * 3 + defending * 3 + passing * 2 + dribbling + physical) / 10
        case .defensiveMid:
            return (defending * 3 + passing * 3 + physical * 2 + composure * 2) / 10
        case .centralMid:
            return (passing * 4 + dribbling * 2 + composure * 2 + pace + defending) / 10
        case .winger:
            return (pace * 3 + acceleration * 2 + dribbling * 3 + passing + shooting) / 10
        case .striker:
            return (shooting * 4 + pace * 2 + dribbling * 2 + composure + physical) / 10
        }
    }
}

public struct PlayerDefinition: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var shirtNumber: Int
    public var givenName: String
    public var familyName: String
    public var displayShortName: String
    public var primaryPosition: PlayerPositionGroup
    public var isStarter: Bool
    public var preferredFoot: PreferredFoot
    public var weakFootStars: Int      // 1..5
    public var skillStars: Int         // 1..5
    public var heightMeters: Float     // 1.67..1.98
    public var weightKg: Float         // 63..94
    public var buildType: AthleteBuildType
    public var skinToneIndex: Int      // 0..5
    public var hairStyle: HairStyleType
    public var hairColorHex: String
    public var bootColorHex: String
    public var attributes: PlayerAttributes
    public var traits: [PlayingTrait]

    public init(
        id: String,
        shirtNumber: Int,
        givenName: String,
        familyName: String,
        displayShortName: String,
        primaryPosition: PlayerPositionGroup,
        isStarter: Bool,
        preferredFoot: PreferredFoot,
        weakFootStars: Int,
        skillStars: Int,
        heightMeters: Float,
        weightKg: Float,
        buildType: AthleteBuildType,
        skinToneIndex: Int,
        hairStyle: HairStyleType,
        hairColorHex: String,
        bootColorHex: String,
        attributes: PlayerAttributes,
        traits: [PlayingTrait]
    ) {
        self.id = id
        self.shirtNumber = shirtNumber
        self.givenName = givenName
        self.familyName = familyName
        self.displayShortName = displayShortName
        self.primaryPosition = primaryPosition
        self.isStarter = isStarter
        self.preferredFoot = preferredFoot
        self.weakFootStars = weakFootStars
        self.skillStars = skillStars
        self.heightMeters = heightMeters
        self.weightKg = weightKg
        self.buildType = buildType
        self.skinToneIndex = skinToneIndex
        self.hairStyle = hairStyle
        self.hairColorHex = hairColorHex
        self.bootColorHex = bootColorHex
        self.attributes = attributes
        self.traits = traits
    }
}

public enum FormationID: String, Sendable, Codable, CaseIterable {
    case f433 = "4-3-3"
    case f4231 = "4-2-3-1"
    case f442 = "4-4-2"
    case f343 = "3-4-3"
    case f532 = "5-3-2"

    /// Normalized base anchors for 11 starters: x in [-0.96, +0.42] (own goal at -1.0, attacking +1.0), y in [-0.78, +0.78]
    public var anchors: [(slotRole: PlayerPositionGroup, xNorm: Float, yNorm: Float)] {
        switch self {
        case .f433:
            return [
                (.goalkeeper, -0.95,  0.00),
                (.fullBack,   -0.55,  0.66), // LB (+Y left)
                (.centerBack, -0.62,  0.24), // LCB
                (.centerBack, -0.62, -0.24), // RCB
                (.fullBack,   -0.55, -0.66), // RB (-Y right)
                (.defensiveMid, -0.34, 0.00),
                (.centralMid, -0.18,  0.34),
                (.centralMid, -0.18, -0.34),
                (.winger,      0.20,  0.68), // LW
                (.striker,     0.28,  0.00), // ST
                (.winger,      0.20, -0.68)  // RW
            ]
        case .f4231:
            return [
                (.goalkeeper,   -0.95,  0.00),
                (.fullBack,     -0.56,  0.65),
                (.centerBack,   -0.63,  0.24),
                (.centerBack,   -0.63, -0.24),
                (.fullBack,     -0.56, -0.65),
                (.defensiveMid, -0.36,  0.22),
                (.defensiveMid, -0.36, -0.22),
                (.winger,        0.04,  0.64),
                (.centralMid,    0.02,  0.00), // CAM
                (.winger,        0.04, -0.64),
                (.striker,       0.28,  0.00)
            ]
        case .f442:
            return [
                (.goalkeeper, -0.95,  0.00),
                (.fullBack,   -0.56,  0.65),
                (.centerBack, -0.63,  0.24),
                (.centerBack, -0.63, -0.24),
                (.fullBack,   -0.56, -0.65),
                (.winger,     -0.14,  0.66),
                (.centralMid, -0.24,  0.20),
                (.centralMid, -0.24, -0.20),
                (.winger,     -0.14, -0.66),
                (.striker,     0.25,  0.22),
                (.striker,     0.25, -0.22)
            ]
        case .f343:
            return [
                (.goalkeeper, -0.95,  0.00),
                (.centerBack, -0.60,  0.42),
                (.centerBack, -0.64,  0.00),
                (.centerBack, -0.60, -0.42),
                (.fullBack,   -0.20,  0.72),
                (.centralMid, -0.26,  0.22),
                (.centralMid, -0.26, -0.22),
                (.fullBack,   -0.20, -0.72),
                (.winger,      0.20,  0.60),
                (.striker,     0.28,  0.00),
                (.winger,      0.20, -0.60)
            ]
        case .f532:
            return [
                (.goalkeeper,   -0.95,  0.00),
                (.fullBack,     -0.48,  0.70),
                (.centerBack,   -0.63,  0.38),
                (.centerBack,   -0.66,  0.00),
                (.centerBack,   -0.63, -0.38),
                (.fullBack,     -0.48, -0.70),
                (.centralMid,   -0.24,  0.34),
                (.defensiveMid, -0.34,  0.00),
                (.centralMid,   -0.24, -0.34),
                (.striker,       0.24,  0.22),
                (.striker,       0.24, -0.22)
            ]
        }
    }
}

public struct TacticalProfile: Sendable, Codable, Equatable {
    public var formation: FormationID
    public var lineHeight: Float         // 0.0 (low block) .. 1.0 (high line)
    public var pressingIntensity: Float  // 0.0 (contain) .. 1.0 (counter-press)
    public var buildupTempo: Float       // 0.0 (patient) .. 1.0 (direct vertical)
    public var attackingWidth: Float     // 0.0 (narrow interior) .. 1.0 (touchline stretch)

    public init(
        formation: FormationID = .f433,
        lineHeight: Float = 0.55,
        pressingIntensity: Float = 0.55,
        buildupTempo: Float = 0.50,
        attackingWidth: Float = 0.60
    ) {
        self.formation = formation
        self.lineHeight = MathUtil.clamp(lineHeight, 0, 1)
        self.pressingIntensity = MathUtil.clamp(pressingIntensity, 0, 1)
        self.buildupTempo = MathUtil.clamp(buildupTempo, 0, 1)
        self.attackingWidth = MathUtil.clamp(attackingWidth, 0, 1)
    }
}

public struct ClubDefinition: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var code: String
    public var name: String
    public var cityRegion: String
    public var stadiumName: String
    public var badgeSilhouette: BadgeSilhouette
    public var badgePrimaryHex: String
    public var badgeSecondaryHex: String
    public var badgeAccentHex: String
    public var homeKit: ClubKit
    public var awayKit: ClubKit
    public var gkKit: ClubKit
    public var defaultTactics: TacticalProfile
    public var chantBaseMidiNote: Int
    public var roster: [PlayerDefinition] // 18 players (11 starters + 7 substitutes)

    public init(
        id: String,
        code: String,
        name: String,
        cityRegion: String,
        stadiumName: String,
        badgeSilhouette: BadgeSilhouette,
        badgePrimaryHex: String,
        badgeSecondaryHex: String,
        badgeAccentHex: String,
        homeKit: ClubKit,
        awayKit: ClubKit,
        gkKit: ClubKit,
        defaultTactics: TacticalProfile,
        chantBaseMidiNote: Int,
        roster: [PlayerDefinition]
    ) {
        self.id = id
        self.code = code
        self.name = name
        self.cityRegion = cityRegion
        self.stadiumName = stadiumName
        self.badgeSilhouette = badgeSilhouette
        self.badgePrimaryHex = badgePrimaryHex
        self.badgeSecondaryHex = badgeSecondaryHex
        self.badgeAccentHex = badgeAccentHex
        self.homeKit = homeKit
        self.awayKit = awayKit
        self.gkKit = gkKit
        self.defaultTactics = defaultTactics
        self.chantBaseMidiNote = chantBaseMidiNote
        self.roster = roster
    }
}

// MARK: - 8 Data-Driven Skill Moves

public enum SkillMoveID: String, Sendable, Codable, CaseIterable {
    case bodyFeint
    case stepover
    case ballRoll
    case dragBack
    case roulette
    case elastico
    case heelFlick
    case stopTurn
}

public enum PlantFootRelation: String, Sendable, Codable {
    case preferred
    case nonPreferred
}

public struct SkillMoveDefinition: Sendable, Codable, Equatable, Identifiable {
    public var id: SkillMoveID
    /// 8-way compass sector relative to runner heading (0 = forward, 1 = fwd-preferred, 2 = preferred side, 3 = back-preferred, 4 = back, 5 = back-nonPref, 6 = nonPref side, 7 = fwd-nonPref)
    public var gestureSector: Int
    public var nameEn: String
    public var nameFr: String
    public var nameAr: String
    public var minEntrySpeed: Float
    public var maxEntrySpeed: Float
    public var plantFoot: PlantFootRelation
    public var totalDuration: Float
    /// Move can be cleanly cancelled into locomotion/pass/shot strictly before `commitmentTime`
    public var commitmentTime: Float
    /// Exact timestamps (seconds from skill start) where discrete foot-to-ball touch impulses fire
    public var contactTimestamps: [Float]
    /// Lateral touch offsets in meters (+ toward preferred side, mirrored automatically for left-footed athletes)
    public var touchLateralOffsets: [Float]
    /// Exit angle in degrees (+ toward preferred-foot cut, mirrored automatically by preferred foot)
    public var exitAngleDeg: Float
    public var exitBallSpeed: Float
    public var staminaCost: Float
    public var recoveryDuration: Float
    /// Vulnerability window where ball exposure and lowered balance aid well-timed standing tackles (zero invulnerability frames at any timestamp)
    public var tackleWindowStart: Float
    public var tackleWindowEnd: Float
    public var requiredSkillStars: Int
    public var tutorialInstructionEn: String
    public var tutorialInstructionFr: String
    public var tutorialInstructionAr: String

    public init(
        id: SkillMoveID,
        gestureSector: Int,
        nameEn: String,
        nameFr: String,
        nameAr: String,
        minEntrySpeed: Float,
        maxEntrySpeed: Float,
        plantFoot: PlantFootRelation,
        totalDuration: Float,
        commitmentTime: Float,
        contactTimestamps: [Float],
        touchLateralOffsets: [Float],
        exitAngleDeg: Float,
        exitBallSpeed: Float,
        staminaCost: Float,
        recoveryDuration: Float,
        tackleWindowStart: Float,
        tackleWindowEnd: Float,
        requiredSkillStars: Int,
        tutorialInstructionEn: String,
        tutorialInstructionFr: String,
        tutorialInstructionAr: String
    ) {
        self.id = id
        self.gestureSector = gestureSector
        self.nameEn = nameEn
        self.nameFr = nameFr
        self.nameAr = nameAr
        self.minEntrySpeed = minEntrySpeed
        self.maxEntrySpeed = maxEntrySpeed
        self.plantFoot = plantFoot
        self.totalDuration = totalDuration
        self.commitmentTime = commitmentTime
        self.contactTimestamps = contactTimestamps
        self.touchLateralOffsets = touchLateralOffsets
        self.exitAngleDeg = exitAngleDeg
        self.exitBallSpeed = exitBallSpeed
        self.staminaCost = staminaCost
        self.recoveryDuration = recoveryDuration
        self.tackleWindowStart = tackleWindowStart
        self.tackleWindowEnd = tackleWindowEnd
        self.requiredSkillStars = requiredSkillStars
        self.tutorialInstructionEn = tutorialInstructionEn
        self.tutorialInstructionFr = tutorialInstructionFr
        self.tutorialInstructionAr = tutorialInstructionAr
    }

    /// Resolves actual plant foot after mirroring by player's preferred foot
    public func resolvedPlantFoot(for preferred: PreferredFoot) -> PreferredFoot {
        plantFoot == .preferred ? preferred : preferred.opposite
    }

    /// Resolves signed exit angle in radians in pitch XY frame (mirrored by preferred foot)
    public func resolvedExitAngleRadians(for preferred: PreferredFoot) -> Float {
        let sign = preferred.localLateralSign
        return (exitAngleDeg * .pi / 180.0) * sign
    }

    public func localizedName(for language: AppLanguage) -> String {
        switch language {
        case .english: return nameEn
        case .french: return nameFr
        case .arabic: return nameAr
        }
    }

    public func localizedTutorial(for language: AppLanguage) -> String {
        switch language {
        case .english: return tutorialInstructionEn
        case .french: return tutorialInstructionFr
        case .arabic: return tutorialInstructionAr
        }
    }
}

// MARK: - AI Difficulty Levels (Exact Brief Table)

public enum AIDifficulty: String, Sendable, Codable, CaseIterable {
    case academy = "Academy"
    case club = "Club"
    case pro = "Pro"
    case elite = "Elite"
    case master = "Master"

    /// Perception delay in milliseconds from brief specification
    public var observationDelayMs: Int {
        switch self {
        case .academy: return 550
        case .club:    return 400
        case .pro:     return 285
        case .elite:   return 200
        case .master:  return 150
        }
    }

    /// Fixed 60 Hz ticks corresponding to observation delay
    public var observationDelayTicks: Int {
        Int(round(Float(observationDelayMs) / (1000.0 / 60.0)))
    }

    /// Candidate options evaluated per on-ball decision from brief specification
    public var candidateOptionCount: Int {
        switch self {
        case .academy: return 2
        case .club:    return 4
        case .pro:     return 6
        case .elite:   return 9
        case .master:  return 12
        }
    }
}

// MARK: - Resource Loader (Bundle.main + Repo Root Resolution)

public enum VeloraDataRepository {
    public static func locateResourceURL(name: String, ext: String) -> URL? {
        if let bundleURL = Bundle.main.url(forResource: name, withExtension: ext) {
            return bundleURL
        }
        if let subBundleURL = Bundle.main.url(forResource: name, withExtension: ext, subdirectory: "Data") {
            return subBundleURL
        }
        let fm = FileManager.default
        let cwdCandidate = URL(fileURLWithPath: fm.currentDirectoryPath)
            .appendingPathComponent("Resources")
            .appendingPathComponent("Data")
            .appendingPathComponent("\(name).\(ext)")
        if fm.fileExists(atPath: cwdCandidate.path) {
            return cwdCandidate
        }

        // Walk up from #filePath (Sources/VeloraCore/VeloraModels.swift -> repo root)
        let sourceURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources")
            .appendingPathComponent("Data")
            .appendingPathComponent("\(name).\(ext)")
        if fm.fileExists(atPath: sourceURL.path) {
            return sourceURL
        }
        return nil
    }

    public static func loadSkillMoves() throws -> [SkillMoveDefinition] {
        guard let url = locateResourceURL(name: "skill_moves", ext: "json") else {
            throw NSError(domain: "VeloraDataRepository", code: 404, userInfo: [NSLocalizedDescriptionKey: "Missing skill_moves.json"])
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([SkillMoveDefinition].self, from: data)
    }

    public static func loadClubs() throws -> [ClubDefinition] {
        guard let url = locateResourceURL(name: "clubs_and_rosters", ext: "json") else {
            throw NSError(domain: "VeloraDataRepository", code: 404, userInfo: [NSLocalizedDescriptionKey: "Missing clubs_and_rosters.json"])
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode([ClubDefinition].self, from: data)
    }

    public static func loadLocalization() throws -> LocalizationCatalog {
        guard let url = locateResourceURL(name: "localization", ext: "json") else {
            throw NSError(domain: "VeloraDataRepository", code: 404, userInfo: [NSLocalizedDescriptionKey: "Missing localization.json"])
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(LocalizationCatalog.self, from: data)
    }
}
