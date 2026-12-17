# VELORA • Football in Motion

**VELORA** is an original, offline 3D mobile football game engineered in **Swift, Metal, MetalKit, CoreHaptics, AVAudioEngine, and a lightweight UIKit overlay** for **landscape iPhone XS Max (A12 Bionic), iOS 18.0+, `arm64`**.

---

## Key Engineering Highlights

- **Decoupled 60 Hz Platform-Independent Simulation (`VeloraCore`)**:
  - Independent 3D ball aerodynamics (`R = 0.11 m`, `m = 0.43 kg`, `g = 9.81 m/s²`, post-critical drag crisis curve, Magnus spin-induced lift, flight & turf spin decay, bottom slip-to-roll friction coupling, wet/dry rolling resistance, off-center strike torque $\Delta\boldsymbol{\omega} = I^{-1}(\mathbf{r}_c \times \mathbf{J})$, and order-independent simultaneous 50/50 contact resolution).
  - Continuous swept sphere-vs-capsule collision detection (CCD) against `0.06 m` cylindrical goalposts/crossbar, moving defender limb capsules, and goalkeeper hands, plus `9 × 6` spring-damped local goal-net patch deformation.
  - Metric athlete biomechanics with separate forward acceleration, hard braking, mandatory braking-plant step on full-speed reversals (`> 4.2 m/s`, `> 115°`), hip yaw rate limiting, lateral jockey (`Contain`), backpedal, ground-matched gait phase, and **analytical 2-bone leg IK** locking stance feet in world space to eliminate foot sliding while clamping pelvis drop (`<= 0.11 m`) and leg reach (cleanly missing unreachable balls).
- **Signature Mechanic — Cushion Turn & 8 Data-Driven Skill Moves**:
  - **Cushion Turn**: Ease off Sprint just before pass reception and angle the left stick (`30°–155°`) across the incoming ball to wrap or chop it into space with the inside or outside foot. Holding sprint or inputting late produces a stiff, contestable heavy touch. Taught via an interactive **3-Pass Cushion Turn Drill** with a timing ring aid that is removed in real matches.
  - **8 Directional Skill Moves** (`Body Feint`, `Stepover`, `Ball Roll`, `Drag Back`, `Roulette`, `Elastico`, `Heel Flick`, `Stop-Turn`): Defined in editable `Resources/Data/skill_moves.json`, mirrored automatically by preferred foot, cancellable strictly before `commitmentTime`, penalized on repeated chains via balance & stamina, with **zero invulnerability frames** and a playable tutorial per move.
- **Five Non-Cheating Delayed-Observation AI Levels**:
  - `Academy (550 ms, 2 options)`, `Club (400 ms, 4 options)`, `Pro (285 ms, 6 options)`, `Elite (200 ms, 9 options)`, and `Master (150 ms, 12 options + rolling opponent wing/central pattern memory)`.
  - AI reads **only** delayed world snapshots from `WorldObservationBuffer`—never raw human touch inputs or future trajectories—under identical physics, speed limits, and referee rules.
- **Complete Progression & Modes**:
  - **First Playable 1v1 Slice** (diagonal pass -> cut inside -> curved finesse shot around keeper in `< 20 s`, Instant Reset, and Slow-Motion `0.5x / 0.25x` Debug Camera with 3D contact markers).
  - **Cushion Turn 3-Pass Drill**, **8 Skill Move Tutorials**, and **3v3 Tactical Scrimmage**.
  - **Full 11v11 Quick Match (friendlies between any of the 16 clubs) & Eight-Club Knockout Cup** (8 clubs drawn from the 16, yours always included) on a `105 × 68 m` pitch (`3 / 5 / 8 min`, two halves, stoppage time, up to 5 substitutions, continuous fatigue, full-ball goal-line technology inside frame, pass-release offside with involvement check, fouls, `3.0 s` referee advantage, yellow/red cards, throw-ins, corners, goal kicks, free kicks, penalties, and ABAB + sudden-death penalty shootouts).
  - **Manager Career**: pick any of the **16 original clubs** and run a league season (home-and-away for up to 10 clubs, a 15-round single round-robin for 16) with a live table, top scorers, form guide, board target set from your squad's strength rank, morale that lifts or drags simulated results, a **Career Squad & Formation editor** (switch formation and swap starters/substitutes before any fixture while keeping the goalkeeper slot protected), a **transfer market** (buy from AI clubs, sell to the club with room; squads 16–25, last keeper protected, two-tap confirm), deterministic **off-season player development**, and prize money + title count rolling into the next season. Play each fixture or simulate the round.
  - **Offline Events**: 12 localized scenario challenges (late comebacks, stoppage miracle, ten men, rain fortress, storm derby, clean sheet, goal feast, hat-trick hunt, Master-level upset & masterclass; 25 total stars) that start the engine mid-match with the right score, clock, weather and red cards, rewarding stars once.
  - **Lineups that respect positions**: starters are placed in the formation slot that fits them; kickoffs after goals and at half-time keep substitutes on, sent-off players off, and carry stamina and bookings (half-time restores 30%).
  - Checksummed `VeloraPersistenceManager` saving Cup, Career and Event progress after every match, handling app interruptions, and safely recovering from corrupted save files.
- **A12 Bionic 60 FPS Metal Renderer & Trilingual UX (`EN / FR / AR` RTL)**:
  - Starts at `1280 × 592` internal 3D resolution with **4× MSAA** (memoryless tile storage) and contrast-adaptive sharpening upscale to native Retina HUD, 3-tier distance LOD, 4-bone GPU vertex skinning, SDF pitch lines + analytical contact shadows, and optional `30 FPS` Battery Saver mode.
  - Players: sculpted 3D heads with `1/7.3` head-to-body proportions, brow/cheekbone/nose/chin/jawline/ear geometry, 3D volumetric per-style hair caps (8 hairstyles with strand/curl/wave shading and club-secondary headbands), muscular athletic torso/deltoids/arms/calves, contoured hands, and `fwidth`-anti-aliased facial detail (eyes, brows, lips, stubble, beards) seeded per player across 3 LODs (`5,800` / `2,660` / `1,306` triangles).
  - Stadium: GPU-instanced seated crowd with per-fan skin/hair variety, waving arms and scarves, club-colour seat rows, animated LED advertising boards, lit roof edges, dugouts and corner flags.
  - Broadcast presentation: a sideline camera that follows play, a front-on close-up of the scorer after goals, an instant replay from behind the goal line, and hard cuts between them.
  - Quality governor measures real CPU and GPU time per frame and only then trims crowd density, shadows and resolution, restoring them when there is headroom.
  - Deep Midnight Blue (`#0A1122`), Warm Ivory (`#F4EFE6`), and Burnished Copper (`#C87544`) UI opening on a live 3D floodlit player tightening a boot, with live formation preview in Squad & Tactics and full **Arabic RTL** menu layout.

---

## Repository Structure

- `Velora.xcodeproj` — Root Xcode project (`Velora` shared scheme, `Velora.app` iOS 18.0+ `arm64` target, `VeloraTests` unit test target)
- `Package.swift` — Swift Package manifest for platform-independent `VeloraCore`, `VeloraBench` CLI, and `VeloraCoreTests`
- `Sources/VeloraCore/` — 60 Hz ball physics, swept CCD, leg IK, Cushion Turn, 8 skill moves, 11v11 laws, 5-level tactical AI, replay & persistence, `CareerLeagueAndEvents.swift` (league calendar & table, manager career, transfers, event challenges, quick-result simulator)
- `Sources/VeloraApp/` — MetalKit 3D renderer, procedural meshes & vector badges, broadcast/debug cameras, telemetry, spatial audio/haptics, touch controls & UIKit screens
- `Sources/VeloraBench/` — CLI runner for multi-Hz replay verification and 30-paired-match AI empirical benchmarking
- `Shaders/VeloraShaders.metal` — Metal vertex & fragment shaders
- `Resources/` — `Info.plist`, `Assets.xcassets` (`1024×1024` Split-V AppIcon & club badges), `Data/{clubs_and_rosters,skill_moves,localization}.json`
- `Tests/` — `VeloraCoreTests/VeloraPhysicsAndRulesTests.swift`, `VeloraCoreTests/CareerLeagueAndEventsTests.swift` & `Fixtures/diagonal_cut_finesse_replay.json`
- `.github/workflows/unsigned.yml` — Automated macOS Xcode 16 CI workflow: core tests + benchmark notices, `Velora-unsigned.app.zip`, `Velora-unsigned.ipa`, `SHA256SUMS.txt`, and a simulator launch test that screenshots Home, a live match, Career, Transfers and Events to the `ci-screenshots` branch

---

## Building, Testing & Reproducing Input Replays

### 1. Run Simulation Unit Tests & Input Replay Verification (macOS / Linux / Windows with MSVC)
```bash
swift test --parallel
swift run -c release VeloraBench --replay Tests/Fixtures/diagonal_cut_finesse_replay.json
```
To reproduce any failure from a recorded JSON input replay across `30 Hz`, `60 Hz`, `90 Hz`, and `120 Hz` display cadences:
```bash
swift run -c release VeloraBench --replay path/to/captured_replay.json
```

### 2. Build Unsigned iOS `.app` and `.ipa` via GitHub Actions (Recommended when not on macOS)
1. Push this repository (including `.github/workflows/unsigned.yml`) to GitHub.
2. Open the **Actions** tab -> **Velora Unsigned iOS Build & Simulation Gate** -> click **Run workflow**.
3. Download the `Velora-unsigned-ios-artifacts` bundle containing:
   - `Velora-unsigned.app.zip`
   - `Velora-unsigned.ipa` (`Payload/Velora.app`, verified `arm64`)
   - `SHA256SUMS.txt`

### 3. Signing & Installing on iPhone XS Max (iOS 18.0+)
> **Important**: Unsigned artifacts (`CODE_SIGNING_ALLOWED=NO`) cannot be installed directly onto non-jailbroken iOS devices without valid Apple code signing and provisioning. Never commit `.p12` certificates or `.mobileprovision` secrets to the repository.

- **Option A — Xcode Direct Signing (Simplest on macOS)**:
  1. Open `Velora.xcodeproj` in **Xcode 16.0+**.
  2. Select the **Velora** target -> **Signing & Capabilities** -> check **Automatically manage signing**, choose your Apple ID / Developer Team, and set a unique Bundle Identifier (e.g. `com.yourname.velora`).
  3. Connect your iPhone XS Max (with **Developer Mode** enabled in *Settings -> Privacy & Security -> Developer Mode*), select your device, and press **Run (`⌘R`)**.
- **Option B — Sideloading `Velora-unsigned.ipa` (Windows / macOS via AltStore or Sideloadly)**:
  1. Install [AltStore](https://altstore.io) or [Sideloadly](https://sideloadly.io) and connect your iPhone XS Max.
  2. Drag `Velora-unsigned.ipa` into Sideloadly / AltStore and sign in with your personal Apple ID to sign and provision `Payload/Velora.app` automatically.
  3. On your iPhone, trust your developer certificate under *Settings -> General -> VPN & Device Management*, then launch **Velora**.
- **Option C — Manual `codesign` CLI (macOS with Provisioning Profile)**:
  ```bash
  unzip Velora-unsigned.ipa
  cp ~/Downloads/YourProfile.mobileprovision Payload/Velora.app/embedded.mobileprovision
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier com.yourteam.velora" Payload/Velora.app/Info.plist
  codesign --force --sign "Apple Development: Your Name (TEAMID)" --entitlements entitlements.plist Payload/Velora.app
  ditto -c -k --sequesterRsrc --keepParent Payload Velora-signed.ipa
  ```

---

## دليل الإعداد والبناء والتثبيت باللغة العربية (Arabic Setup & Signing Guide)

مرحباً بك في مشروع **فيلورا (VELORA • Football in Motion)**، لعبة كرة قدم ثلاثية الأبعاد أصلية تعمل بالكامل دون اتصال بالإنترنت، ومصممة خصيصاً لهواتف **iPhone XS Max (معالج A12 Bionic)** بنظام **iOS 18.0 أو أحدث** وبمعمارية `arm64` في الوضع الأفقي.

### ١. تشغيل الاختبارات الآلية والتحقق من الإعادة الحتمية (Replay)
لتشغيل اختبارات الفيزياء وقوانين كرة القدم والتحقق من تطابق المحاكاة عبر معدلات تحديث الشاشة (`30 / 60 / 90 / 120 Hz`):
```bash
swift test --parallel
swift run -c release VeloraBench --replay Tests/Fixtures/diagonal_cut_finesse_replay.json
```

### ٢. بناء الحزمة غير الموقّعة (`Velora-unsigned.ipa`) عبر GitHub Actions
١. ارفع المستودع بالكامل (بما في ذلك المجلد المخفي `.github/workflows/unsigned.yml`) إلى حسابك على **GitHub**.
٢. يبدأ البناء تلقائياً عند كل رفع إلى الفرع `main`. ولتشغيله يدوياً، انتقل إلى تبويب **Actions** واختر سير العمل **Velora Unsigned iOS IPA** ثم اضغط **Run workflow**.
٣. بعد اكتمال البناء، حمّل حزمة المخرجات التي تحتوي على:
   - `Velora-unsigned.app.zip`
   - `Velora-unsigned.ipa` (بداخله `Payload/Velora.app` بمعمارية `arm64`)
   - `SHA256SUMS.txt` (بصمات التحقق الرقمية)

   تجد الحزمة في قسم **Artifacts** باسم `Velora-unsigned-ipa`. كما يشغّل سير العمل اللعبة في محاكي iPhone ويحفظ لقطات الشاشة (الصفحة الرئيسية، مباراة، كاميرا الهدف، المسيرة، سوق الانتقالات، التحديات) في الفرع `ci-screenshots`.

### ٣. توقيع اللعبة وتثبيتها على جهاز iPhone (التوقيع الإلزامي)
> **تنبيه هام**: الحزم غير الموقّعة (`Unsigned IPA`) تتطلب توقيعاً رقمياً وملف تعريف صلاحيات (Provisioning) صالحاً قبل التثبيت على أجهزة iOS الفعلية. لا تقم أبداً برفع مفاتيح التوقيع أو الشهادات السرية إلى المستودع.

- **الطريقة الأولى — عبر برنامج Xcode على نظام macOS**:
  ١. افتح ملف `Velora.xcodeproj` باستخدام **Xcode 16** أو أحدث.
  ٢. من إعدادات الهدف **Velora** افتح **Signing & Capabilities**، وفعّل **Automatically manage signing**، ثم اختر حساب المطوّر الخاص بك وعدّل معرّف الحزمة (`Bundle Identifier`) ليكون فريداً.
  ٣. فعّل **وضع المطوّر (Developer Mode)** على هاتفك من *الإعدادات -> الخصوصية والأمان -> وضع المطور*، ثم صِل الهاتف واضغط **Run (`⌘R`)**.
- **الطريقة الثانية — التثبيت من نظام Windows أو macOS عبر Sideloadly أو AltStore**:
  ١. افتح أداة **Sideloadly** أو **AltStore** وصِل جهاز iPhone XS Max بالحاسوب.
  ٢. اختر ملف `Velora-unsigned.ipa` وأدخل حساب Apple ID الخاص بك ليتم توقيع التطبيق وتثبيته تلقائياً.
  ٣. من الهاتف، انتقل إلى *الإعدادات -> عام -> إدارة الأجهزة وVPN* ووثّق شهادة المطوّر، ثم افتح **Velora** واختر **العربية** من قائمة **الإعدادات (SETTINGS)** لتفعيل واجهة RTL العربية بالكامل.
