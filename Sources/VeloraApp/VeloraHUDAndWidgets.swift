#if canImport(UIKit)
import UIKit
#if canImport(VeloraCore)
import VeloraCore
#endif

// MARK: - Velora Editorial Brand Palette & Typography

public enum VeloraTheme {
    public static let midnightDeep   = VeloraBadgeRenderer.uiColor("#0A1122")
    public static let midnightPanel  = VeloraBadgeRenderer.uiColor("#101B33", alpha: 0.90)
    public static let warmIvory      = VeloraBadgeRenderer.uiColor("#F4EFE6")
    public static let mutedIvory     = VeloraBadgeRenderer.uiColor("#C5BFA8")
    public static let burnishedCopper = VeloraBadgeRenderer.uiColor("#C87544")
    public static let brightCopper   = VeloraBadgeRenderer.uiColor("#E59663")
    public static let pitchLineHair  = VeloraBadgeRenderer.uiColor("#F4EFE6", alpha: 0.22)
    public static let highContrastBg = UIColor(red: 0.02, green: 0.03, blue: 0.06, alpha: 0.96)

    public static func condensedScoreFont(size: CGFloat) -> UIFont {
        let base = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .heavy)
        if let desc = base.fontDescriptor.withDesign(.default) {
            return UIFont(descriptor: desc, size: size)
        }
        return base
    }

    public static func titleFont(size: CGFloat, weight: UIFont.Weight = .bold) -> UIFont {
        UIFont.systemFont(ofSize: size, weight: weight)
    }

    public static func applyRTLIfNeeded(to rootView: UIView, language: AppLanguage) {
        let attr: UISemanticContentAttribute = language.isRightToLeft ? .forceRightToLeft : .forceLeftToRight
        applySemanticAttributeRecursively(view: rootView, attr: attr)
    }

    private static func applySemanticAttributeRecursively(view: UIView, attr: UISemanticContentAttribute) {
        view.semanticContentAttribute = attr
        for sub in view.subviews {
            applySemanticAttributeRecursively(view: sub, attr: attr)
        }
    }

    public static func makePrimaryCopperButton(title: String) -> UIButton {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(midnightDeep, for: .normal)
        btn.titleLabel?.font = titleFont(size: 16, weight: .heavy)
        btn.backgroundColor = burnishedCopper
        btn.layer.cornerRadius = 6
        btn.layer.borderWidth = 1.0
        btn.layer.borderColor = warmIvory.withAlphaComponent(0.35).cgColor
        btn.contentEdgeInsets = UIEdgeInsets(top: 11, left: 22, bottom: 11, right: 22)
        return btn
    }

    public static func makeCompactNavButton(title: String) -> UIButton {
        let btn = UIButton(type: .system)
        btn.translatesAutoresizingMaskIntoConstraints = false
        btn.setTitle(title, for: .normal)
        btn.setTitleColor(warmIvory, for: .normal)
        btn.titleLabel?.font = titleFont(size: 13, weight: .semibold)
        btn.backgroundColor = midnightPanel
        btn.layer.cornerRadius = 5
        btn.layer.borderWidth = 1.0
        btn.layer.borderColor = pitchLineHair.cgColor
        btn.contentEdgeInsets = UIEdgeInsets(top: 8, left: 15, bottom: 8, right: 15)
        return btn
    }
}

// MARK: - Translucent Match Pitch Radar

public final class VeloraPitchRadarView: UIView {
    public var snapshot: InterpolatedRenderSnapshot? { didSet { setNeedsDisplay() } }
    public var pitch: PitchDimensions = .regulation11v11
    public var homeColor: UIColor = VeloraTheme.burnishedCopper
    public var awayColor: UIColor = VeloraTheme.warmIvory
    public var controlledIndex: Int = 0

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = VeloraTheme.midnightDeep.withAlphaComponent(0.54)
        layer.cornerRadius = 5
        layer.borderWidth = 1.0
        layer.borderColor = VeloraTheme.pitchLineHair.cgColor
        isUserInteractionEnabled = false
    }

    public required init?(coder: NSCoder) { fatalError() }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let pad: CGFloat = 5
        let inner = rect.insetBy(dx: pad, dy: pad)

        // Crisp pitch outline & halfway line
        ctx.setStrokeColor(VeloraTheme.pitchLineHair.cgColor)
        ctx.setLineWidth(1.0)
        ctx.stroke(inner)
        ctx.move(to: CGPoint(x: inner.midX, y: inner.minY))
        ctx.addLine(to: CGPoint(x: inner.midX, y: inner.maxY))
        ctx.strokePath()
        ctx.strokeEllipse(in: CGRect(x: inner.midX - 9, y: inner.midY - 9, width: 18, height: 18))

        guard let snap = snapshot else { return }
        let hl = max(1.0, CGFloat(pitch.halfLength))
        let hw = max(1.0, CGFloat(pitch.halfWidth))

        func mapPt(_ v: Vec3) -> CGPoint {
            let nx = (CGFloat(v.x) / hl) * 0.5 + 0.5
            let ny = 0.5 - (CGFloat(v.y) / hw) * 0.5
            return CGPoint(
                x: inner.minX + min(1, max(0, nx)) * inner.width,
                y: inner.minY + min(1, max(0, ny)) * inner.height
            )
        }

        for a in snap.athletes {
            let pt = mapPt(a.position)
            let col = (a.teamIndex == 0) ? homeColor : awayColor
            let r: CGFloat = (a.index == controlledIndex) ? 3.8 : 2.7
            ctx.setFillColor(col.cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            if a.index == controlledIndex {
                ctx.setStrokeColor(UIColor.white.cgColor)
                ctx.setLineWidth(1.1)
                ctx.strokeEllipse(in: CGRect(x: pt.x - 5.0, y: pt.y - 5.0, width: 10.0, height: 10.0))
            }
        }

        let bPt = mapPt(snap.ballPosition)
        ctx.setFillColor(UIColor.yellow.cgColor)
        ctx.fillEllipse(in: CGRect(x: bPt.x - 2.6, y: bPt.y - 2.6, width: 5.2, height: 5.2))
    }
}

// MARK: - Live Interactive Formation Preview (Squad & Tactics Screen)

public final class VeloraFormationPreviewView: UIView {
    public var tactics: TacticalProfile = TacticalProfile() { didSet { setNeedsDisplay() } }
    public var starters: [PlayerDefinition] = [] { didSet { setNeedsDisplay() } }
    public var kitColor: UIColor = VeloraTheme.burnishedCopper { didSet { setNeedsDisplay() } }

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.07, green: 0.21, blue: 0.11, alpha: 0.92)
        layer.cornerRadius = 8
        layer.borderWidth = 1.2
        layer.borderColor = VeloraTheme.pitchLineHair.cgColor
    }

    public required init?(coder: NSCoder) { fatalError() }

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let inner = rect.insetBy(dx: 10, dy: 10)

        // Mowed stripes & pitch markings
        for i in 0..<8 where i % 2 == 0 {
            let sw = inner.width / 8.0
            ctx.setFillColor(UIColor.white.withAlphaComponent(0.035).cgColor)
            ctx.fill(CGRect(x: inner.minX + CGFloat(i) * sw, y: inner.minY, width: sw, height: inner.height))
        }
        ctx.setStrokeColor(VeloraTheme.warmIvory.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1.2)
        ctx.stroke(inner)
        ctx.move(to: CGPoint(x: inner.midX, y: inner.minY))
        ctx.addLine(to: CGPoint(x: inner.midX, y: inner.maxY))
        ctx.strokePath()
        ctx.strokeEllipse(in: CGRect(x: inner.midX - 22, y: inner.midY - 22, width: 44, height: 44))

        // Defensive Line Height dashed copper indicator!
        let lineNormX = CGFloat(0.22 + tactics.lineHeight * 0.34)
        let lineX = inner.minX + lineNormX * inner.width
        ctx.saveGState()
        ctx.setStrokeColor(VeloraTheme.burnishedCopper.withAlphaComponent(0.8).cgColor)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.setLineWidth(1.5)
        ctx.move(to: CGPoint(x: lineX, y: inner.minY + 4))
        ctx.addLine(to: CGPoint(x: lineX, y: inner.maxY - 4))
        ctx.strokePath()
        ctx.restoreGState()

        let anchors = tactics.formation.anchors
        let numAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.monospacedDigitSystemFont(ofSize: 10, weight: .bold),
            .foregroundColor: VeloraTheme.warmIvory
        ]
        let nameAttrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 9, weight: .semibold),
            .foregroundColor: VeloraTheme.warmIvory
        ]

        for slot in 0..<anchors.count {
            let anc = anchors[slot]
            let lineShift = (slot == 0) ? 0 : (tactics.lineHeight - 0.5) * 0.26
            let widthScale = (slot == 0) ? 1.0 : (0.65 + 0.38 * tactics.attackingWidth)
            let nx = CGFloat(MathUtil.clamp((anc.xNorm + lineShift) * 0.5 + 0.5, 0.05, 0.93))
            let ny = CGFloat(MathUtil.clamp(0.5 - (anc.yNorm * widthScale) * 0.46, 0.08, 0.92))
            let pt = CGPoint(x: inner.minX + nx * inner.width, y: inner.minY + ny * inner.height)

            // Tempo forward arrow vector on outfielders
            if slot > 0 && tactics.buildupTempo > 0.35 {
                let arrowLen = CGFloat(8 + tactics.buildupTempo * 14)
                ctx.setStrokeColor(VeloraTheme.brightCopper.withAlphaComponent(0.65).cgColor)
                ctx.setLineWidth(1.4)
                ctx.move(to: pt)
                ctx.addLine(to: CGPoint(x: pt.x + arrowLen, y: pt.y))
                ctx.strokePath()
            }

            let r: CGFloat = 11.0
            ctx.setFillColor((slot == 0 ? VeloraTheme.midnightDeep : kitColor).cgColor)
            ctx.fillEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))
            ctx.setStrokeColor(VeloraTheme.warmIvory.cgColor)
            ctx.setLineWidth(1.4)
            ctx.strokeEllipse(in: CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2))

            let player = slot < starters.count ? starters[slot] : nil
            let shirtText = "\(player?.shirtNumber ?? (slot + 1))"
            let sSize = (shirtText as NSString).size(withAttributes: numAttrs)
            (shirtText as NSString).draw(at: CGPoint(x: pt.x - sSize.width * 0.5, y: pt.y - sSize.height * 0.5), withAttributes: numAttrs)

            if let pName = player?.familyName {
                let nSize = (pName as NSString).size(withAttributes: nameAttrs)
                (pName as NSString).draw(at: CGPoint(x: pt.x - nSize.width * 0.5, y: pt.y + r + 1), withAttributes: nameAttrs)
            }
        }
    }
}

// MARK: - Sparse Safe-Area Broadcast Match HUD

public final class VeloraMatchHUDView: UIView {
    public let scoreBugContainer = UIView()
    public let homeCodeLabel = UILabel()
    public let awayCodeLabel = UILabel()
    public let scoreNumeralsLabel = UILabel()
    public let clockLabel = UILabel()
    public let homeKitSwatch = UIView()
    public let awayKitSwatch = UIView()

    public let advantageBanner = UILabel()
    public let eventToastBanner = UILabel()
    public let drillInstructionBanner = UILabel()

    public let playerNameLabel = UILabel()
    public let staminaFillBar = UIView()
    private var staminaWidthConstraint: NSLayoutConstraint!

    public let radarView = VeloraPitchRadarView()
    public let pauseButton = VeloraTheme.makeCompactNavButton(title: "II")
    public let instantResetButton = VeloraTheme.makeCompactNavButton(title: "INSTANT RESET")
    public let slowMoDebugButton = VeloraTheme.makeCompactNavButton(title: "SLOW-MO 1.0x")

    public override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = true
        buildLayout()
    }

    public required init?(coder: NSCoder) { fatalError() }

    // Pass touches outside HUD buttons down to VeloraTouchControlsView!
    public override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        for btn in [pauseButton, instantResetButton, slowMoDebugButton] where !btn.isHidden {
            if btn.frame.insetBy(dx: -8, dy: -8).contains(point) {
                return true
            }
        }
        return false
    }

    private func buildLayout() {
        scoreBugContainer.translatesAutoresizingMaskIntoConstraints = false
        scoreBugContainer.backgroundColor = VeloraTheme.midnightDeep.withAlphaComponent(0.84)
        scoreBugContainer.layer.cornerRadius = 5
        scoreBugContainer.layer.borderWidth = 1.0
        scoreBugContainer.layer.borderColor = VeloraTheme.pitchLineHair.cgColor
        addSubview(scoreBugContainer)

        for sw in [homeKitSwatch, awayKitSwatch] {
            sw.translatesAutoresizingMaskIntoConstraints = false
            sw.layer.cornerRadius = 1.5
            scoreBugContainer.addSubview(sw)
        }

        for lbl in [homeCodeLabel, awayCodeLabel, scoreNumeralsLabel, clockLabel] {
            lbl.translatesAutoresizingMaskIntoConstraints = false
            lbl.textColor = VeloraTheme.warmIvory
            scoreBugContainer.addSubview(lbl)
        }
        homeCodeLabel.font = VeloraTheme.titleFont(size: 13, weight: .bold)
        awayCodeLabel.font = VeloraTheme.titleFont(size: 13, weight: .bold)
        scoreNumeralsLabel.font = VeloraTheme.condensedScoreFont(size: 17)
        scoreNumeralsLabel.textColor = VeloraTheme.brightCopper
        clockLabel.font = VeloraTheme.condensedScoreFont(size: 13)
        clockLabel.textColor = VeloraTheme.mutedIvory

        advantageBanner.translatesAutoresizingMaskIntoConstraints = false
        advantageBanner.backgroundColor = VeloraTheme.burnishedCopper
        advantageBanner.textColor = VeloraTheme.midnightDeep
        advantageBanner.font = VeloraTheme.titleFont(size: 11, weight: .heavy)
        advantageBanner.textAlignment = .center
        advantageBanner.layer.cornerRadius = 4
        advantageBanner.clipsToBounds = true
        advantageBanner.isHidden = true
        addSubview(advantageBanner)

        eventToastBanner.translatesAutoresizingMaskIntoConstraints = false
        eventToastBanner.backgroundColor = VeloraTheme.midnightPanel
        eventToastBanner.textColor = VeloraTheme.warmIvory
        eventToastBanner.font = VeloraTheme.titleFont(size: 16, weight: .heavy)
        eventToastBanner.textAlignment = .center
        eventToastBanner.layer.cornerRadius = 6
        eventToastBanner.layer.borderWidth = 1.2
        eventToastBanner.layer.borderColor = VeloraTheme.burnishedCopper.cgColor
        eventToastBanner.clipsToBounds = true
        eventToastBanner.alpha = 0
        addSubview(eventToastBanner)

        drillInstructionBanner.translatesAutoresizingMaskIntoConstraints = false
        drillInstructionBanner.backgroundColor = VeloraTheme.midnightDeep.withAlphaComponent(0.78)
        drillInstructionBanner.textColor = VeloraTheme.warmIvory
        drillInstructionBanner.font = VeloraTheme.titleFont(size: 12.5, weight: .medium)
        drillInstructionBanner.textAlignment = .center
        drillInstructionBanner.numberOfLines = 2
        drillInstructionBanner.layer.cornerRadius = 5
        drillInstructionBanner.clipsToBounds = true
        drillInstructionBanner.isHidden = true
        addSubview(drillInstructionBanner)

        radarView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(radarView)

        let staminaTrack = UIView()
        staminaTrack.translatesAutoresizingMaskIntoConstraints = false
        staminaTrack.backgroundColor = UIColor.white.withAlphaComponent(0.18)
        staminaTrack.layer.cornerRadius = 2.5
        addSubview(staminaTrack)

        staminaFillBar.translatesAutoresizingMaskIntoConstraints = false
        staminaFillBar.backgroundColor = VeloraTheme.burnishedCopper
        staminaFillBar.layer.cornerRadius = 2.5
        staminaTrack.addSubview(staminaFillBar)

        playerNameLabel.translatesAutoresizingMaskIntoConstraints = false
        playerNameLabel.font = VeloraTheme.titleFont(size: 11.5, weight: .bold)
        playerNameLabel.textColor = VeloraTheme.warmIvory
        addSubview(playerNameLabel)

        addSubview(pauseButton)
        addSubview(instantResetButton)
        addSubview(slowMoDebugButton)

        let safe = safeAreaLayoutGuide
        staminaWidthConstraint = staminaFillBar.widthAnchor.constraint(equalToConstant: 84)

        NSLayoutConstraint.activate([
            scoreBugContainer.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            scoreBugContainer.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14),
            scoreBugContainer.heightAnchor.constraint(equalToConstant: 32),

            homeKitSwatch.leadingAnchor.constraint(equalTo: scoreBugContainer.leadingAnchor, constant: 8),
            homeKitSwatch.centerYAnchor.constraint(equalTo: scoreBugContainer.centerYAnchor),
            homeKitSwatch.widthAnchor.constraint(equalToConstant: 4),
            homeKitSwatch.heightAnchor.constraint(equalToConstant: 16),

            homeCodeLabel.leadingAnchor.constraint(equalTo: homeKitSwatch.trailingAnchor, constant: 6),
            homeCodeLabel.centerYAnchor.constraint(equalTo: scoreBugContainer.centerYAnchor),

            scoreNumeralsLabel.leadingAnchor.constraint(equalTo: homeCodeLabel.trailingAnchor, constant: 10),
            scoreNumeralsLabel.centerYAnchor.constraint(equalTo: scoreBugContainer.centerYAnchor),

            awayCodeLabel.leadingAnchor.constraint(equalTo: scoreNumeralsLabel.trailingAnchor, constant: 10),
            awayCodeLabel.centerYAnchor.constraint(equalTo: scoreBugContainer.centerYAnchor),

            awayKitSwatch.leadingAnchor.constraint(equalTo: awayCodeLabel.trailingAnchor, constant: 6),
            awayKitSwatch.centerYAnchor.constraint(equalTo: scoreBugContainer.centerYAnchor),
            awayKitSwatch.widthAnchor.constraint(equalToConstant: 4),
            awayKitSwatch.heightAnchor.constraint(equalToConstant: 16),

            clockLabel.leadingAnchor.constraint(equalTo: awayKitSwatch.trailingAnchor, constant: 12),
            clockLabel.trailingAnchor.constraint(equalTo: scoreBugContainer.trailingAnchor, constant: -10),
            clockLabel.centerYAnchor.constraint(equalTo: scoreBugContainer.centerYAnchor),

            advantageBanner.topAnchor.constraint(equalTo: scoreBugContainer.bottomAnchor, constant: 6),
            advantageBanner.leadingAnchor.constraint(equalTo: scoreBugContainer.leadingAnchor),
            advantageBanner.widthAnchor.constraint(equalToConstant: 112),
            advantageBanner.heightAnchor.constraint(equalToConstant: 20),

            pauseButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            pauseButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14),

            slowMoDebugButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            slowMoDebugButton.trailingAnchor.constraint(equalTo: pauseButton.leadingAnchor, constant: -8),

            instantResetButton.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            instantResetButton.trailingAnchor.constraint(equalTo: slowMoDebugButton.leadingAnchor, constant: -8),

            drillInstructionBanner.topAnchor.constraint(equalTo: safe.topAnchor, constant: 48),
            drillInstructionBanner.centerXAnchor.constraint(equalTo: centerXAnchor),
            drillInstructionBanner.widthAnchor.constraint(lessThanOrEqualToConstant: 460),

            eventToastBanner.topAnchor.constraint(equalTo: safe.topAnchor, constant: 54),
            eventToastBanner.centerXAnchor.constraint(equalTo: centerXAnchor),
            eventToastBanner.widthAnchor.constraint(greaterThanOrEqualToConstant: 190),
            eventToastBanner.heightAnchor.constraint(equalToConstant: 36),

            radarView.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
            radarView.centerXAnchor.constraint(equalTo: centerXAnchor),
            radarView.widthAnchor.constraint(equalToConstant: 132),
            radarView.heightAnchor.constraint(equalToConstant: 84),

            staminaTrack.bottomAnchor.constraint(equalTo: radarView.topAnchor, constant: -6),
            staminaTrack.centerXAnchor.constraint(equalTo: centerXAnchor),
            staminaTrack.widthAnchor.constraint(equalToConstant: 84),
            staminaTrack.heightAnchor.constraint(equalToConstant: 5),

            staminaFillBar.leadingAnchor.constraint(equalTo: staminaTrack.leadingAnchor),
            staminaFillBar.topAnchor.constraint(equalTo: staminaTrack.topAnchor),
            staminaFillBar.bottomAnchor.constraint(equalTo: staminaTrack.bottomAnchor),
            staminaWidthConstraint,

            playerNameLabel.bottomAnchor.constraint(equalTo: staminaTrack.topAnchor, constant: -3),
            playerNameLabel.centerXAnchor.constraint(equalTo: centerXAnchor)
        ])
    }

    public func refresh(
        engine: MatchEngine,
        snapshot: InterpolatedRenderSnapshot,
        kits: (homeOutfield: ClubKit, awayOutfield: ClubKit, homeGK: ClubKit, awayGK: ClubKit),
        localization: LocalizationCatalog,
        language: AppLanguage,
        highContrast: Bool
    ) {
        scoreBugContainer.backgroundColor = highContrast ? VeloraTheme.highContrastBg : VeloraTheme.midnightDeep.withAlphaComponent(0.84)
        homeCodeLabel.text = engine.homeClub.code
        awayCodeLabel.text = engine.awayClub.code
        homeKitSwatch.backgroundColor = VeloraBadgeRenderer.uiColor(kits.homeOutfield.shirtPrimaryHex)
        awayKitSwatch.backgroundColor = VeloraBadgeRenderer.uiColor(kits.awayOutfield.shirtPrimaryHex)

        if let so = engine.shootout {
            scoreNumeralsLabel.text = "\(engine.stats[0].goals)(\(so.homeScored)) - (\(so.awayScored))\(engine.stats[1].goals)"
            clockLabel.text = localization.text("hud.penalties", language: language)
        } else {
            scoreNumeralsLabel.text = "\(engine.stats[0].goals) - \(engine.stats[1].goals)"
            if engine.mode == .fullMatch11v11 {
                let min = engine.displayMatchMinute
                let inStoppage = (engine.halfNumber == 1 && min >= 45) || (engine.halfNumber == 2 && min >= 90)
                clockLabel.text = inStoppage ? "\(engine.halfNumber == 1 ? 45 : 90)+\(max(1, Int(engine.addedStoppageSeconds / 2)))'" : String(format: "%02d'", min)
            } else {
                clockLabel.text = String(format: "%.1fs", engine.drillState.elapsedSeconds)
            }
        }

        let isTrainingOrDrill = (engine.mode != .fullMatch11v11)
        instantResetButton.isHidden = !isTrainingOrDrill
        slowMoDebugButton.isHidden = !isTrainingOrDrill
        instantResetButton.setTitle(localization.text("hud.reset", language: language), for: .normal)

        advantageBanner.text = " \(localization.text("hud.advantage", language: language)) "
        advantageBanner.isHidden = (engine.activeAdvantage == nil)

        let cursorIdx = engine.controlledAthleteIndex[0]
        if snapshot.athletes.indices.contains(cursorIdx) {
            let p = snapshot.athletes[cursorIdx]
            playerNameLabel.text = "\(p.definition.shirtNumber) • \(p.definition.displayShortName)"
            staminaWidthConstraint.constant = 84.0 * CGFloat(MathUtil.clamp(p.stamina, 0.1, 1.0))
            staminaFillBar.backgroundColor = p.stamina < 0.35 ? UIColor.systemRed : VeloraTheme.burnishedCopper
        }

        radarView.pitch = engine.pitch
        radarView.homeColor = VeloraBadgeRenderer.uiColor(kits.homeOutfield.shirtPrimaryHex)
        radarView.awayColor = VeloraBadgeRenderer.uiColor(kits.awayOutfield.shirtPrimaryHex)
        radarView.controlledIndex = cursorIdx
        radarView.snapshot = snapshot
    }

    public func flashBroadcastToast(_ message: String) {
        eventToastBanner.text = "  \(message)  "
        UIView.animate(withDuration: 0.18, animations: {
            self.eventToastBanner.alpha = 1.0
        }) { _ in
            UIView.animate(withDuration: 0.35, delay: 1.6, options: [], animations: {
                self.eventToastBanner.alpha = 0.0
            }, completion: nil)
        }
    }
}
#endif
