#if canImport(UIKit) && canImport(MetalKit)
import UIKit
import MetalKit
#if canImport(VeloraCore)
import VeloraCore
#endif

// MARK: - Mid-Match Interruption Resume Snapshot

private struct PersistedMatchResumeState: Codable {
    var modeIdentifier: String
    var homeClubID: String
    var awayClubID: String
    var homeGoals: Int
    var awayGoals: Int
    var halfNumber: Int
    var elapsedSeconds: Float
    var activeCupFixtureID: String?
}

// MARK: - Two-Tap Confirmation (buy, sell, new career)

/// Costly or destructive menu actions need a second tap on the same button; the first tap re-labels it.
private final class TwoTapConfirmState {
    private var armedKey: String?
    private weak var armedButton: UIButton?
    private var armedOriginalTitle: String?

    /// Returns true when `key` is already armed (second tap), meaning the action should run.
    func arm(key: String, button: UIButton, confirmTitle: String) -> Bool {
        if armedKey == key { return true }
        if let previous = armedButton {
            previous.setTitle(armedOriginalTitle, for: .normal)
            previous.layer.borderColor = VeloraTheme.pitchLineHair.cgColor
        }
        armedKey = key
        armedButton = button
        armedOriginalTitle = button.title(for: .normal)
        button.setTitle(confirmTitle, for: .normal)
        button.layer.borderColor = VeloraTheme.brightCopper.cgColor
        return false
    }
}

// MARK: - Main Coordinator View Controller

public final class VeloraMainViewController: UIViewController {
    private let mtkView = MTKView()
    private var renderer: VeloraMetalRenderer?
    private let acoustics = VeloraAcousticDirector()
    private let persistence = VeloraPersistenceManager(store: FileDirectoryByteStore.defaultAppSupportStore)

    // Loaded Editable Data
    private var clubs: [ClubDefinition] = []
    private var skillMoves: [SkillMoveDefinition] = []
    private var localization = LocalizationCatalog(strings: [:])

    // User State
    private var settings: VeloraUserSettings = .default
    private var userSelectedClubIndex: Int = 0
    private var awaySelectedClubIndex: Int = 1
    private var cupState: KnockoutCupState?
    private var activeCupFixtureID: String?
    private var careerState: ManagerCareerState?
    private var eventProgress = EventProgressState()
    private var activeLeagueFixtureID: String?
    private var activeChallenge: MatchChallengeDefinition?
    /// The user always plays as engine side 0 (touch controls); true when their club is the fixture's away side,
    /// so cup and league scores are swapped back before they are recorded.
    private var activeFixtureUserIsAway: Bool = false

    // Live Match State
    private var matchEngine: MatchEngine?
    private var isMatchPaused: Bool = false
    private var lastObservedEventCount: Int = 0
    private var slowMoCycleIndex: Int = 0

    // UI Layers
    private let homeOverlay = UIView()
    private let monogramImageView = UIImageView()
    private let brandTitleLabel = UILabel()
    private let brandSubtitleLabel = UILabel()
    private let activeClubBadgeView = UIImageView()
    private let activeClubNameLabel = UILabel()
    private var playPrimaryButton: UIButton!
    private var cupNavButton: UIButton!
    private var squadNavButton: UIButton!
    private var trainingNavButton: UIButton!
    private var settingsNavButton: UIButton!
    private var careerNavButton: UIButton!
    private var eventsNavButton: UIButton!

    private let touchControlsView = VeloraTouchControlsView()
    private let matchHUDView = VeloraMatchHUDView()
    private var activeModalContainer: UIView?
    private var selectedOutgoingSquadSlot: Int? = nil

    public override var supportedInterfaceOrientations: UIInterfaceOrientationMask {
        .landscape
    }

    public override var prefersStatusBarHidden: Bool {
        true
    }

    public override var prefersHomeIndicatorAutoHidden: Bool {
        true
    }

    public override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = VeloraTheme.midnightDeep
        loadGameCatalogsAndSavedState()
        setupMetalSurface()
        setupGameplayTouchAndHUD()
        setupHomeScreenOverlay()
        applyLocalizationAndSettings()
        observeApplicationInterruptions()

        if persistence.didRecoverFromCorruptedSave {
            persistence.clearCorruptionFlag()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self = self else { return }
                let msg = self.txt("cup.corrupt_recovered")
                self.presentBannerNotice(msg)
            }
        }

        setvbuf(stdout, nil, _IOLBF, 0)   // line-buffered so CI sees launch/heartbeat lines immediately
        print("VELORA_LAUNCH metal=\(renderer != nil ? "ok" : "unavailable") clubs=\(clubs.count) skills=\(skillMoves.count) strings=\(localization.strings.count)")
        handleAutomationLaunchArguments()
    }

    /// QA / CI hook: `-VeloraAutoStart fullMatch|scrimmage|slice` jumps straight into a session (the simulator
    /// launch test cannot tap the Home menu) and prints heartbeat lines proving the simulation advances.
    private func handleAutomationLaunchArguments() {
        let args = ProcessInfo.processInfo.arguments
        // CI reads these log lines while the app is still running, so write each line out as soon as it is printed
        if args.contains(where: { $0.hasPrefix("-Velora") }) {
            setvbuf(stdout, nil, _IOLBF, 0)
        }
        // `-VeloraShowScreen career|transfers|events` opens a menu screen (with a demo season 3 rounds in when no
        // career is saved) so CI can screenshot it
        if let screenIndex = args.firstIndex(of: "-VeloraShowScreen"), screenIndex + 1 < args.count, clubs.count >= 2 {
            let screen = args[screenIndex + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                guard let self = self else { return }
                if self.careerState == nil && screen != "events" {
                    var demo = ManagerCareerState.start(clubID: self.clubs[0].id, clubs: self.clubs)
                    for _ in 0..<3 { demo.simulateRound() }
                    self.careerState = demo
                }
                switch screen {
                case "events": self.openEventsModal()
                case "transfers": self.openTransferMarketModal()
                default: self.openCareerHubModal()
                }
                print("VELORA_SCREEN \(screen) modal=\(self.activeModalContainer != nil)")
            }
            return
        }
        guard let flagIndex = args.firstIndex(of: "-VeloraAutoStart"), clubs.count >= 2 else { return }
        let requested = flagIndex + 1 < args.count ? args[flagIndex + 1] : "fullMatch"
        let mode: MatchMode
        switch requested {
        case "slice": mode = .trainingSlice1v1
        case "scrimmage": mode = .scrimmage3v3
        default: mode = .fullMatch11v11
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self = self else { return }
            self.startMatchSession(mode: mode, homeClub: self.clubs[0], awayClub: self.clubs[1])
            print("VELORA_AUTOSTART mode=\(mode.identifierString)")
            // CI probe: run the goal close-up and replay cameras on whoever touched the ball last
            if let camIndex = args.firstIndex(of: "-VeloraGoalCameraAt"), camIndex + 1 < args.count,
               let at = Double(args[camIndex + 1]) {
                DispatchQueue.main.asyncAfter(deadline: .now() + at) { [weak self] in
                    // Each shot held for 20 s: on CI runners the simulator's screenshot tool can take 15 s to capture
                    self?.renderer?.camera.triggerGoalCelebrationAndReplay(closeupSeconds: 20, replaySeconds: 20)
                    for delay in [0.5, 20.6] { // during the close-up, then during the replay
                        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                            guard let cam = self?.renderer?.camera else { return }
                            print(String(format: "VELORA_GOALCAM t=+%.1fs eye=(%.1f,%.1f,%.1f) mode=%@",
                                         delay, cam.eyePosition.x, cam.eyePosition.y, cam.eyePosition.z, "\(cam.mode)"))
                        }
                    }
                    // Camera trace with wall-clock time, so CI can tell which camera each screenshot caught
                    for step in 0...42 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + Double(step)) { [weak self] in
                            guard let cam = self?.renderer?.camera, let eng = self?.matchEngine else { return }
                            print(String(format: "VELORA_CAMTRACE wall=%.2f clock=%.2f mode=%@ eye=(%.1f,%.1f,%.1f)",
                                         Date().timeIntervalSince1970, eng.elapsedMatchSeconds, "\(cam.mode)",
                                         cam.eyePosition.x, cam.eyePosition.y, cam.eyePosition.z))
                        }
                    }
                }
            }
            for second in [3.0, 6.0, 9.0, 12.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + second) { [weak self] in
                    guard let engine = self?.matchEngine else { print("VELORA_HEARTBEAT no-engine"); return }
                    let b = engine.ball.position
                    print(String(format: "VELORA_HEARTBEAT t=%.0fs clock=%.1fs phase=%@ ball=(%.1f,%.1f,%.2f) score=%ld-%ld",
                                 second, engine.elapsedMatchSeconds, "\(engine.phase)", b.x, b.y, b.z,
                                 engine.stats[0].goals, engine.stats[1].goals))
                    // Frame cost the quality governor sees, and what it currently renders (simulator GPU = host Mac)
                    if let t = self?.renderer?.telemetry {
                        print(String(format: "VELORA_FRAME work=%.2fms interval=%.2fms crowd=%.2f shadows=%ld render=%ldx%ld",
                                     t.recentWorkMs, t.recentIntervalMs, t.dynamicCrowdFraction, t.dynamicShadowActiveCount,
                                     t.currentInternalWidth, t.currentInternalHeight))
                    }
                }
            }
        }
    }

    private func txt(_ key: String) -> String {
        localization.text(key, language: settings.language)
    }

    // MARK: - Initialization & Persistence

    private func loadGameCatalogsAndSavedState() {
        self.clubs = (try? VeloraDataRepository.loadClubs()) ?? []
        self.skillMoves = (try? VeloraDataRepository.loadSkillMoves()) ?? []
        self.localization = (try? VeloraDataRepository.loadLocalization()) ?? LocalizationCatalog(strings: [:])

        self.settings = persistence.loadCodable(VeloraUserSettings.self, key: "user_settings", fallback: .default)
        let savedClubs = persistence.loadCodable([ClubDefinition].self, key: "user_clubs_tactics", fallback: clubs)
        if savedClubs.count == clubs.count && !savedClubs.isEmpty {
            self.clubs = savedClubs
        }

        let defaultClubID = clubs.first?.id ?? "port_azur"
        self.cupState = persistence.loadCodable(
            KnockoutCupState.self,
            key: "knockout_cup",
            fallback: KnockoutCupState.createNew(userClubID: defaultClubID, allClubs: clubs)
        )

        // A career saved with clubs that no longer exist in the catalog is dropped rather than half-loaded
        let savedCareer = persistence.loadCodable(ManagerCareerState?.self, key: "manager_career", fallback: nil)
        let knownClubIDs = Set(clubs.map(\.id))
        if let career = savedCareer, Set(career.season.clubIDs).isSubset(of: knownClubIDs), career.squads[career.clubID] != nil {
            self.careerState = career
        }
        self.eventProgress = persistence.loadCodable(EventProgressState.self, key: "event_progress", fallback: EventProgressState())
    }

    private func saveUserSettingsAndSquads() {
        try? persistence.saveCodable(settings, key: "user_settings")
        try? persistence.saveCodable(clubs, key: "user_clubs_tactics")
        if let cup = cupState {
            try? persistence.saveCodable(cup, key: "knockout_cup")
        }
        saveCareerAndEvents()
    }

    private func setupMetalSurface() {
        mtkView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(mtkView)
        NSLayoutConstraint.activate([
            mtkView.topAnchor.constraint(equalTo: view.topAnchor),
            mtkView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            mtkView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            mtkView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        guard let firstClub = clubs.first else { return }
        if let metalRenderer = VeloraMetalRenderer(mtkView: mtkView, defaultClub: firstClub) {
            metalRenderer.settings = settings
            metalRenderer.onFrameStepCallback = { [weak self] dt in
                self?.stepActiveGameplayFrame(dt: dt)
            }
            mtkView.delegate = metalRenderer
            self.renderer = metalRenderer
        }
    }

    private func setupGameplayTouchAndHUD() {
        touchControlsView.translatesAutoresizingMaskIntoConstraints = false
        touchControlsView.isHidden = true
        touchControlsView.onTouchTimestampRecorded = { [weak self] ts in
            self?.renderer?.telemetry.recordTouchTimestamp(ts)
        }
        view.addSubview(touchControlsView)

        matchHUDView.translatesAutoresizingMaskIntoConstraints = false
        matchHUDView.isHidden = true
        matchHUDView.pauseButton.addTarget(self, action: #selector(handlePauseTapped), for: .touchUpInside)
        matchHUDView.instantResetButton.addTarget(self, action: #selector(handleInstantResetTapped), for: .touchUpInside)
        matchHUDView.slowMoDebugButton.addTarget(self, action: #selector(handleSlowMoDebugTapped), for: .touchUpInside)
        view.addSubview(matchHUDView)

        // Pan gesture for orbiting Slow-Mo Debug Camera when active
        let debugOrbitPan = UIPanGestureRecognizer(target: self, action: #selector(handleDebugCameraOrbitPan(_:)))
        debugOrbitPan.minimumNumberOfTouches = 2
        touchControlsView.addGestureRecognizer(debugOrbitPan)

        NSLayoutConstraint.activate([
            touchControlsView.topAnchor.constraint(equalTo: view.topAnchor),
            touchControlsView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            touchControlsView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            touchControlsView.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            matchHUDView.topAnchor.constraint(equalTo: view.topAnchor),
            matchHUDView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            matchHUDView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            matchHUDView.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
    }

    // MARK: - Home Screen Overlay (Floodlit Player Tightening Boot Vignette)

    private func setupHomeScreenOverlay() {
        homeOverlay.translatesAutoresizingMaskIntoConstraints = false
        homeOverlay.backgroundColor = .clear
        view.addSubview(homeOverlay)

        NSLayoutConstraint.activate([
            homeOverlay.topAnchor.constraint(equalTo: view.topAnchor),
            homeOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            homeOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            homeOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])

        monogramImageView.translatesAutoresizingMaskIntoConstraints = false
        monogramImageView.image = VeloraBadgeRenderer.renderSplitVMonogram(size: CGSize(width: 96, height: 96))
        monogramImageView.contentMode = .scaleAspectFit
        homeOverlay.addSubview(monogramImageView)

        brandTitleLabel.translatesAutoresizingMaskIntoConstraints = false
        brandTitleLabel.font = VeloraTheme.titleFont(size: 34, weight: .black)
        brandTitleLabel.textColor = VeloraTheme.warmIvory
        homeOverlay.addSubview(brandTitleLabel)

        brandSubtitleLabel.translatesAutoresizingMaskIntoConstraints = false
        brandSubtitleLabel.font = VeloraTheme.titleFont(size: 11.5, weight: .bold)
        brandSubtitleLabel.textColor = VeloraTheme.burnishedCopper
        homeOverlay.addSubview(brandSubtitleLabel)

        // Selected Home Club Crest Chip
        let clubChip = UIView()
        clubChip.translatesAutoresizingMaskIntoConstraints = false
        clubChip.backgroundColor = VeloraTheme.midnightPanel
        clubChip.layer.cornerRadius = 6
        clubChip.layer.borderWidth = 1.0
        clubChip.layer.borderColor = VeloraTheme.pitchLineHair.cgColor
        homeOverlay.addSubview(clubChip)

        activeClubBadgeView.translatesAutoresizingMaskIntoConstraints = false
        activeClubBadgeView.contentMode = .scaleAspectFit
        clubChip.addSubview(activeClubBadgeView)

        activeClubNameLabel.translatesAutoresizingMaskIntoConstraints = false
        activeClubNameLabel.font = VeloraTheme.titleFont(size: 13, weight: .bold)
        activeClubNameLabel.textColor = VeloraTheme.warmIvory
        clubChip.addSubview(activeClubNameLabel)

        // One large Play action + compact Cup, Squad, Training & Settings controls!
        playPrimaryButton = VeloraTheme.makePrimaryCopperButton(title: "PLAY MATCH")
        playPrimaryButton.titleLabel?.font = VeloraTheme.titleFont(size: 19, weight: .black)
        playPrimaryButton.contentEdgeInsets = UIEdgeInsets(top: 16, left: 36, bottom: 16, right: 36)
        playPrimaryButton.addTarget(self, action: #selector(openQuickMatchModal), for: .touchUpInside)
        homeOverlay.addSubview(playPrimaryButton)

        cupNavButton = VeloraTheme.makeCompactNavButton(title: "CUP")
        cupNavButton.addTarget(self, action: #selector(openCupBracketModal), for: .touchUpInside)

        squadNavButton = VeloraTheme.makeCompactNavButton(title: "SQUAD")
        squadNavButton.addTarget(self, action: #selector(openSquadTacticsModal), for: .touchUpInside)

        trainingNavButton = VeloraTheme.makeCompactNavButton(title: "TRAINING")
        trainingNavButton.addTarget(self, action: #selector(openTrainingHubModal), for: .touchUpInside)

        settingsNavButton = VeloraTheme.makeCompactNavButton(title: "SETTINGS")
        settingsNavButton.addTarget(self, action: #selector(openSettingsModal), for: .touchUpInside)

        careerNavButton = VeloraTheme.makeCompactNavButton(title: "CAREER")
        careerNavButton.addTarget(self, action: #selector(openCareerHubModal), for: .touchUpInside)
        eventsNavButton = VeloraTheme.makeCompactNavButton(title: "EVENTS")
        eventsNavButton.addTarget(self, action: #selector(openEventsModal), for: .touchUpInside)
        for b in [careerNavButton!, eventsNavButton!] {
            b.titleLabel?.font = VeloraTheme.titleFont(size: 14, weight: .heavy)
            b.layer.borderColor = VeloraTheme.burnishedCopper.withAlphaComponent(0.8).cgColor
        }
        let modeStack = UIStackView(arrangedSubviews: [careerNavButton, eventsNavButton])
        modeStack.translatesAutoresizingMaskIntoConstraints = false
        modeStack.axis = .horizontal
        modeStack.spacing = 10
        modeStack.distribution = .fillEqually
        homeOverlay.addSubview(modeStack)

        let navBarStack = UIStackView(arrangedSubviews: [cupNavButton, squadNavButton, trainingNavButton, settingsNavButton])
        navBarStack.translatesAutoresizingMaskIntoConstraints = false
        navBarStack.axis = .horizontal
        navBarStack.spacing = 10
        homeOverlay.addSubview(navBarStack)

        let safe = homeOverlay.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            monogramImageView.topAnchor.constraint(equalTo: safe.topAnchor, constant: 20),
            monogramImageView.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
            monogramImageView.widthAnchor.constraint(equalToConstant: 46),
            monogramImageView.heightAnchor.constraint(equalToConstant: 46),

            brandTitleLabel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 16),
            brandTitleLabel.leadingAnchor.constraint(equalTo: monogramImageView.trailingAnchor, constant: 12),

            brandSubtitleLabel.topAnchor.constraint(equalTo: brandTitleLabel.bottomAnchor, constant: 1),
            brandSubtitleLabel.leadingAnchor.constraint(equalTo: brandTitleLabel.leadingAnchor),

            clubChip.topAnchor.constraint(equalTo: safe.topAnchor, constant: 20),
            clubChip.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            clubChip.heightAnchor.constraint(equalToConstant: 42),

            activeClubBadgeView.leadingAnchor.constraint(equalTo: clubChip.leadingAnchor, constant: 10),
            activeClubBadgeView.centerYAnchor.constraint(equalTo: clubChip.centerYAnchor),
            activeClubBadgeView.widthAnchor.constraint(equalToConstant: 28),
            activeClubBadgeView.heightAnchor.constraint(equalToConstant: 28),

            activeClubNameLabel.leadingAnchor.constraint(equalTo: activeClubBadgeView.trailingAnchor, constant: 8),
            activeClubNameLabel.trailingAnchor.constraint(equalTo: clubChip.trailingAnchor, constant: -12),
            activeClubNameLabel.centerYAnchor.constraint(equalTo: clubChip.centerYAnchor),

            navBarStack.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -22),
            navBarStack.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),

            playPrimaryButton.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -20),
            playPrimaryButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),

            modeStack.bottomAnchor.constraint(equalTo: playPrimaryButton.topAnchor, constant: -10),
            modeStack.leadingAnchor.constraint(equalTo: playPrimaryButton.leadingAnchor),
            modeStack.trailingAnchor.constraint(equalTo: playPrimaryButton.trailingAnchor)
        ])
    }

    private func applyLocalizationAndSettings() {
        brandTitleLabel.text = txt("app.title")
        brandSubtitleLabel.text = txt("app.subtitle")
        playPrimaryButton.setTitle(txt("home.play"), for: .normal)
        cupNavButton.setTitle(txt("home.cup"), for: .normal)
        squadNavButton.setTitle(txt("home.squad"), for: .normal)
        trainingNavButton.setTitle(txt("home.training"), for: .normal)
        settingsNavButton.setTitle(txt("home.settings"), for: .normal)
        careerNavButton.setTitle(txt("home.career"), for: .normal)
        eventsNavButton.setTitle(txt("home.events"), for: .normal)

        if clubs.indices.contains(userSelectedClubIndex) {
            let club = clubs[userSelectedClubIndex]
            activeClubBadgeView.image = VeloraBadgeRenderer.renderClubBadge(club: club, size: CGSize(width: 64, height: 64))
            activeClubNameLabel.text = "\(club.name) • \(club.defaultTactics.formation.rawValue)"
            if matchEngine == nil {
                renderer?.returnToHomeVignette(club: club)
            }
        }

        renderer?.settings = settings
        touchControlsView.settings = settings
        touchControlsView.localization = localization
        acoustics.pitchVolume = settings.crowdAndPitchVolume
        acoustics.vibrationScale = settings.hapticsIntensity

        VeloraTheme.applyRTLIfNeeded(to: view, language: settings.language)
    }

    // MARK: - Live 60 Hz Gameplay Frame Loop

    private func stepActiveGameplayFrame(dt: Double) {
        guard let engine = matchEngine, !isMatchPaused else { return }

        let humanInput = touchControlsView.pollCurrentInputState()
        let snapshot = engine.advanceDisplayFrame(frameDeltaSeconds: dt, humanInputsByTeam: [0: humanInput])
        renderer?.latestSnapshot = snapshot

        // Sync context (Attacking <-> Defending) with touch controls
        touchControlsView.isAttackingContext = (engine.possessionTeamIndex == 0)

        // Sync spatial stadium audio & CoreHaptics
        let excitement = acoustics.syncWithMatchEngine(engine)
        renderer?.crowdExcitementLevel = excitement

        // Refresh sparse broadcast HUD
        if let kits = renderer?.resolvedKits {
            matchHUDView.refresh(
                engine: engine,
                snapshot: snapshot,
                kits: kits,
                localization: localization,
                language: settings.language,
                highContrast: settings.highContrastMode
            )
        }

        // Check newly emitted broadcast events for HUD toasts, celebrations & full-time transitions!
        if engine.events.count > lastObservedEventCount {
            for ev in engine.events[lastObservedEventCount..<engine.events.count] {
                switch ev.kind {
                case .goalScored:
                    matchHUDView.flashBroadcastToast("\(txt("hud.goal")) \(ev.detail)")
                    renderer?.camera.triggerGoalCelebrationAndReplay()
                case .offsideWhistled:
                    matchHUDView.flashBroadcastToast(txt("hud.offside"))
                case .foulWhistled, .penaltyAwarded:
                    matchHUDView.flashBroadcastToast(ev.detail)
                case .halfTimeWhistle:
                    matchHUDView.flashBroadcastToast(txt("hud.halftime"))
                case .drillCompleted:
                    matchHUDView.flashBroadcastToast(ev.detail)
                case .fullTimeWhistle:
                    handleFullTimeReached(engine: engine)
                default:
                    break
                }
            }
            lastObservedEventCount = engine.events.count
        } else if engine.phase == .fullTimeCompleted && activeModalContainer == nil {
            handleFullTimeReached(engine: engine)
        }
    }

    private func startMatchSession(
        mode: MatchMode,
        homeClub: ClubDefinition,
        awayClub: ClubDefinition,
        cupFixtureID: String? = nil,
        leagueFixtureID: String? = nil,
        challenge: MatchChallengeDefinition? = nil,
        userIsAway: Bool = false
    ) {
        dismissActiveModal()
        self.activeCupFixtureID = cupFixtureID
        self.activeLeagueFixtureID = leagueFixtureID
        self.activeChallenge = challenge
        self.activeFixtureUserIsAway = userIsAway
        self.isMatchPaused = false
        self.lastObservedEventCount = 0
        self.slowMoCycleIndex = 0

        let engine = MatchEngine(
            mode: mode,
            homeClub: homeClub,
            awayClub: awayClub,
            skillMoves: skillMoves,
            difficulty: challenge?.difficulty ?? settings.difficulty,
            humanControlledTeams: [0],
            weather: challenge?.weather ?? settings.weather,
            matchDurationMinutes: settings.matchDurationMinutes,
            seed: UInt64(Date().timeIntervalSince1970 * 1000) ^ 0x56454C4F5241
        )
        if let ch = challenge {
            engine.applyScenarioStart(homeGoals: ch.startHomeGoals, awayGoals: ch.startAwayGoals,
                                      startMinute: ch.startMinute, homeSentOff: ch.homeSentOff)
        }
        self.matchEngine = engine
        renderer?.configureForMatch(engine: engine)
        acoustics.startMatchAmbience(homeClub: homeClub)

        homeOverlay.isHidden = true
        touchControlsView.isHidden = false
        matchHUDView.isHidden = false
        matchHUDView.slowMoDebugButton.setTitle("SLOW-MO 1.0x", for: .normal)

        // Configure contextual drill/tutorial prompt banner
        switch mode {
        case .trainingSlice1v1:
            matchHUDView.drillInstructionBanner.isHidden = false
            matchHUDView.drillInstructionBanner.text = "  \(txt("mode.slice_1v1")) (< 20s)  "
        case .cushionTurnDrill:
            matchHUDView.drillInstructionBanner.isHidden = false
            matchHUDView.drillInstructionBanner.text = "  \(txt("drill.cushion_prompt"))  "
        case .skillMoveTutorial(let moveID):
            let def = skillMoves.first { $0.id == moveID }
            matchHUDView.drillInstructionBanner.isHidden = false
            matchHUDView.drillInstructionBanner.text = "  \(def?.localizedName(for: settings.language) ?? moveID.rawValue): \(def?.localizedTutorial(for: settings.language) ?? "")  "
        default:
            matchHUDView.drillInstructionBanner.isHidden = true
        }

        // Event challenges show their objective for the first seconds of play
        if let ch = challenge {
            let text = localizedChallenge(ch)
            matchHUDView.drillInstructionBanner.isHidden = false
            matchHUDView.drillInstructionBanner.text = "  ★ \(text.title): \(text.brief)  "
            DispatchQueue.main.asyncAfter(deadline: .now() + 7.0) { [weak self, weak engine] in
                guard let self = self, let engine = engine, self.matchEngine === engine else { return }
                self.matchHUDView.drillInstructionBanner.isHidden = true
            }
        }
    }

    private func exitMatchToHome() {
        dismissActiveModal()
        acoustics.stopMatchAmbience()
        persistence.store.removeData(forKey: "interrupted_match")
        matchEngine = nil
        activeCupFixtureID = nil
        activeLeagueFixtureID = nil
        activeChallenge = nil
        activeFixtureUserIsAway = false
        isMatchPaused = false
        touchControlsView.isHidden = true
        matchHUDView.isHidden = true
        homeOverlay.isHidden = false
        if clubs.indices.contains(userSelectedClubIndex) {
            renderer?.returnToHomeVignette(club: clubs[userSelectedClubIndex])
        }
        applyLocalizationAndSettings()
    }

    private func handleFullTimeReached(engine: MatchEngine) {
        // In Knockout Cup ties, a 90-minute draw automatically enters ABAB Penalty Shootout!
        if activeCupFixtureID != nil && engine.stats[0].goals == engine.stats[1].goals && engine.shootout == nil {
            engine.startPenaltyShootout()
            matchHUDView.flashBroadcastToast(txt("hud.penalties"))
            return
        }

        isMatchPaused = true
        // The user always plays as engine side 0; map the score back onto the fixture's home/away sides
        let userIsAway = activeFixtureUserIsAway
        let fixtureHomeGoals = userIsAway ? engine.stats[1].goals : engine.stats[0].goals
        let fixtureAwayGoals = userIsAway ? engine.stats[0].goals : engine.stats[1].goals
        var resultNote: String?

        // Save Knockout Cup progress immediately after each result!
        if let fixID = activeCupFixtureID, var cup = cupState {
            let clubsMap = Dictionary(uniqueKeysWithValues: clubs.map { ($0.id, $0) })
            cup.recordResultAndAdvanceRound(
                fixtureID: fixID,
                homeGoals: fixtureHomeGoals,
                awayGoals: fixtureAwayGoals,
                homePenalties: userIsAway ? engine.shootout?.awayScored : engine.shootout?.homeScored,
                awayPenalties: userIsAway ? engine.shootout?.homeScored : engine.shootout?.awayScored,
                clubsByID: clubsMap
            )
            self.cupState = cup
            try? persistence.saveCodable(cup, key: "knockout_cup")
        }

        // League: store the result with both sides' scorers (own goals are not credited), then play out the round
        if let fixID = activeLeagueFixtureID, var career = careerState {
            let scorerIDs = engine.events.compactMap { ev -> String? in
                guard ev.kind == .goalScored, let idx = ev.athleteIndex, engine.athletes.indices.contains(idx),
                      engine.athletes[idx].teamIndex == ev.teamIndex else { return nil }
                return engine.athletes[idx].definition.id
            }
            career.recordUserMatch(fixtureID: fixID, homeGoals: fixtureHomeGoals, awayGoals: fixtureAwayGoals, scorerIDs: scorerIDs)
            careerState = career
            saveCareerAndEvents()
            let season = career.season
            resultNote = "\(txt("career.position")) \(ordinal(season.position(of: career.clubID))) • \(txt("career.round")) \(season.currentRound)/\(season.totalRounds)"
        }

        // Event challenge: the user is always the home side and the score includes the scenario's starting goals
        if let challenge = activeChallenge {
            let alreadyDone = eventProgress.isCompleted(challenge.id)
            let done = eventProgress.record(challenge, finalHomeGoals: engine.stats[0].goals, finalAwayGoals: engine.stats[1].goals)
            saveCareerAndEvents()
            resultNote = done
                ? "★ \(txt("events.completed"))\(alreadyDone ? "" : " +\(challenge.rewardStars)★")"
                : txt("events.failed")
        }
        presentPostMatchStatsModal(engine: engine, resultNote: resultNote)
    }

    // MARK: - In-Match Controls (Pause, Instant Reset, Slow-Mo Debug Camera)

    @objc private func handleInstantResetTapped() {
        guard let engine = matchEngine else { return }
        engine.instantReset()
        lastObservedEventCount = 0
    }

    @objc private func handleSlowMoDebugTapped() {
        guard let engine = matchEngine, let cam = renderer?.camera else { return }
        slowMoCycleIndex = (slowMoCycleIndex + 1) % 3
        switch slowMoCycleIndex {
        case 1:
            engine.clock.timeScale = 0.50
            engine.debugMarkersEnabled = true
            cam.mode = .slowMoDebugOrbit
            matchHUDView.slowMoDebugButton.setTitle("DEBUG 0.5x", for: .normal)
        case 2:
            engine.clock.timeScale = 0.25
            engine.debugMarkersEnabled = true
            cam.mode = .slowMoDebugOrbit
            matchHUDView.slowMoDebugButton.setTitle("DEBUG 0.25x", for: .normal)
        default:
            engine.clock.timeScale = 1.0
            cam.mode = .broadcastSideline
            matchHUDView.slowMoDebugButton.setTitle("SLOW-MO 1.0x", for: .normal)
        }
    }

    @objc private func handleDebugCameraOrbitPan(_ pan: UIPanGestureRecognizer) {
        guard let cam = renderer?.camera, cam.mode == .slowMoDebugOrbit else { return }
        let delta = pan.translation(in: view)
        pan.setTranslation(.zero, in: view)
        cam.debugOrbitAzimuth -= Float(delta.x) * 0.012
        cam.debugOrbitElevation = MathUtil.clamp(cam.debugOrbitElevation + Float(delta.y) * 0.008, 0.12, 1.25)
    }

    @objc private func handlePauseTapped() {
        guard let engine = matchEngine else { return }
        isMatchPaused = true
        let panel = makeModalCard(title: "PAUSED • \(engine.homeClub.code) \(engine.stats[0].goals)-\(engine.stats[1].goals) \(engine.awayClub.code)")

        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = 10
        panel.addSubview(stack)

        let resumeBtn = VeloraTheme.makePrimaryCopperButton(title: txt("stats.continue"))
        resumeBtn.addAction(UIAction { [weak self] _ in
            self?.dismissActiveModal()
            self?.isMatchPaused = false
        }, for: .touchUpInside)
        stack.addArrangedSubview(resumeBtn)

        // Live Substitutions (up to 5 per match in 11v11!)
        if engine.mode == .fullMatch11v11 && engine.substitutionsUsed[0] < 5 && !engine.homeBench.isEmpty {
            let fatiguedOutfielder = engine.athletes
                .filter { $0.teamIndex == 0 && $0.definition.primaryPosition.isOutfield && !$0.isSentOff }
                .min { $0.stamina < $1.stamina }
            if let outP = fatiguedOutfielder,
               let benchIn = engine.homeBench.first(where: { $0.primaryPosition.isOutfield }) {
                let subBtn = VeloraTheme.makeCompactNavButton(
                    title: "SUB (\(5 - engine.substitutionsUsed[0]) left): \(benchIn.displayShortName) ⇄ \(outP.definition.displayShortName) (\(Int(outP.stamina * 100))%)"
                )
                subBtn.addAction(UIAction { [weak self] _ in
                    guard let self = self, let eng = self.matchEngine else { return }
                    _ = eng.queueSubstitution(teamIndex: 0, outgoingAthleteIndex: outP.index, incomingPlayerID: benchIn.id)
                    self.dismissActiveModal()
                    self.isMatchPaused = false
                    self.matchHUDView.flashBroadcastToast("Sub Queued: \(benchIn.displayShortName)")
                }, for: .touchUpInside)
                stack.addArrangedSubview(subBtn)
            }
        }

        let resetOrRematch = VeloraTheme.makeCompactNavButton(title: txt("stats.rematch"))
        resetOrRematch.addAction(UIAction { [weak self] _ in
            self?.restartActiveMatch()
        }, for: .touchUpInside)
        stack.addArrangedSubview(resetOrRematch)

        let quitBtn = VeloraTheme.makeCompactNavButton(title: "EXIT TO STADIUM HOME")
        quitBtn.addAction(UIAction { [weak self] _ in
            self?.exitMatchToHome()
        }, for: .touchUpInside)
        stack.addArrangedSubview(quitBtn)

        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: panel.topAnchor, constant: 54),
            stack.leadingAnchor.constraint(equalTo: panel.leadingAnchor, constant: 24),
            stack.trailingAnchor.constraint(equalTo: panel.trailingAnchor, constant: -24),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: panel.bottomAnchor, constant: -20)
        ])
    }

    // MARK: - Modal Screens (Quick Match, Knockout Cup, Live Tactics & Squad, Training, Stats, Settings)

    private func makeModalCard(title: String, showClose: Bool = true) -> UIView {
        dismissActiveModal()
        let backdrop = UIView()
        backdrop.translatesAutoresizingMaskIntoConstraints = false
        backdrop.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        view.addSubview(backdrop)

        let card = UIView()
        card.translatesAutoresizingMaskIntoConstraints = false
        card.backgroundColor = settings.highContrastMode ? VeloraTheme.highContrastBg : VeloraTheme.midnightPanel
        card.layer.cornerRadius = 10
        card.layer.borderWidth = 1.2
        card.layer.borderColor = VeloraTheme.burnishedCopper.withAlphaComponent(0.75).cgColor
        backdrop.addSubview(card)

        let header = UILabel()
        header.translatesAutoresizingMaskIntoConstraints = false
        header.text = title
        header.font = VeloraTheme.titleFont(size: 17, weight: .heavy)
        header.textColor = VeloraTheme.warmIvory
        card.addSubview(header)

        if showClose {
            let closeBtn = VeloraTheme.makeCompactNavButton(title: "✕")
            closeBtn.addAction(UIAction { [weak self] _ in self?.dismissActiveModal() }, for: .touchUpInside)
            card.addSubview(closeBtn)
            NSLayoutConstraint.activate([
                closeBtn.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
                closeBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -14)
            ])
        }

        let safe = backdrop.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            backdrop.topAnchor.constraint(equalTo: view.topAnchor),
            backdrop.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            backdrop.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: view.trailingAnchor),

            card.topAnchor.constraint(equalTo: safe.topAnchor, constant: 14),
            card.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -14),
            card.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 28),
            card.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -28),

            header.topAnchor.constraint(equalTo: card.topAnchor, constant: 14),
            header.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20)
        ])

        VeloraTheme.applyRTLIfNeeded(to: backdrop, language: settings.language)
        backdrop.alpha = 0
        UIView.animate(withDuration: 0.18) { backdrop.alpha = 1 }
        activeModalContainer = backdrop
        return card
    }

    private func dismissActiveModal() {
        activeModalContainer?.removeFromSuperview()
        activeModalContainer = nil
    }

    private func presentBannerNotice(_ text: String) {
        let lbl = UILabel()
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.text = "  \(text)  "
        lbl.backgroundColor = VeloraTheme.burnishedCopper
        lbl.textColor = VeloraTheme.midnightDeep
        lbl.font = VeloraTheme.titleFont(size: 13, weight: .bold)
        lbl.layer.cornerRadius = 5
        lbl.clipsToBounds = true
        view.addSubview(lbl)
        NSLayoutConstraint.activate([
            lbl.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            lbl.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            lbl.heightAnchor.constraint(equalToConstant: 30)
        ])
        UIView.animate(withDuration: 0.35, delay: 3.0, options: [], animations: { lbl.alpha = 0 }) { _ in
            lbl.removeFromSuperview()
        }
    }

    // 1. Quick Match Setup Modal
    @objc private func openQuickMatchModal() {
        guard clubs.count >= 2 else { return }
        if awaySelectedClubIndex == userSelectedClubIndex {
            awaySelectedClubIndex = (userSelectedClubIndex + 1) % clubs.count
        }
        let card = makeModalCard(title: txt("mode.quick_match"))

        let homeBadge = UIImageView()
        let awayBadge = UIImageView()
        let matchupLabel = UILabel()
        matchupLabel.font = VeloraTheme.titleFont(size: 15, weight: .bold)
        matchupLabel.textColor = VeloraTheme.warmIvory
        matchupLabel.textAlignment = .center

        func refreshMatchupPreview() {
            let hc = clubs[userSelectedClubIndex]
            let ac = clubs[awaySelectedClubIndex]
            let kits = KitContrastChecker.resolveMatchKits(homeClub: hc, awayClub: ac, highContrast: settings.highContrastMode)
            homeBadge.image = VeloraBadgeRenderer.renderClubBadge(club: hc)
            awayBadge.image = VeloraBadgeRenderer.renderClubBadge(club: ac)
            matchupLabel.text = "\(hc.name) (\(kits.homeOutfield.name))  VS  \(ac.name) (\(kits.awayOutfield.name))\n\(settings.difficulty.rawValue) • \(settings.matchDurationMinutes) min • \(settings.weather.rawValue)"
            matchupLabel.numberOfLines = 2
        }
        refreshMatchupPreview()

        let prevHome = VeloraTheme.makeCompactNavButton(title: "◀ HOME ▶")
        prevHome.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.userSelectedClubIndex = (self.userSelectedClubIndex + 1) % self.clubs.count
            if self.awaySelectedClubIndex == self.userSelectedClubIndex {
                self.awaySelectedClubIndex = (self.userSelectedClubIndex + 1) % self.clubs.count
            }
            refreshMatchupPreview()
            self.applyLocalizationAndSettings()
        }, for: .touchUpInside)

        let nextAway = VeloraTheme.makeCompactNavButton(title: "◀ AWAY ▶")
        nextAway.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.awaySelectedClubIndex = (self.awaySelectedClubIndex + 1) % self.clubs.count
            if self.awaySelectedClubIndex == self.userSelectedClubIndex {
                self.awaySelectedClubIndex = (self.awaySelectedClubIndex + 1) % self.clubs.count
            }
            refreshMatchupPreview()
        }, for: .touchUpInside)

        let diffBtn = VeloraTheme.makeCompactNavButton(title: "\(txt("settings.difficulty")): \(settings.difficulty.rawValue)")
        diffBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let all = AIDifficulty.allCases
            let next = all[((all.firstIndex(of: self.settings.difficulty) ?? 0) + 1) % all.count]
            self.settings.difficulty = next
            diffBtn.setTitle("\(self.txt("settings.difficulty")): \(next.rawValue)", for: .normal)
            self.saveUserSettingsAndSquads()
            refreshMatchupPreview()
        }, for: .touchUpInside)

        let weatherBtn = VeloraTheme.makeCompactNavButton(title: "Weather: \(settings.weather.rawValue)")
        weatherBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let all = PitchWeather.allCases
            let next = all[((all.firstIndex(of: self.settings.weather) ?? 0) + 1) % all.count]
            self.settings.weather = next
            weatherBtn.setTitle("Weather: \(next.rawValue)", for: .normal)
            self.saveUserSettingsAndSquads()
            refreshMatchupPreview()
        }, for: .touchUpInside)

        let kickoffBtn = VeloraTheme.makePrimaryCopperButton(title: txt("home.play"))
        kickoffBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.startMatchSession(
                mode: .fullMatch11v11,
                homeClub: self.clubs[self.userSelectedClubIndex],
                awayClub: self.clubs[self.awaySelectedClubIndex]
            )
        }, for: .touchUpInside)

        for iv in [homeBadge, awayBadge] {
            iv.translatesAutoresizingMaskIntoConstraints = false
            iv.contentMode = .scaleAspectFit
            NSLayoutConstraint.activate([iv.widthAnchor.constraint(equalToConstant: 72), iv.heightAnchor.constraint(equalToConstant: 72)])
        }

        let topRow = UIStackView(arrangedSubviews: [prevHome, homeBadge, matchupLabel, awayBadge, nextAway])
        topRow.axis = .horizontal; topRow.alignment = .center; topRow.spacing = 12
        let optRow = UIStackView(arrangedSubviews: [diffBtn, weatherBtn, kickoffBtn])
        optRow.axis = .horizontal; optRow.distribution = .fillEqually; optRow.spacing = 12

        let vStack = UIStackView(arrangedSubviews: [topRow, optRow])
        vStack.translatesAutoresizingMaskIntoConstraints = false
        vStack.axis = .vertical; vStack.spacing = 22; vStack.distribution = .fillProportionally
        card.addSubview(vStack)

        NSLayoutConstraint.activate([
            vStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 56),
            vStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            vStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            vStack.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -18)
        ])
    }

    // 2. Eight-Club Knockout Cup Bracket Modal
    @objc private func openCupBracketModal() {
        let userClub = clubs[userSelectedClubIndex]
        if cupState == nil {
            cupState = KnockoutCupState.createNew(userClubID: userClub.id, allClubs: clubs)
        }
        guard let cup = cupState else { return }
        let clubsByID = Dictionary(uniqueKeysWithValues: clubs.map { ($0.id, $0) })
        let card = makeModalCard(title: txt("mode.knockout_cup"))

        let bracketText = NSMutableString()
        func formatFixtures(_ title: String, _ list: [CupFixture]) {
            guard !list.isEmpty else { return }
            bracketText.append("[\(title)]\n")
            for f in list {
                let hn = clubsByID[f.homeClubID]?.name ?? f.homeClubID
                let an = clubsByID[f.awayClubID]?.name ?? f.awayClubID
                if let hg = f.homeGoals, let ag = f.awayGoals {
                    let penStr = (f.homePenalties != nil) ? " (\(f.homePenalties!)-\(f.awayPenalties!) pens)" : ""
                    bracketText.append("  • \(hn) \(hg) - \(ag) \(an)\(penStr)\n")
                } else {
                    bracketText.append("  • \(hn) vs \(an)\n")
                }
            }
            bracketText.append("\n")
        }

        formatFixtures(txt("cup.quarterfinals"), cup.quarterfinals)
        formatFixtures(txt("cup.semifinals"), cup.semifinals)
        if let gf = cup.grandFinal {
            formatFixtures(txt("cup.final"), [gf])
        }
        if let champID = cup.championClubID, let champ = clubsByID[champID] {
            bracketText.append("🏆 \(txt("cup.champion")): \(champ.name.uppercased())")
        }

        let bracketLabel = UILabel()
        bracketLabel.translatesAutoresizingMaskIntoConstraints = false
        bracketLabel.font = UIFont.monospacedDigitSystemFont(ofSize: 12.5, weight: .medium)
        bracketLabel.textColor = VeloraTheme.warmIvory
        bracketLabel.numberOfLines = 0
        bracketLabel.text = bracketText as String

        let actionRow = UIStackView()
        actionRow.translatesAutoresizingMaskIntoConstraints = false
        actionRow.axis = .horizontal
        actionRow.spacing = 12

        if let nextTie = cup.currentUserFixture,
           let hc = clubsByID[nextTie.homeClubID],
           let ac = clubsByID[nextTie.awayClubID] {
            let playTieBtn = VeloraTheme.makePrimaryCopperButton(title: "\(txt("home.play")): \(hc.code) vs \(ac.code)")
            let userIsAway = nextTie.awayClubID == cup.userClubID
            playTieBtn.addAction(UIAction { [weak self] _ in
                self?.startMatchSession(mode: .fullMatch11v11, homeClub: userIsAway ? ac : hc, awayClub: userIsAway ? hc : ac,
                                        cupFixtureID: nextTie.id, userIsAway: userIsAway)
            }, for: .touchUpInside)
            actionRow.addArrangedSubview(playTieBtn)
        }

        let newCupBtn = VeloraTheme.makeCompactNavButton(title: "NEW CUP (\(userClub.code))")
        newCupBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.cupState = KnockoutCupState.createNew(
                userClubID: self.clubs[self.userSelectedClubIndex].id,
                allClubs: self.clubs,
                seed: UInt64(Date().timeIntervalSince1970 * 1000)
            )
            self.saveUserSettingsAndSquads()
            self.openCupBracketModal()
        }, for: .touchUpInside)
        actionRow.addArrangedSubview(newCupBtn)

        card.addSubview(bracketLabel)
        card.addSubview(actionRow)

        NSLayoutConstraint.activate([
            bracketLabel.topAnchor.constraint(equalTo: card.topAnchor, constant: 48),
            bracketLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            bracketLabel.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),

            actionRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            actionRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22)
        ])
    }

    // 3. Squad & Live Formation Tactics Modal
    @objc private func openSquadTacticsModal() {
        var club = clubs[userSelectedClubIndex]
        let card = makeModalCard(title: "\(txt("home.squad")) • \(club.name)")

        let preview = VeloraFormationPreviewView()
        preview.translatesAutoresizingMaskIntoConstraints = false
        preview.tactics = club.defaultTactics
        // Same slot mapping the match engine uses, so the preview shows where each starter will actually play
        preview.starters = SquadLineupBuilder.arrange(club.roster.filter(\.isStarter), formation: club.defaultTactics.formation)
        preview.kitColor = VeloraBadgeRenderer.uiColor(club.homeKit.shirtPrimaryHex)
        card.addSubview(preview)

        let controlsStack = UIStackView()
        controlsStack.translatesAutoresizingMaskIntoConstraints = false
        controlsStack.axis = .vertical
        controlsStack.spacing = 8
        card.addSubview(controlsStack)

        let formBtn = VeloraTheme.makePrimaryCopperButton(title: "\(txt("tactics.formation")): \(club.defaultTactics.formation.rawValue)")
        formBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let all = FormationID.allCases
            let cur = self.clubs[self.userSelectedClubIndex].defaultTactics.formation
            let next = all[((all.firstIndex(of: cur) ?? 0) + 1) % all.count]
            self.clubs[self.userSelectedClubIndex].defaultTactics.formation = next
            formBtn.setTitle("\(self.txt("tactics.formation")): \(next.rawValue)", for: .normal)
            preview.tactics = self.clubs[self.userSelectedClubIndex].defaultTactics
            preview.starters = SquadLineupBuilder.arrange(self.clubs[self.userSelectedClubIndex].roster.filter(\.isStarter), formation: next)
            self.saveUserSettingsAndSquads()
            self.applyLocalizationAndSettings()
        }, for: .touchUpInside)
        controlsStack.addArrangedSubview(formBtn)

        func addTacticalSlider(labelKey: String, initial: Float, update: @escaping (Float) -> Void) {
            let row = UIStackView()
            row.axis = .horizontal; row.spacing = 8
            let lbl = UILabel()
            lbl.text = txt(labelKey)
            lbl.font = VeloraTheme.titleFont(size: 11.5, weight: .semibold)
            lbl.textColor = VeloraTheme.warmIvory
            lbl.widthAnchor.constraint(equalToConstant: 118).isActive = true

            let slider = UISlider()
            slider.minimumValue = 0.0; slider.maximumValue = 1.0; slider.value = initial
            slider.minimumTrackTintColor = VeloraTheme.burnishedCopper
            slider.addAction(UIAction { [weak self] act in
                guard let s = act.sender as? UISlider, let self = self else { return }
                update(s.value)
                preview.tactics = self.clubs[self.userSelectedClubIndex].defaultTactics
                self.saveUserSettingsAndSquads()
            }, for: .valueChanged)

            row.addArrangedSubview(lbl)
            row.addArrangedSubview(slider)
            controlsStack.addArrangedSubview(row)
        }

        addTacticalSlider(labelKey: "tactics.line_height", initial: club.defaultTactics.lineHeight) { [weak self] v in
            guard let self = self else { return }
            self.clubs[self.userSelectedClubIndex].defaultTactics.lineHeight = v
        }
        addTacticalSlider(labelKey: "tactics.pressing", initial: club.defaultTactics.pressingIntensity) { [weak self] v in
            guard let self = self else { return }
            self.clubs[self.userSelectedClubIndex].defaultTactics.pressingIntensity = v
        }
        addTacticalSlider(labelKey: "tactics.tempo", initial: club.defaultTactics.buildupTempo) { [weak self] v in
            guard let self = self else { return }
            self.clubs[self.userSelectedClubIndex].defaultTactics.buildupTempo = v
        }
        addTacticalSlider(labelKey: "tactics.width", initial: club.defaultTactics.attackingWidth) { [weak self] v in
            guard let self = self else { return }
            self.clubs[self.userSelectedClubIndex].defaultTactics.attackingWidth = v
        }

        // Scrollable Starting XI & Bench Swap List (Interactive Team Management!)
        let rosterScroll = UIScrollView()
        rosterScroll.translatesAutoresizingMaskIntoConstraints = false
        let rosterList = UIStackView()
        rosterList.translatesAutoresizingMaskIntoConstraints = false
        rosterList.axis = .vertical; rosterList.spacing = 4
        rosterScroll.addSubview(rosterList)
        controlsStack.addArrangedSubview(rosterScroll)

        func rebuildRosterButtons() {
            rosterList.arrangedSubviews.forEach { $0.removeFromSuperview() }
            let roster = clubs[userSelectedClubIndex].roster
            for (idx, p) in roster.enumerated() {
                let roleBadge = p.isStarter ? "XI" : "SUB"
                let ovr = p.attributes.overall(for: p.primaryPosition)
                let footChar = (p.preferredFoot == .left) ? "L" : "R"
                let isSelected = (selectedOutgoingSquadSlot == idx)
                let btn = VeloraTheme.makeCompactNavButton(
                    title: "[\(roleBadge)] #\(p.shirtNumber) \(p.displayShortName) • \(p.primaryPosition.rawValue) \(ovr) (\(footChar)/\(p.weakFootStars)★)"
                )
                if isSelected {
                    btn.layer.borderColor = VeloraTheme.brightCopper.cgColor
                    btn.backgroundColor = VeloraTheme.burnishedCopper.withAlphaComponent(0.35)
                }
                btn.addAction(UIAction { [weak self] _ in
                    guard let self = self else { return }
                    if let firstIdx = self.selectedOutgoingSquadSlot, firstIdx != idx {
                        // Swap starter/bench status & position slot if compatible (GK<->GK or Outfield<->Outfield)!
                        let pA = self.clubs[self.userSelectedClubIndex].roster[firstIdx]
                        let pB = self.clubs[self.userSelectedClubIndex].roster[idx]
                        if pA.primaryPosition.isOutfield == pB.primaryPosition.isOutfield {
                            let starterA = pA.isStarter
                            self.clubs[self.userSelectedClubIndex].roster[firstIdx].isStarter = pB.isStarter
                            self.clubs[self.userSelectedClubIndex].roster[idx].isStarter = starterA
                            self.clubs[self.userSelectedClubIndex].roster.swapAt(firstIdx, idx)
                            let edited = self.clubs[self.userSelectedClubIndex]
                            preview.starters = SquadLineupBuilder.arrange(edited.roster.filter(\.isStarter), formation: edited.defaultTactics.formation)
                            self.saveUserSettingsAndSquads()
                        }
                        self.selectedOutgoingSquadSlot = nil
                    } else {
                        self.selectedOutgoingSquadSlot = idx
                    }
                    rebuildRosterButtons()
                }, for: .touchUpInside)
                rosterList.addArrangedSubview(btn)
            }
        }
        rebuildRosterButtons()

        NSLayoutConstraint.activate([
            preview.topAnchor.constraint(equalTo: card.topAnchor, constant: 48),
            preview.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 18),
            preview.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            preview.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: 0.44),

            controlsStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 48),
            controlsStack.leadingAnchor.constraint(equalTo: preview.trailingAnchor, constant: 16),
            controlsStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -18),
            controlsStack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

            rosterScroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110),
            rosterList.topAnchor.constraint(equalTo: rosterScroll.topAnchor),
            rosterList.bottomAnchor.constraint(equalTo: rosterScroll.bottomAnchor),
            rosterList.leadingAnchor.constraint(equalTo: rosterScroll.leadingAnchor),
            rosterList.trailingAnchor.constraint(equalTo: rosterScroll.trailingAnchor),
            rosterList.widthAnchor.constraint(equalTo: rosterScroll.widthAnchor)
        ])
    }

    // 4. Training & Playable Skill Tutorials Modal
    @objc private func openTrainingHubModal() {
        let card = makeModalCard(title: txt("home.training"))
        let hc = clubs[userSelectedClubIndex]
        let ac = clubs[(userSelectedClubIndex + 1) % clubs.count]

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical; stack.spacing = 9
        scroll.addSubview(stack)
        card.addSubview(scroll)

        func addDrillBtn(title: String, primary: Bool = false, mode: MatchMode) {
            let btn = primary ? VeloraTheme.makePrimaryCopperButton(title: title) : VeloraTheme.makeCompactNavButton(title: title)
            btn.addAction(UIAction { [weak self] _ in
                self?.startMatchSession(mode: mode, homeClub: hc, awayClub: ac)
            }, for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        addDrillBtn(title: txt("mode.slice_1v1"), primary: true, mode: .trainingSlice1v1)
        addDrillBtn(title: txt("mode.cushion_drill"), mode: .cushionTurnDrill)
        addDrillBtn(title: txt("mode.scrimmage_3v3"), mode: .scrimmage3v3)

        // Short Playable Tutorial Per Skill Move (All 8 Moves!)
        for move in skillMoves {
            let label = "★ \(move.localizedName(for: settings.language)) — \(move.localizedTutorial(for: settings.language))"
            addDrillBtn(title: label, mode: .skillMoveTutorial(move.id))
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 48),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
    }

    // 5. Post-Match Statistics & Rematch Modal
    private func presentPostMatchStatsModal(engine: MatchEngine, resultNote: String? = nil) {
        let card = makeModalCard(title: "\(txt("stats.title")) • \(engine.homeClub.name) \(engine.stats[0].goals) - \(engine.stats[1].goals) \(engine.awayClub.name)", showClose: false)
        let s0 = engine.stats[0], s1 = engine.stats[1]
        let totalPoss = max(1, s0.possessionTicks + s1.possessionTicks)
        let p0 = Int(round(Float(s0.possessionTicks) * 100.0 / Float(totalPoss)))
        let p1 = 100 - p0

        let rows: [(String, String, String)] = [
            ("Expected Goals (xG)", String(format: "%.2f", s0.expectedGoals), String(format: "%.2f", s1.expectedGoals)),
            (txt("stats.possession"), "\(p0)%", "\(p1)%"),
            (txt("stats.shots"), "\(s0.shots) (\(s0.shotsOnTarget))", "\(s1.shots) (\(s1.shotsOnTarget))"),
            (txt("stats.pass_accuracy"), String(format: "%.0f%% (%d/%d)", s0.passCompletionPercent, s0.passesCompleted, s0.passesAttempted), String(format: "%.0f%% (%d/%d)", s1.passCompletionPercent, s1.passesCompleted, s1.passesAttempted)),
            (txt("stats.tackles"), "\(s0.tacklesWon + s0.interceptions)", "\(s1.tacklesWon + s1.interceptions)"),
            ("Fouls / Offsides / Cards", "\(s0.foulsCommitted) / \(s0.offsides) / \(s0.yellowCards)Y \(s0.redCards)R", "\(s1.foulsCommitted) / \(s1.offsides) / \(s1.yellowCards)Y \(s1.redCards)R")
        ]

        let tableStack = UIStackView()
        tableStack.translatesAutoresizingMaskIntoConstraints = false
        tableStack.axis = .vertical; tableStack.spacing = 8
        card.addSubview(tableStack)

        for (metric, leftVal, rightVal) in rows {
            let rStack = UIStackView()
            rStack.axis = .horizontal; rStack.distribution = .fillEqually
            let lLbl = UILabel(); lLbl.text = leftVal; lLbl.font = VeloraTheme.condensedScoreFont(size: 14); lLbl.textColor = VeloraTheme.brightCopper; lLbl.textAlignment = .left
            let mLbl = UILabel(); mLbl.text = metric;  mLbl.font = VeloraTheme.titleFont(size: 12.5, weight: .semibold); mLbl.textColor = VeloraTheme.mutedIvory; mLbl.textAlignment = .center
            let rLbl = UILabel(); rLbl.text = rightVal; rLbl.font = VeloraTheme.condensedScoreFont(size: 14); rLbl.textColor = VeloraTheme.warmIvory; rLbl.textAlignment = .right
            rStack.addArrangedSubview(lLbl); rStack.addArrangedSubview(mLbl); rStack.addArrangedSubview(rLbl)
            tableStack.addArrangedSubview(rStack)
        }

        let btnRow = UIStackView()
        btnRow.translatesAutoresizingMaskIntoConstraints = false
        btnRow.axis = .horizontal; btnRow.spacing = 14

        // Cup and league results are final; friendlies can be rematched and event challenges replayed
        if activeCupFixtureID == nil && activeLeagueFixtureID == nil {
            let rematchBtn = VeloraTheme.makeCompactNavButton(title: txt(activeChallenge != nil ? "events.replay" : "stats.rematch"))
            rematchBtn.addAction(UIAction { [weak self] _ in
                self?.restartActiveMatch()
            }, for: .touchUpInside)
            btnRow.addArrangedSubview(rematchBtn)
        }

        let contBtn = VeloraTheme.makePrimaryCopperButton(title: txt("stats.continue"))
        contBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let wasCup = (self.activeCupFixtureID != nil)
            let wasLeague = (self.activeLeagueFixtureID != nil)
            let wasEvent = (self.activeChallenge != nil)
            self.exitMatchToHome()
            if wasCup {
                self.openCupBracketModal()
            } else if wasLeague {
                self.openCareerHubModal()
            } else if wasEvent {
                self.openEventsModal()
            }
        }, for: .touchUpInside)
        btnRow.addArrangedSubview(contBtn)
        card.addSubview(btnRow)

        // Result line (league position, challenge outcome) beside the buttons; added after btnRow joins the card
        if let note = resultNote {
            let noteLabel = UILabel()
            noteLabel.translatesAutoresizingMaskIntoConstraints = false
            noteLabel.text = note
            noteLabel.font = VeloraTheme.titleFont(size: 15, weight: .heavy)
            noteLabel.textColor = VeloraTheme.brightCopper
            noteLabel.numberOfLines = 2
            card.addSubview(noteLabel)
            NSLayoutConstraint.activate([
                noteLabel.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
                noteLabel.trailingAnchor.constraint(lessThanOrEqualTo: btnRow.leadingAnchor, constant: -16),
                noteLabel.centerYAnchor.constraint(equalTo: btnRow.centerYAnchor)
            ])
        }


        NSLayoutConstraint.activate([
            tableStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 54),
            tableStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            tableStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),

            btnRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            btnRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24)
        ])
    }

    // 7. Manager Career Hub (league table, next fixture, simulate, transfers, seasons)

    private func saveCareerAndEvents() {
        if let career = careerState {
            try? persistence.saveCodable(career, key: "manager_career")
        }
        try? persistence.saveCodable(eventProgress, key: "event_progress")
    }

    private func baseClub(_ id: String) -> ClubDefinition? {
        clubs.first { $0.id == id }
    }

    /// Budgets and fees are stored in thousands of credits
    private func formatCredits(_ thousands: Int) -> String {
        abs(thousands) >= 1000 ? String(format: "%.1fM", Double(thousands) / 1000.0) : "\(thousands)k"
    }

    private func ordinal(_ n: Int) -> String {
        switch settings.language {
        case .english:
            let tens = (n / 10) % 10
            let ones = n % 10
            let suffix = tens == 1 ? "th" : (ones == 1 ? "st" : (ones == 2 ? "nd" : (ones == 3 ? "rd" : "th")))
            return "\(n)\(suffix)"
        case .french:
            return n == 1 ? "1er" : "\(n)e"
        case .arabic:
            return "\(n)"
        }
    }

    private func localizedChallenge(_ challenge: MatchChallengeDefinition) -> (title: String, brief: String) {
        let titleKey = "event.\(challenge.id).title"
        let briefKey = "event.\(challenge.id).brief"
        let title = txt(titleKey)
        let brief = txt(briefKey)
        return (title == titleKey ? challenge.title : title, brief == briefKey ? challenge.brief : brief)
    }

    private func makeScrollingList(spacing: CGFloat = 6) -> (scroll: UIScrollView, stack: UIStackView) {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical
        stack.spacing = spacing
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor)
        ])
        return (scroll, stack)
    }

    private func makeSectionLabel(_ text: String) -> UILabel {
        let lbl = UILabel()
        lbl.translatesAutoresizingMaskIntoConstraints = false
        lbl.text = text
        lbl.font = VeloraTheme.titleFont(size: 11.5, weight: .heavy)
        lbl.textColor = VeloraTheme.burnishedCopper
        return lbl
    }

    private func makeListButton(_ title: String) -> UIButton {
        let btn = VeloraTheme.makeCompactNavButton(title: title)
        btn.contentHorizontalAlignment = .leading
        btn.titleLabel?.font = VeloraTheme.titleFont(size: 12, weight: .semibold)
        btn.titleLabel?.lineBreakMode = .byTruncatingTail
        return btn
    }

    private func makeFittingButton(_ title: String, primary: Bool) -> UIButton {
        let btn = primary ? VeloraTheme.makePrimaryCopperButton(title: title) : VeloraTheme.makeCompactNavButton(title: title)
        btn.titleLabel?.adjustsFontSizeToFitWidth = true
        btn.titleLabel?.minimumScaleFactor = 0.7
        return btn
    }

    /// Last five league results of the user's club, oldest first ("W D L W W")
    private func careerForm(_ career: ManagerCareerState) -> String {
        career.season.fixtures
            .filter { $0.isPlayed && $0.involves(career.clubID) }
            .sorted { $0.round < $1.round }
            .suffix(5)
            .map { f -> String in
                let isHome = f.homeClubID == career.clubID
                let scored = (isHome ? f.homeGoals : f.awayGoals) ?? 0
                let conceded = (isHome ? f.awayGoals : f.homeGoals) ?? 0
                return scored > conceded ? "W" : (scored == conceded ? "D" : "L")
            }
            .joined(separator: " ")
    }

    @objc private func openCareerHubModal() {
        guard clubs.count >= 2 else { return }
        guard let career = careerState, let userBase = baseClub(career.clubID) else {
            presentCareerStartModal()
            return
        }
        let season = career.season
        let card = makeModalCard(title: "\(txt("career.title")) • \(userBase.name) • \(txt("career.season")) \(season.seasonNumber)")

        // Left column: league table and top scorers, monospaced so the columns line up
        var playerNames: [String: String] = [:]
        for (clubID, squad) in career.squads {
            let code = baseClub(clubID)?.code ?? clubID
            for p in squad { playerNames[p.id] = "\(p.displayShortName) (\(code))" }
        }
        let userPlayerIDs = Set(career.userSquad.map(\.id))
        let mono = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .medium)
        let monoBold = UIFont.monospacedSystemFont(ofSize: 11.5, weight: .heavy)
        let tableText = NSMutableAttributedString()
        func appendLine(_ line: String, color: UIColor = VeloraTheme.warmIvory, bold: Bool = false) {
            tableText.append(NSAttributedString(string: line + "\n", attributes: [.font: bold ? monoBold : mono, .foregroundColor: color]))
        }
        func col(_ s: String, _ width: Int, right: Bool = false) -> String {
            let t = s.count > width ? String(s.prefix(width)) : s
            let fill = String(repeating: " ", count: max(0, width - t.count))
            return right ? fill + t : t + fill
        }
        appendLine(col("#", 3) + col(txt("career.table"), 17) + col("P", 3, right: true) + col("W", 3, right: true)
                   + col("D", 3, right: true) + col("L", 3, right: true) + col("GD", 5, right: true) + col("PTS", 5, right: true),
                   color: VeloraTheme.burnishedCopper, bold: true)
        // Long club names are shortened the way printed tables do it, so the columns stay aligned
        func tableName(_ full: String) -> String {
            guard full.count > 17 else { return full }
            return full.replacingOccurrences(of: " Athletic", with: " Ath.")
                .replacingOccurrences(of: " United", with: " Utd")
                .replacingOccurrences(of: " Rovers", with: " Rov.")
        }
        for (i, row) in season.table().enumerated() {
            let name = tableName(baseClub(row.clubID)?.name ?? row.clubID)
            let gd = row.goalDifference > 0 ? "+\(row.goalDifference)" : "\(row.goalDifference)"
            let isUser = row.clubID == career.clubID
            appendLine(col("\(i + 1)", 3) + col(name, 17) + col("\(row.played)", 3, right: true) + col("\(row.won)", 3, right: true)
                       + col("\(row.drawn)", 3, right: true) + col("\(row.lost)", 3, right: true) + col(gd, 5, right: true)
                       + col("\(row.points)", 5, right: true),
                       color: isUser ? VeloraTheme.brightCopper : VeloraTheme.warmIvory, bold: isUser)
        }
        let scorers = season.topScorers(limit: 5)
        if !scorers.isEmpty {
            appendLine("")
            appendLine(txt("career.top_scorers"), color: VeloraTheme.burnishedCopper, bold: true)
            for s in scorers {
                let mine = userPlayerIDs.contains(s.playerID)
                appendLine(col("\(s.goals)", 3) + (playerNames[s.playerID] ?? s.playerID),
                           color: mine ? VeloraTheme.brightCopper : VeloraTheme.warmIvory, bold: mine)
            }
        }
        let tableLabel = UILabel()
        tableLabel.numberOfLines = 0
        tableLabel.attributedText = tableText
        let (tableScroll, tableStack) = makeScrollingList()
        tableStack.addArrangedSubview(tableLabel)
        card.addSubview(tableScroll)

        // Right column: club status, next fixture and actions
        let position = season.position(of: career.clubID)
        var lines: [String] = []
        lines.append("\(txt("career.round")) \(min(season.currentRound + 1, season.totalRounds))/\(season.totalRounds) • \(txt("career.position")) \(ordinal(position))")
        lines.append("\(txt("career.budget")) \(formatCredits(career.budget)) • \(txt("career.morale")) \(Int((career.morale * 100).rounded()))%")
        lines.append("\(txt("career.objective")): \(ordinal(career.objectivePosition)) • \(txt("career.titles")) \(career.leagueTitles)")
        let form = careerForm(career)
        if !form.isEmpty {
            lines.append("\(txt("career.form")): \(form)")
        }
        let nextFixture = season.userFixtureThisRound
        if let fx = nextFixture {
            let isHome = fx.homeClubID == career.clubID
            let oppID = isHome ? fx.awayClubID : fx.homeClubID
            lines.append("\(txt("career.next_fixture")): \(baseClub(oppID)?.name ?? oppID) (\(txt(isHome ? "career.home" : "career.away")))")
        } else if season.isComplete {
            lines.append("\(txt("career.season_over")) • \(ordinal(position))")
        }
        if let last = career.history.last {
            lines.append("\(txt("career.season")) \(last.seasonNumber): \(ordinal(last.finalPosition)) • \(txt(last.objectiveMet ? "career.objective_met" : "career.objective_missed"))")
        }
        let info = UILabel()
        info.numberOfLines = 0
        info.font = VeloraTheme.titleFont(size: 13, weight: .semibold)
        info.textColor = VeloraTheme.warmIvory
        info.text = lines.joined(separator: "\n")

        let badge = UIImageView(image: VeloraBadgeRenderer.renderClubBadge(club: userBase, size: CGSize(width: 96, height: 96)))
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 52),
            badge.heightAnchor.constraint(equalToConstant: 52)
        ])
        let headerRow = UIStackView(arrangedSubviews: [badge, info])
        headerRow.axis = .horizontal
        headerRow.spacing = 12
        headerRow.alignment = .center

        let actions = UIStackView()
        actions.axis = .vertical
        actions.spacing = 8

        if let fx = nextFixture, let opp = baseClub(fx.homeClubID == career.clubID ? fx.awayClubID : fx.homeClubID) {
            let playBtn = makeFittingButton("\(txt("career.play_next")): \(userBase.code) vs \(opp.code)", primary: true)
            playBtn.addAction(UIAction { [weak self] _ in self?.startCareerFixture(fx) }, for: .touchUpInside)
            actions.addArrangedSubview(playBtn)
        }

        let secondary = UIStackView()
        secondary.axis = .horizontal
        secondary.spacing = 8
        secondary.distribution = .fillEqually
        if season.isComplete {
            let nextSeasonBtn = makeFittingButton(txt("career.next_season"), primary: true)
            nextSeasonBtn.addAction(UIAction { [weak self] _ in
                guard let self = self, var c = self.careerState else { return }
                let summary = c.startNextSeasonIfComplete()
                self.careerState = c
                self.saveCareerAndEvents()
                self.openCareerHubModal()
                if let s = summary {
                    let verdict = self.txt(s.objectiveMet ? "career.objective_met" : "career.objective_missed")
                    self.presentBannerNotice("\(self.txt("career.season")) \(s.seasonNumber): \(self.ordinal(s.finalPosition)) • \(verdict) • +\(self.formatCredits(s.prizeMoney))")
                }
            }, for: .touchUpInside)
            actions.addArrangedSubview(nextSeasonBtn)
        } else {
            let simBtn = makeFittingButton(txt("career.simulate"), primary: false)
            simBtn.addAction(UIAction { [weak self] _ in
                guard let self = self, var c = self.careerState else { return }
                let fixtureID = c.season.userFixtureThisRound?.id
                c.simulateRound()
                self.careerState = c
                self.saveCareerAndEvents()
                self.openCareerHubModal()
                if let id = fixtureID, let f = c.season.fixtures.first(where: { $0.id == id }),
                   let hg = f.homeGoals, let ag = f.awayGoals {
                    let hc = self.baseClub(f.homeClubID)?.code ?? f.homeClubID
                    let ac = self.baseClub(f.awayClubID)?.code ?? f.awayClubID
                    self.presentBannerNotice("\(self.txt("career.round")) \(f.round + 1): \(hc) \(hg) - \(ag) \(ac)")
                }
            }, for: .touchUpInside)
            secondary.addArrangedSubview(simBtn)
        }
        let squadBtn = makeFittingButton(txt("career.squad"), primary: false)
        squadBtn.addAction(UIAction { [weak self] _ in self?.openCareerSquadModal() }, for: .touchUpInside)
        let transfersBtn = makeFittingButton(txt("career.transfers"), primary: false)
        transfersBtn.addAction(UIAction { [weak self] _ in self?.openTransferMarketModal() }, for: .touchUpInside)
        secondary.addArrangedSubview(squadBtn)
        secondary.addArrangedSubview(transfersBtn)
        actions.addArrangedSubview(secondary)

        // Starting over discards the save, so it needs a second tap
        let newCareerBtn = makeFittingButton(txt("career.new"), primary: false)
        let confirm = TwoTapConfirmState()
        newCareerBtn.addAction(UIAction { [weak self, weak newCareerBtn] _ in
            guard let self = self, let btn = newCareerBtn else { return }
            guard confirm.arm(key: "new_career", button: btn, confirmTitle: "\(self.txt("transfers.confirm")): \(self.txt("career.new"))") else { return }
            self.careerState = nil
            self.persistence.store.removeData(forKey: "manager_career")
            self.presentCareerStartModal()
        }, for: .touchUpInside)
        actions.addArrangedSubview(newCareerBtn)

        let rightColumn = UIStackView(arrangedSubviews: [headerRow, actions])
        rightColumn.translatesAutoresizingMaskIntoConstraints = false
        rightColumn.axis = .vertical
        rightColumn.spacing = 14
        card.addSubview(rightColumn)

        NSLayoutConstraint.activate([
            tableScroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 50),
            tableScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            tableScroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            tableScroll.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: 0.47),

            rightColumn.topAnchor.constraint(equalTo: card.topAnchor, constant: 50),
            rightColumn.leadingAnchor.constraint(equalTo: tableScroll.trailingAnchor, constant: 18),
            rightColumn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            rightColumn.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -14)
        ])
    }

    private func presentCareerStartModal() {
        let card = makeModalCard(title: txt("career.title"))
        let badge = UIImageView()
        badge.translatesAutoresizingMaskIntoConstraints = false
        badge.contentMode = .scaleAspectFit
        let nameLabel = UILabel()
        nameLabel.font = VeloraTheme.titleFont(size: 18, weight: .heavy)
        nameLabel.textColor = VeloraTheme.warmIvory
        nameLabel.numberOfLines = 2
        let intro = UILabel()
        intro.text = txt("career.intro")
        intro.font = VeloraTheme.titleFont(size: 13, weight: .medium)
        intro.textColor = VeloraTheme.mutedIvory
        intro.numberOfLines = 0

        func refreshClubPreview() {
            let c = clubs[userSelectedClubIndex]
            badge.image = VeloraBadgeRenderer.renderClubBadge(club: c)
            let ovr = Int(QuickResultSimulator.strength(ofSquad: c.roster).rounded())
            nameLabel.text = "\(c.name)\n\(c.defaultTactics.formation.rawValue) • OVR \(ovr) • \(c.stadiumName)"
        }
        refreshClubPreview()

        let cycleBtn = makeFittingButton("◀ \(txt("career.pick_club")) ▶", primary: false)
        cycleBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.userSelectedClubIndex = (self.userSelectedClubIndex + 1) % self.clubs.count
            refreshClubPreview()
            self.applyLocalizationAndSettings()
        }, for: .touchUpInside)

        let startBtn = makeFittingButton(txt("career.start"), primary: true)
        startBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            self.careerState = ManagerCareerState.start(
                clubID: self.clubs[self.userSelectedClubIndex].id,
                clubs: self.clubs,
                seed: UInt64(Date().timeIntervalSince1970 * 1000) | 1
            )
            self.saveCareerAndEvents()
            self.openCareerHubModal()
        }, for: .touchUpInside)

        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: 96),
            badge.heightAnchor.constraint(equalToConstant: 96)
        ])
        let textStack = UIStackView(arrangedSubviews: [nameLabel, intro])
        textStack.axis = .vertical
        textStack.spacing = 8
        let topRow = UIStackView(arrangedSubviews: [badge, textStack])
        topRow.axis = .horizontal
        topRow.spacing = 18
        topRow.alignment = .center
        let buttonRow = UIStackView(arrangedSubviews: [cycleBtn, startBtn])
        buttonRow.axis = .horizontal
        buttonRow.spacing = 12
        buttonRow.distribution = .fillEqually
        let root = UIStackView(arrangedSubviews: [topRow, buttonRow])
        root.translatesAutoresizingMaskIntoConstraints = false
        root.axis = .vertical
        root.spacing = 22
        card.addSubview(root)
        NSLayoutConstraint.activate([
            root.topAnchor.constraint(equalTo: card.topAnchor, constant: 60),
            root.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            root.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),
            root.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -18)
        ])
    }

    /// League fixtures always put the user's club on engine side 0 (the touch-controlled team); when the user is
    /// the away side the score is swapped back before it is recorded.
    private func startCareerFixture(_ fixture: LeagueFixture) {
        guard let career = careerState, let userBase = baseClub(career.clubID) else { return }
        let userIsAway = fixture.awayClubID == career.clubID
        guard let oppBase = baseClub(userIsAway ? fixture.homeClubID : fixture.awayClubID) else { return }
        let userClub = career.club(userBase)
        let oppClub = career.club(oppBase)
        if let idx = clubs.firstIndex(where: { $0.id == career.clubID }) {
            userSelectedClubIndex = idx
        }
        startMatchSession(mode: .fullMatch11v11, homeClub: userClub, awayClub: oppClub,
                          leagueFixtureID: fixture.id, userIsAway: userIsAway)
    }

    /// Career Squad & Formation modal: switch formation or tap two players to swap starters and bench substitutes.
    private func openCareerSquadModal(selectedPlayerID: String? = nil) {
        guard let career = careerState, let userBase = baseClub(career.clubID) else {
            presentCareerStartModal()
            return
        }
        let formation = career.userFormation
        let squad = career.userSquad
        let ovr = Int(QuickResultSimulator.strength(ofSquad: squad).rounded())
        let card = makeModalCard(title: "\(txt("career.squad")) • \(userBase.name) • \(formation.rawValue) • OVR \(ovr)")

        let hintLbl = UILabel()
        hintLbl.translatesAutoresizingMaskIntoConstraints = false
        hintLbl.text = txt("career.squad_hint")
        hintLbl.font = VeloraTheme.titleFont(size: 11.5, weight: .medium)
        hintLbl.textColor = VeloraTheme.mutedIvory

        let formBtn = VeloraTheme.makeCompactNavButton(title: "\(txt("tactics.formation")): \(formation.rawValue) ▶")
        formBtn.translatesAutoresizingMaskIntoConstraints = false
        formBtn.addAction(UIAction { [weak self] _ in
            guard let self = self, var c = self.careerState else { return }
            let all = FormationID.allCases
            let nextIdx = ((all.firstIndex(of: c.userFormation) ?? 0) + 1) % all.count
            c.setUserFormation(all[nextIdx])
            self.careerState = c
            self.saveCareerAndEvents()
            self.openCareerSquadModal()
        }, for: .touchUpInside)

        let (starterScroll, starterStack) = makeScrollingList(spacing: 4)
        let (benchScroll, benchStack) = makeScrollingList(spacing: 4)
        let starterHeader = makeSectionLabel(txt("career.starters"))
        let benchHeader = makeSectionLabel("\(txt("career.bench")) (\(max(0, squad.count - 11)))")
        let anchors = formation.anchors

        func makePlayerRowButton(player: PlayerDefinition, prefix: String) -> UIButton {
            let pOvr = player.attributes.overall(for: player.primaryPosition)
            let isPicked = (selectedPlayerID == player.id)
            let title = "\(isPicked ? "▶ " : "")\(prefix) #\(player.shirtNumber) \(player.displayShortName) • \(player.primaryPosition.rawValue) \(pOvr)"
            let btn = makeListButton(title)
            if isPicked {
                btn.layer.borderColor = VeloraTheme.brightCopper.cgColor
                btn.layer.borderWidth = 1.6
            }
            let pid = player.id
            btn.addAction(UIAction { [weak self] _ in
                guard let self = self else { return }
                if let firstID = selectedPlayerID {
                    if firstID == pid {
                        self.openCareerSquadModal(selectedPlayerID: nil)
                        return
                    }
                    guard var c = self.careerState else { return }
                    if c.swapUserSquadPlayers(playerAID: firstID, playerBID: pid) {
                        self.careerState = c
                        self.saveCareerAndEvents()
                        self.openCareerSquadModal(selectedPlayerID: nil)
                        self.presentBannerNotice(self.txt("career.swapped"))
                    } else {
                        self.openCareerSquadModal(selectedPlayerID: nil)
                        self.presentBannerNotice(self.txt("career.gk_slot_locked"))
                    }
                } else {
                    self.openCareerSquadModal(selectedPlayerID: pid)
                }
            }, for: .touchUpInside)
            return btn
        }

        for (i, p) in squad.prefix(11).enumerated() {
            let slotRole = i < anchors.count ? anchors[i].slotRole.rawValue : p.primaryPosition.rawValue
            starterStack.addArrangedSubview(makePlayerRowButton(player: p, prefix: "[\(slotRole)]"))
        }
        for p in squad.dropFirst(11) {
            benchStack.addArrangedSubview(makePlayerRowButton(player: p, prefix: "[SUB]"))
        }

        let backBtn = VeloraTheme.makeCompactNavButton(title: "◀ \(txt("home.career"))")
        backBtn.translatesAutoresizingMaskIntoConstraints = false
        backBtn.addAction(UIAction { [weak self] _ in self?.openCareerHubModal() }, for: .touchUpInside)

        for v in [hintLbl, formBtn, starterHeader, benchHeader, starterScroll, benchScroll, backBtn] as [UIView] {
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            hintLbl.topAnchor.constraint(equalTo: card.topAnchor, constant: 46),
            hintLbl.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            hintLbl.trailingAnchor.constraint(lessThanOrEqualTo: formBtn.leadingAnchor, constant: -10),

            formBtn.centerYAnchor.constraint(equalTo: hintLbl.centerYAnchor),
            formBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),

            starterHeader.topAnchor.constraint(equalTo: formBtn.bottomAnchor, constant: 8),
            starterHeader.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            starterScroll.topAnchor.constraint(equalTo: starterHeader.bottomAnchor, constant: 5),
            starterScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            starterScroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            starterScroll.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: 0.5, constant: -28),

            benchHeader.topAnchor.constraint(equalTo: formBtn.bottomAnchor, constant: 8),
            benchHeader.leadingAnchor.constraint(equalTo: benchScroll.leadingAnchor),
            benchScroll.topAnchor.constraint(equalTo: benchHeader.bottomAnchor, constant: 5),
            benchScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            benchScroll.bottomAnchor.constraint(equalTo: backBtn.topAnchor, constant: -8),
            benchScroll.widthAnchor.constraint(equalTo: starterScroll.widthAnchor),

            backBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            backBtn.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
    }

    // 8. Transfer Market (buy from AI clubs, sell to the club with the most room)

    private func openTransferMarketModal() {
        guard let career = careerState else {
            presentCareerStartModal()
            return
        }
        let card = makeModalCard(title: "\(txt("transfers.market")) • \(txt("career.budget")) \(formatCredits(career.budget))")
        let confirm = TwoTapConfirmState()
        let (marketScroll, marketStack) = makeScrollingList(spacing: 5)
        let (squadScroll, squadStack) = makeScrollingList(spacing: 5)
        let marketHeader = makeSectionLabel(txt("transfers.market"))
        let squadHeader = makeSectionLabel("\(txt("transfers.squad")) (\(career.userSquad.count))")

        func playerLine(_ p: PlayerDefinition) -> String {
            "\(p.primaryPosition.rawValue) \(p.attributes.overall(for: p.primaryPosition)) • \(p.displayShortName)"
        }

        for listing in career.transferMarket(limit: 14) {
            let code = baseClub(listing.fromClubID)?.code ?? listing.fromClubID
            let title = "\(txt("transfers.buy")) \(formatCredits(listing.fee)) • \(playerLine(listing.player)) (\(code))"
            let btn = makeListButton(title)
            if listing.fee > career.budget {
                btn.alpha = 0.5
            }
            let playerID = listing.player.id
            let name = listing.player.displayShortName
            btn.addAction(UIAction { [weak self, weak btn] _ in
                guard let self = self, let btn = btn else { return }
                guard confirm.arm(key: "buy:\(playerID)", button: btn, confirmTitle: "\(self.txt("transfers.confirm")) • \(title)") else { return }
                self.performTransfer(buy: true, playerID: playerID, name: name)
            }, for: .touchUpInside)
            marketStack.addArrangedSubview(btn)
        }

        let positionOrder = PlayerPositionGroup.allCases
        let squadSorted = career.userSquad.sorted { a, b in
            let ia = positionOrder.firstIndex(of: a.primaryPosition) ?? 0
            let ib = positionOrder.firstIndex(of: b.primaryPosition) ?? 0
            if ia != ib { return ia < ib }
            return a.attributes.overall(for: a.primaryPosition) > b.attributes.overall(for: b.primaryPosition)
        }
        for p in squadSorted {
            let value = Int(Float(ManagerCareerState.marketValue(of: p)) * 0.9)
            let title = "\(txt("transfers.sell")) \(formatCredits(value)) • \(playerLine(p))\(p.isStarter ? " • XI" : "")"
            let btn = makeListButton(title)
            let playerID = p.id
            let name = p.displayShortName
            btn.addAction(UIAction { [weak self, weak btn] _ in
                guard let self = self, let btn = btn else { return }
                guard confirm.arm(key: "sell:\(playerID)", button: btn, confirmTitle: "\(self.txt("transfers.confirm")) • \(title)") else { return }
                self.performTransfer(buy: false, playerID: playerID, name: name)
            }, for: .touchUpInside)
            squadStack.addArrangedSubview(btn)
        }

        let backBtn = VeloraTheme.makeCompactNavButton(title: "◀ \(txt("home.career"))")
        backBtn.addAction(UIAction { [weak self] _ in self?.openCareerHubModal() }, for: .touchUpInside)

        for v in [marketHeader, squadHeader, marketScroll, squadScroll, backBtn] as [UIView] {
            card.addSubview(v)
        }
        NSLayoutConstraint.activate([
            marketHeader.topAnchor.constraint(equalTo: card.topAnchor, constant: 50),
            marketHeader.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            marketScroll.topAnchor.constraint(equalTo: marketHeader.bottomAnchor, constant: 6),
            marketScroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            marketScroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14),
            marketScroll.widthAnchor.constraint(equalTo: card.widthAnchor, multiplier: 0.5, constant: -28),

            squadHeader.topAnchor.constraint(equalTo: card.topAnchor, constant: 50),
            squadHeader.leadingAnchor.constraint(equalTo: squadScroll.leadingAnchor),
            squadScroll.topAnchor.constraint(equalTo: squadHeader.bottomAnchor, constant: 6),
            squadScroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            squadScroll.bottomAnchor.constraint(equalTo: backBtn.topAnchor, constant: -8),
            squadScroll.widthAnchor.constraint(equalTo: marketScroll.widthAnchor),

            backBtn.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            backBtn.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
    }

    private func performTransfer(buy: Bool, playerID: String, name: String) {
        guard var career = careerState else { return }
        let message: String
        do {
            if buy {
                try career.buy(playerID: playerID)
                message = "\(txt("transfers.done_in")): \(name)"
            } else {
                let fee = try career.sell(playerID: playerID)
                message = "\(txt("transfers.done_out")): \(name) +\(formatCredits(fee))"
            }
            careerState = career
            saveCareerAndEvents()
        } catch let error as CareerError {
            switch error {
            case .insufficientBudget: message = txt("transfers.no_money")
            case .squadFull: message = txt("transfers.squad_full")
            case .squadTooSmall: message = txt("transfers.squad_small")
            case .lastGoalkeeper: message = txt("transfers.last_gk")
            case .notFound, .sellerSquadTooSmall, .seasonFinished: message = txt("transfers.unavailable")
            }
        } catch {
            message = txt("transfers.unavailable")
        }
        openTransferMarketModal()
        presentBannerNotice(message)
    }

    // 9. Offline Event Challenges (scenario starts with star rewards)

    @objc private func openEventsModal() {
        guard clubs.count >= 2 else { return }
        let userClub = clubs[userSelectedClubIndex]
        let totalStars = VeloraEventCatalog.challenges.reduce(0) { $0 + $1.rewardStars }
        let card = makeModalCard(title: "\(txt("events.title")) • ★ \(eventProgress.stars)/\(totalStars) • \(userClub.name)")
        let (scroll, stack) = makeScrollingList(spacing: 8)
        card.addSubview(scroll)

        for challenge in VeloraEventCatalog.challenges {
            guard let opponent = challenge.resolveOpponent(userClubID: userClub.id, clubs: clubs) else { continue }
            let text = localizedChallenge(challenge)
            let done = eventProgress.isCompleted(challenge.id)
            let label = UILabel()
            label.numberOfLines = 0 // French and Arabic briefs can need a third line
            let attributed = NSMutableAttributedString(
                string: "\(done ? "✓ " : "")\(text.title)  \(String(repeating: "★", count: challenge.rewardStars))\n",
                attributes: [.font: VeloraTheme.titleFont(size: 14, weight: .heavy),
                             .foregroundColor: done ? VeloraTheme.brightCopper : VeloraTheme.warmIvory]
            )
            attributed.append(NSAttributedString(
                string: "\(text.brief)  •  vs \(opponent.code)  •  \(challenge.difficulty.rawValue)",
                attributes: [.font: VeloraTheme.titleFont(size: 11.5, weight: .medium), .foregroundColor: VeloraTheme.mutedIvory]
            ))
            label.attributedText = attributed

            let playBtn = done
                ? VeloraTheme.makeCompactNavButton(title: txt("events.replay"))
                : VeloraTheme.makePrimaryCopperButton(title: txt("events.play"))
            playBtn.setContentHuggingPriority(.required, for: .horizontal)
            playBtn.setContentCompressionResistancePriority(.required, for: .horizontal)
            playBtn.addAction(UIAction { [weak self] _ in
                self?.startMatchSession(mode: .fullMatch11v11, homeClub: userClub, awayClub: opponent, challenge: challenge)
            }, for: .touchUpInside)

            let row = UIStackView(arrangedSubviews: [label, playBtn])
            row.axis = .horizontal
            row.spacing = 12
            row.alignment = .center
            row.isLayoutMarginsRelativeArrangement = true
            row.layoutMargins = UIEdgeInsets(top: 6, left: 10, bottom: 6, right: 6)
            row.backgroundColor = UIColor.white.withAlphaComponent(0.04)
            row.layer.cornerRadius = 6
            stack.addArrangedSubview(row)
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 50),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 20),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -20),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -14)
        ])
    }

    private func restartActiveMatch() {
        guard let eng = matchEngine else { return }
        startMatchSession(mode: eng.mode, homeClub: eng.homeClub, awayClub: eng.awayClub,
                          cupFixtureID: activeCupFixtureID, leagueFixtureID: activeLeagueFixtureID,
                          challenge: activeChallenge, userIsAway: activeFixtureUserIsAway)
    }

    // 6. Settings, Accessibility, Arabic RTL & A12 Telemetry Modal
    @objc private func openSettingsModal() {
        let card = makeModalCard(title: txt("home.settings"))
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        let stack = UIStackView()
        stack.translatesAutoresizingMaskIntoConstraints = false
        stack.axis = .vertical; stack.spacing = 9
        scroll.addSubview(stack)
        card.addSubview(scroll)

        func addCycleSetting(title: String, action: @escaping (UIButton) -> Void) {
            let btn = VeloraTheme.makeCompactNavButton(title: title)
            btn.addAction(UIAction { _ in action(btn) }, for: .touchUpInside)
            stack.addArrangedSubview(btn)
        }

        // Language (English / Français / العربية RTL!)
        addCycleSetting(title: "\(txt("settings.language")): \(settings.language.displayName)") { [weak self] _ in
            guard let self = self else { return }
            let all = AppLanguage.allCases
            self.settings.language = all[((all.firstIndex(of: self.settings.language) ?? 0) + 1) % all.count]
            self.saveUserSettingsAndSquads()
            self.applyLocalizationAndSettings()
            self.openSettingsModal()
        }

        // Match Duration (3 / 5 / 8 min)
        addCycleSetting(title: "\(txt("settings.duration")): \(settings.matchDurationMinutes) min") { [weak self] btn in
            guard let self = self else { return }
            let opts = [3, 5, 8]
            self.settings.matchDurationMinutes = opts[((opts.firstIndex(of: self.settings.matchDurationMinutes) ?? 1) + 1) % opts.count]
            btn.setTitle("\(self.txt("settings.duration")): \(self.settings.matchDurationMinutes) min", for: .normal)
            self.saveUserSettingsAndSquads()
        }

        // Left-Handed Controls Mirror
        addCycleSetting(title: "\(txt("settings.left_handed")): \(settings.leftHandedControls ? "ON" : "OFF")") { [weak self] btn in
            guard let self = self else { return }
            self.settings.leftHandedControls.toggle()
            btn.setTitle("\(self.txt("settings.left_handed")): \(self.settings.leftHandedControls ? "ON" : "OFF")", for: .normal)
            self.saveUserSettingsAndSquads()
            self.applyLocalizationAndSettings()
        }

        // High Contrast & Reduced Motion & 30 FPS Battery Mode
        addCycleSetting(title: "\(txt("settings.high_contrast")): \(settings.highContrastMode ? "ON" : "OFF")") { [weak self] btn in
            guard let self = self else { return }
            self.settings.highContrastMode.toggle()
            btn.setTitle("\(self.txt("settings.high_contrast")): \(self.settings.highContrastMode ? "ON" : "OFF")", for: .normal)
            self.saveUserSettingsAndSquads()
            self.applyLocalizationAndSettings()
        }

        addCycleSetting(title: "\(txt("settings.reduced_motion")): \(settings.reducedMotionMode ? "ON" : "OFF")") { [weak self] btn in
            guard let self = self else { return }
            self.settings.reducedMotionMode.toggle()
            btn.setTitle("\(self.txt("settings.reduced_motion")): \(self.settings.reducedMotionMode ? "ON" : "OFF")", for: .normal)
            self.saveUserSettingsAndSquads()
            self.applyLocalizationAndSettings()
        }

        addCycleSetting(title: "\(txt("settings.battery_30fps")): \(settings.batterySaver30FPS ? "30 FPS" : "60 FPS")") { [weak self] btn in
            guard let self = self else { return }
            self.settings.batterySaver30FPS.toggle()
            btn.setTitle("\(self.txt("settings.battery_30fps")): \(self.settings.batterySaver30FPS ? "30 FPS" : "60 FPS")", for: .normal)
            self.saveUserSettingsAndSquads()
            self.applyLocalizationAndSettings()
        }

        // Crowd Density & Shadows
        addCycleSetting(title: "Crowd & Contact Shadows: Tier \(settings.crowdDensityTier) / Shadows \(settings.shadowsEnabled ? "ON" : "OFF")") { [weak self] btn in
            guard let self = self else { return }
            self.settings.crowdDensityTier = (self.settings.crowdDensityTier + 1) % 3
            if self.settings.crowdDensityTier == 0 { self.settings.shadowsEnabled.toggle() }
            btn.setTitle("Crowd & Contact Shadows: Tier \(self.settings.crowdDensityTier) / Shadows \(self.settings.shadowsEnabled ? "ON" : "OFF")", for: .normal)
            self.saveUserSettingsAndSquads()
            self.applyLocalizationAndSettings()
        }

        // Sliders: Stick Dead Zone, Control Opacity, Pitch Audio, Impulse Haptics
        func addSettingSlider(title: String, minV: Float, maxV: Float, val: Float, changed: @escaping (Float) -> Void) {
            let row = UIStackView(); row.axis = .horizontal; row.spacing = 10
            let lbl = UILabel(); lbl.text = title; lbl.font = VeloraTheme.titleFont(size: 12, weight: .semibold); lbl.textColor = VeloraTheme.warmIvory
            lbl.widthAnchor.constraint(equalToConstant: 190).isActive = true
            let s = UISlider(); s.minimumValue = minV; s.maximumValue = maxV; s.value = val; s.minimumTrackTintColor = VeloraTheme.burnishedCopper
            s.addAction(UIAction { [weak self] act in
                guard let sl = act.sender as? UISlider, let self = self else { return }
                changed(sl.value)
                self.saveUserSettingsAndSquads()
                self.applyLocalizationAndSettings()
            }, for: .valueChanged)
            row.addArrangedSubview(lbl); row.addArrangedSubview(s)
            stack.addArrangedSubview(row)
        }

        addSettingSlider(title: txt("settings.dead_zone"), minV: 0.05, maxV: 0.25, val: settings.stickDeadZone) { [weak self] v in self?.settings.stickDeadZone = v }
        addSettingSlider(title: txt("settings.opacity"), minV: 0.35, maxV: 1.00, val: settings.controlOpacity) { [weak self] v in self?.settings.controlOpacity = v }
        addSettingSlider(title: txt("settings.sfx_volume"), minV: 0.00, maxV: 1.00, val: settings.crowdAndPitchVolume) { [weak self] v in self?.settings.crowdAndPitchVolume = v }
        addSettingSlider(title: txt("settings.haptics"), minV: 0.00, maxV: 1.00, val: settings.hapticsIntensity) { [weak self] v in self?.settings.hapticsIntensity = v }

        // Live A12 Hardware Telemetry Summary Line (Copyable JSON for 20-Min Soak Gate!)
        if let summary = renderer?.telemetry.buildSummary() {
            let diagStr = String(
                format: "Telemetry [%@ • iOS %@ • Thermal: %@] Res: %@ | p50: %.2fms p95: %.2fms p99: %.2fms | Drops: %d | Peak RAM: %.1fMB | Touch->Motion: %.1fms",
                summary.deviceHardwareModel, summary.osVersion, summary.thermalState, summary.activeInternalResolution,
                summary.frameTimeP50Ms, summary.frameTimeP95Ms, summary.frameTimeP99Ms,
                summary.droppedFramesOverBudget, summary.peakResidentMemoryMB, summary.avgTouchToMotionLatencyMs
            )
            let copyTelemetryBtn = VeloraTheme.makeCompactNavButton(title: diagStr)
            copyTelemetryBtn.titleLabel?.numberOfLines = 2
            copyTelemetryBtn.titleLabel?.font = UIFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
            copyTelemetryBtn.addAction(UIAction { [weak self] _ in
                if let data = try? JSONEncoder().encode(summary), let json = String(data: data, encoding: .utf8) {
                    UIPasteboard.general.string = json
                    self?.presentBannerNotice("Telemetry JSON copied to clipboard")
                }
            }, for: .touchUpInside)
            stack.addArrangedSubview(copyTelemetryBtn)
        }

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: card.topAnchor, constant: 48),
            scroll.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 22),
            scroll.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -22),
            scroll.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

            stack.topAnchor.constraint(equalTo: scroll.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: scroll.trailingAnchor),
            stack.widthAnchor.constraint(equalTo: scroll.widthAnchor)
        ])
    }

    // MARK: - App Interruption, Background Save & Resume

    private func observeApplicationInterruptions() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.saveUserSettingsAndSquads()
            if let eng = self.matchEngine {
                self.isMatchPaused = true
                let snap = PersistedMatchResumeState(
                    modeIdentifier: eng.mode.identifierString,
                    homeClubID: eng.homeClub.id,
                    awayClubID: eng.awayClub.id,
                    homeGoals: eng.stats[0].goals,
                    awayGoals: eng.stats[1].goals,
                    halfNumber: eng.halfNumber,
                    elapsedSeconds: eng.elapsedMatchSeconds,
                    activeCupFixtureID: self.activeCupFixtureID
                )
                try? self.persistence.saveCodable(snap, key: "interrupted_match")
            }
            self.acoustics.pauseForAppBackground()
        }

        nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            self.acoustics.resumeFromAppForeground()
            if self.matchEngine != nil && self.isMatchPaused && self.activeModalContainer == nil {
                self.handlePauseTapped()
            }
        }
    }
}

// MARK: - iOS 18 Application & Scene Entry Point

@main
public final class VeloraAppDelegate: UIResponder, UIApplicationDelegate {
    public var window: UIWindow?

    public func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if #available(iOS 13.0, *) {
            // SceneDelegate manages window
        } else {
            let win = UIWindow(frame: UIScreen.main.bounds)
            win.rootViewController = VeloraMainViewController()
            win.makeKeyAndVisible()
            self.window = win
        }
        return true
    }

    public func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let cfg = UISceneConfiguration(name: "Default Configuration", sessionRole: connectingSceneSession.role)
        cfg.delegateClass = VeloraSceneDelegate.self
        return cfg
    }

    public func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        .landscape
    }
}

public final class VeloraSceneDelegate: UIResponder, UIWindowSceneDelegate {
    public var window: UIWindow?

    public func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let win = UIWindow(windowScene: windowScene)
        win.rootViewController = VeloraMainViewController()
        win.makeKeyAndVisible()
        self.window = win
    }
}
#endif
