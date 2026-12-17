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
            for second in [3.0, 6.0, 9.0, 12.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + second) { [weak self] in
                    guard let engine = self?.matchEngine else { print("VELORA_HEARTBEAT no-engine"); return }
                    let b = engine.ball.position
                    print(String(format: "VELORA_HEARTBEAT t=%.0fs clock=%.1fs phase=%@ ball=(%.1f,%.1f,%.2f) score=%ld-%ld",
                                 second, engine.elapsedMatchSeconds, "\(engine.phase)", b.x, b.y, b.z,
                                 engine.stats[0].goals, engine.stats[1].goals))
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
    }

    private func saveUserSettingsAndSquads() {
        try? persistence.saveCodable(settings, key: "user_settings")
        try? persistence.saveCodable(clubs, key: "user_clubs_tactics")
        if let cup = cupState {
            try? persistence.saveCodable(cup, key: "knockout_cup")
        }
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
            playPrimaryButton.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24)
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
        cupFixtureID: String? = nil
    ) {
        dismissActiveModal()
        self.activeCupFixtureID = cupFixtureID
        self.isMatchPaused = false
        self.lastObservedEventCount = 0
        self.slowMoCycleIndex = 0

        let engine = MatchEngine(
            mode: mode,
            homeClub: homeClub,
            awayClub: awayClub,
            skillMoves: skillMoves,
            difficulty: settings.difficulty,
            humanControlledTeams: [0],
            weather: settings.weather,
            matchDurationMinutes: settings.matchDurationMinutes,
            seed: UInt64(Date().timeIntervalSince1970 * 1000) ^ 0x56454C4F5241
        )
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
    }

    private func exitMatchToHome() {
        dismissActiveModal()
        acoustics.stopMatchAmbience()
        persistence.store.removeData(forKey: "interrupted_match")
        matchEngine = nil
        activeCupFixtureID = nil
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
        // Save Knockout Cup progress immediately after each result!
        if let fixID = activeCupFixtureID, var cup = cupState {
            let clubsMap = Dictionary(uniqueKeysWithValues: clubs.map { ($0.id, $0) })
            cup.recordResultAndAdvanceRound(
                fixtureID: fixID,
                homeGoals: engine.stats[0].goals,
                awayGoals: engine.stats[1].goals,
                homePenalties: engine.shootout?.homeScored,
                awayPenalties: engine.shootout?.awayScored,
                clubsByID: clubsMap
            )
            self.cupState = cup
            try? persistence.saveCodable(cup, key: "knockout_cup")
        }
        presentPostMatchStatsModal(engine: engine)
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
            guard let self = self, let eng = self.matchEngine else { return }
            self.startMatchSession(mode: eng.mode, homeClub: eng.homeClub, awayClub: eng.awayClub, cupFixtureID: self.activeCupFixtureID)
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
            playTieBtn.addAction(UIAction { [weak self] _ in
                self?.startMatchSession(mode: .fullMatch11v11, homeClub: hc, awayClub: ac, cupFixtureID: nextTie.id)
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
        preview.starters = club.roster.filter(\.isStarter)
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
                            preview.starters = self.clubs[self.userSelectedClubIndex].roster.filter(\.isStarter)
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
    private func presentPostMatchStatsModal(engine: MatchEngine) {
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

        if activeCupFixtureID == nil {
            let rematchBtn = VeloraTheme.makeCompactNavButton(title: txt("stats.rematch"))
            rematchBtn.addAction(UIAction { [weak self] _ in
                self?.startMatchSession(mode: engine.mode, homeClub: engine.homeClub, awayClub: engine.awayClub)
            }, for: .touchUpInside)
            btnRow.addArrangedSubview(rematchBtn)
        }

        let contBtn = VeloraTheme.makePrimaryCopperButton(title: txt("stats.continue"))
        contBtn.addAction(UIAction { [weak self] _ in
            guard let self = self else { return }
            let wasCup = (self.activeCupFixtureID != nil)
            self.exitMatchToHome()
            if wasCup {
                self.openCupBracketModal()
            }
        }, for: .touchUpInside)
        btnRow.addArrangedSubview(contBtn)
        card.addSubview(btnRow)

        NSLayoutConstraint.activate([
            tableStack.topAnchor.constraint(equalTo: card.topAnchor, constant: 54),
            tableStack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 28),
            tableStack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -28),

            btnRow.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),
            btnRow.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -24)
        ])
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
