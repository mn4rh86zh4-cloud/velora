#if canImport(UIKit)
import UIKit
#if canImport(VeloraCore)
import VeloraCore
#endif

/// Bespoke multi-touch mobile football controller with floating left stick, right thumb arc,
/// 8-directional gesture skill pad, left-handed mirror layout, and possession-flip active touch protection.
public final class VeloraTouchControlsView: UIView {
    public enum ArcSlotID: Int, CaseIterable {
        case primarySprintOrContain = 0
        case lowerPassOrTackle = 1
        case middleThroughOrSlide = 2
        case upperShootOrSwitch = 3
    }

    public var settings: VeloraUserSettings = .default {
        didSet { alpha = CGFloat(settings.controlOpacity); setNeedsDisplay() }
    }
    public var localization: LocalizationCatalog?
    public var isAttackingContext: Bool = true {
        didSet {
            if oldValue != isAttackingContext {
                touchGuard.notifyPossessionContext(isAttackingContext ? .attacking : .defending)
                setNeedsDisplay()
            }
        }
    }
    public var onTouchTimestampRecorded: ((CFTimeInterval) -> Void)?

    // Live Analog & Discrete State
    private var touchGuard = PossessionTouchGuard(initialContext: .attacking)
    private var stickTouch: UITouch?
    private var stickOrigin: CGPoint = .zero
    private var stickCurrent: CGPoint = .zero
    private let stickMaxRadius: CGFloat = 58.0

    private struct TrackedArcTouch {
        var slot: ArcSlotID
        var touchID: Int
        var startPoint: CGPoint
        var currentPoint: CGPoint
        var startTimestamp: CFTimeInterval
    }

    private var activeArcTouches: [ObjectIdentifier: TrackedArcTouch] = [:]
    private var queuedTriggers: [PlayerActionTrigger] = []
    private var nextTouchSerial: Int = 1

    public override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isMultipleTouchEnabled = true
    }

    public required init?(coder: NSCoder) {
        fatalError("Programmatic layout only")
    }

    /// Consumes accumulated discrete action triggers and returns current frame `PlayerInputState` for 60 Hz engine.
    public func pollCurrentInputState() -> PlayerInputState {
        var rawStick = Vec2.zero
        if stickTouch != nil {
            let dx = Float(stickCurrent.x - stickOrigin.x) / Float(stickMaxRadius)
            // Screen +Y is down; pitch +Y is up/left sideline -> invert screen Y!
            let dy = -Float(stickCurrent.y - stickOrigin.y) / Float(stickMaxRadius)
            rawStick = Vec2(dx, dy).clamped(maxLength: 1.0)
        }
        let filteredStick = PlayerInputState.applyDeadZone(rawStick: rawStick, deadZone: settings.stickDeadZone)

        var holdingPrimary = false
        for tracked in activeArcTouches.values where tracked.slot == .primarySprintOrContain {
            holdingPrimary = true
        }

        let actions = queuedTriggers
        queuedTriggers.removeAll(keepingCapacity: true)

        return PlayerInputState(
            moveStick: filteredStick,
            isSprinting: isAttackingContext && holdingPrimary,
            isContaining: !isAttackingContext && holdingPrimary,
            isShielding: isAttackingContext && !holdingPrimary && filteredStick.length > 0.12 && filteredStick.length < 0.42,
            triggeredActions: actions
        )
    }

    // MARK: - Ergonomic Right/Left Thumb Arc Geometry

    private func arcButtonCenters() -> [ArcSlotID: (center: CGPoint, radius: CGFloat)] {
        let safe = safeAreaInsets
        let isLeftHand = settings.leftHandedControls
        let anchorX: CGFloat = isLeftHand ? (safe.left + 98) : (bounds.width - safe.right - 98)
        let anchorY: CGFloat = bounds.height - safe.bottom - 86
        let dirSign: CGFloat = isLeftHand ? 1.0 : -1.0 // Arc curves inward toward thumb sweep!

        return [
            .primarySprintOrContain: (CGPoint(x: anchorX, y: anchorY), 41),
            .lowerPassOrTackle:      (CGPoint(x: anchorX + dirSign * 92, y: anchorY + 10), 33),
            .middleThroughOrSlide:   (CGPoint(x: anchorX + dirSign * 74, y: anchorY - 68), 33),
            .upperShootOrSwitch:     (CGPoint(x: anchorX + dirSign * 6,  y: anchorY - 102), 35)
        ]
    }

    private func isStickZone(_ point: CGPoint) -> Bool {
        if settings.leftHandedControls {
            return point.x > bounds.width * 0.48
        } else {
            return point.x < bounds.width * 0.52
        }
    }

    private func hitTestArcSlot(_ point: CGPoint) -> ArcSlotID? {
        let centers = arcButtonCenters()
        for (slot, geo) in centers {
            let d = hypot(point.x - geo.center.x, point.y - geo.center.y)
            if d <= geo.radius + 14 {
                return slot
            }
        }
        return nil
    }

    // MARK: - Multi-Touch Event Handling & Gesture Decoding

    public override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            onTouchTimestampRecorded?(touch.timestamp)
            let pt = touch.location(in: self)

            if let slot = hitTestArcSlot(pt) {
                let serial = nextTouchSerial
                nextTouchSerial += 1
                touchGuard.beginActionTouch(touchID: serial)
                activeArcTouches[ObjectIdentifier(touch)] = TrackedArcTouch(
                    slot: slot,
                    touchID: serial,
                    startPoint: pt,
                    currentPoint: pt,
                    startTimestamp: touch.timestamp
                )
                setNeedsDisplay()
            } else if stickTouch == nil && isStickZone(pt) {
                stickTouch = touch
                stickOrigin = pt
                stickCurrent = pt
                setNeedsDisplay()
            }
        }
    }

    public override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let pt = touch.location(in: self)
            if touch == stickTouch {
                let dx = pt.x - stickOrigin.x
                let dy = pt.y - stickOrigin.y
                let dist = hypot(dx, dy)
                if dist > stickMaxRadius {
                    stickCurrent = CGPoint(x: stickOrigin.x + (dx / dist) * stickMaxRadius, y: stickOrigin.y + (dy / dist) * stickMaxRadius)
                } else {
                    stickCurrent = pt
                }
                setNeedsDisplay()
            } else if var tracked = activeArcTouches[ObjectIdentifier(touch)] {
                tracked.currentPoint = pt
                activeArcTouches[ObjectIdentifier(touch)] = tracked
                setNeedsDisplay()
            }
        }
    }

    public override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            if touch == stickTouch {
                stickTouch = nil
                stickCurrent = stickOrigin
                setNeedsDisplay()
            } else if let tracked = activeArcTouches.removeValue(forKey: ObjectIdentifier(touch)) {
                decodeArcReleaseGesture(tracked: tracked, endTimestamp: touch.timestamp)
                touchGuard.endActionTouch(touchID: tracked.touchID)
                setNeedsDisplay()
            }
        }
    }

    public override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        touchesEnded(touches, with: event)
    }

    private func decodeArcReleaseGesture(tracked: TrackedArcTouch, endTimestamp: CFTimeInterval) {
        // Active Touch Preservation Guard: never misfire discrete action if possession flipped mid-hold!
        guard touchGuard.canFireDiscreteActionOnReleaseOrHold(touchID: tracked.touchID) else {
            return
        }

        let holdSec = Float(max(0.02, endTimestamp - tracked.startTimestamp))
        let charge = MathUtil.clamp((holdSec - 0.06) / 0.52, 0.16, 1.0)
        let dx = Float(tracked.currentPoint.x - tracked.startPoint.x)
        let dy = Float(tracked.currentPoint.y - tracked.startPoint.y) // negative = swipe UP!
        let swipeDist = hypot(dx, dy)
        let swipedUp = (dy < -24.0) && (abs(dy) > abs(dx) * 0.75)

        if isAttackingContext {
            switch tracked.slot {
            case .primarySprintOrContain:
                // 8-Directional Skill Pad Gesture when swiped >= 24 pt on Sprint/Skill hub!
                if swipeDist >= 24.0 {
                    let pitchVec = Vec2(dx, -dy)
                    let angle = atan2(pitchVec.y, pitchVec.x) // [-pi, pi]
                    // Quantize into 8 compass sectors (0..7)
                    let normalized = fmod((angle / (2.0 * .pi)) + 1.0, 1.0)
                    let sector = Int(round(normalized * 8.0)) & 7
                    queuedTriggers.append(.skillMove(gestureSector: sector))
                }
            case .lowerPassOrTackle:
                if swipeDist > 42.0 && dy > 26.0 {
                    // Swipe down cancels uncommitted skill/buffered action!
                    queuedTriggers.append(.cancelAction)
                } else {
                    queuedTriggers.append(.pass(charge: charge, lofted: swipedUp))
                }
            case .middleThroughOrSlide:
                queuedTriggers.append(.throughBall(charge: charge, lofted: swipedUp))
            case .upperShootOrSwitch:
                // Curve swipe sideways along arc = Finesse curler; Flick Up = Chip shot!
                let isChip = swipedUp && swipeDist >= 26.0
                let finesseCurve: Float = (!isChip && abs(dx) >= 18.0) ? MathUtil.clamp(dx / 44.0, -1.0, 1.0) : 0.0
                queuedTriggers.append(.shoot(charge: charge, finesseCurve: finesseCurve, chip: isChip))
            }
        } else {
            switch tracked.slot {
            case .primarySprintOrContain:
                break // Continuous contain handled in pollCurrentInputState()
            case .lowerPassOrTackle:
                queuedTriggers.append(.standingTackle)
            case .middleThroughOrSlide:
                queuedTriggers.append(.slideTackle)
            case .upperShootOrSwitch:
                let dirHint: Vec2? = (swipeDist >= 20.0) ? Vec2(dx, -dy).normalized : nil
                queuedTriggers.append(.switchDefender(directionHint: dirHint))
            }
        }
    }

    // MARK: - Crisp Midnight-Blue / Warm-Ivory / Burnished-Copper Vector Rendering

    public override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let midnight = VeloraBadgeRenderer.uiColor("#0A1122", alpha: 0.76)
        let ivory    = VeloraBadgeRenderer.uiColor("#F4EFE6", alpha: 0.92)
        let copper   = VeloraBadgeRenderer.uiColor("#C87544", alpha: 0.95)
        let lang     = settings.language

        // 1. Floating Left Stick (visible at default rest hint or active thumb origin)
        let defaultStickCenter = CGPoint(
            x: settings.leftHandedControls ? (bounds.width - safeAreaInsets.right - 118) : (safeAreaInsets.left + 118),
            y: bounds.height - safeAreaInsets.bottom - 96
        )
        let ringCenter = (stickTouch != nil) ? stickOrigin : defaultStickCenter
        let knobCenter = (stickTouch != nil) ? stickCurrent : defaultStickCenter

        ctx.setFillColor(midnight.withAlphaComponent(0.45).cgColor)
        ctx.fillEllipse(in: CGRect(x: ringCenter.x - stickMaxRadius, y: ringCenter.y - stickMaxRadius, width: stickMaxRadius * 2, height: stickMaxRadius * 2))
        ctx.setStrokeColor(ivory.withAlphaComponent(0.38).cgColor)
        ctx.setLineWidth(1.8)
        ctx.strokeEllipse(in: CGRect(x: ringCenter.x - stickMaxRadius, y: ringCenter.y - stickMaxRadius, width: stickMaxRadius * 2, height: stickMaxRadius * 2))

        // Dead-zone inner ring visualization
        let dzRadius = stickMaxRadius * CGFloat(settings.stickDeadZone)
        ctx.setStrokeColor(copper.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: CGRect(x: ringCenter.x - dzRadius, y: ringCenter.y - dzRadius, width: dzRadius * 2, height: dzRadius * 2))

        let knobR: CGFloat = 22.0
        ctx.setFillColor((stickTouch != nil ? copper : ivory.withAlphaComponent(0.75)).cgColor)
        ctx.fillEllipse(in: CGRect(x: knobCenter.x - knobR, y: knobCenter.y - knobR, width: knobR * 2, height: knobR * 2))

        // 2. Right Thumb Arc Buttons + 8-Sector Skill Compass Notches + Charge Ring
        let centers = arcButtonCenters()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 10.5, weight: .bold),
            .foregroundColor: ivory
        ]

        for (slot, geo) in centers {
            let activeHold = activeArcTouches.values.first { $0.slot == slot }
            let isPressed = (activeHold != nil)
            let r = geo.radius * (isPressed ? 1.07 : 1.0)
            let box = CGRect(x: geo.center.x - r, y: geo.center.y - r, width: r * 2, height: r * 2)

            ctx.setFillColor((isPressed ? copper.withAlphaComponent(0.85) : midnight).cgColor)
            ctx.fillEllipse(in: box)
            ctx.setStrokeColor((slot == .upperShootOrSwitch || slot == .primarySprintOrContain ? copper : ivory.withAlphaComponent(0.65)).cgColor)
            ctx.setLineWidth(slot == .primarySprintOrContain ? 2.4 : 1.8)
            ctx.strokeEllipse(in: box)

            // Draw 8 compass ticks on Sprint/Skill hub when attacking
            if slot == .primarySprintOrContain && isAttackingContext {
                for s in 0..<8 {
                    let a = CGFloat(s) * (.pi / 4.0)
                    let p0 = CGPoint(x: geo.center.x + cos(a) * (r - 5), y: geo.center.y + sin(a) * (r - 5))
                    let p1 = CGPoint(x: geo.center.x + cos(a) * (r - 1), y: geo.center.y + sin(a) * (r - 1))
                    ctx.setStrokeColor(ivory.withAlphaComponent(0.55).cgColor)
                    ctx.setLineWidth(1.4)
                    ctx.move(to: p0); ctx.addLine(to: p1); ctx.strokePath()
                }
            }

            // Draw live charge arc while holding Pass / Through / Shoot!
            if let hold = activeHold, isAttackingContext && slot != .primarySprintOrContain {
                let elapsed = CGFloat(CACurrentMediaTime() - hold.startTimestamp)
                let frac = min(1.0, max(0.08, (elapsed - 0.04) / 0.52))
                ctx.setStrokeColor(ivory.cgColor)
                ctx.setLineWidth(3.2)
                ctx.addArc(center: geo.center, radius: r + 4, startAngle: -.pi / 2, endAngle: -.pi / 2 + frac * 2.0 * .pi, clockwise: false)
                ctx.strokePath()
            }

            let labelKey: String = {
                if isAttackingContext {
                    switch slot {
                    case .primarySprintOrContain: return "hud.sprint"
                    case .lowerPassOrTackle:      return "hud.pass"
                    case .middleThroughOrSlide:   return "hud.through"
                    case .upperShootOrSwitch:     return "hud.shoot"
                    }
                } else {
                    switch slot {
                    case .primarySprintOrContain: return "hud.contain"
                    case .lowerPassOrTackle:      return "hud.tackle"
                    case .middleThroughOrSlide:   return "hud.slide"
                    case .upperShootOrSwitch:     return "hud.switch"
                    }
                }
            }()
            let title = localization?.text(labelKey, language: lang) ?? labelKey
            let size = (title as NSString).size(withAttributes: attrs)
            (title as NSString).draw(at: CGPoint(x: geo.center.x - size.width * 0.5, y: geo.center.y - size.height * 0.5), withAttributes: attrs)
        }
    }
}
#endif
