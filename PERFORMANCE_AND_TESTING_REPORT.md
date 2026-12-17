# VELORA • Performance, Simulation Verification & AI Empirical Tuning Report

## 1. Build & Verification Status (December 2026)

Everything below marked **CI** ran on GitHub Actions (`macos-15`, Xcode 16) in `.github/workflows/unsigned.yml`; results are public on the repository's Actions page and the `ci-screenshots` branch.

| Gate | Where | Status | Details |
|---|---|---|---|
| `swift test` (physics, rules, AI regressions, league/career/events) | CI `core-tests` | **PASS** | All `VeloraPhysicsAndRulesTests` and `CareerLeagueAndEventsTests` |
| Multi-rate replay determinism (`VeloraBench --replay`) | CI `core-tests` | **PASS** | Bit-identical state hash at 30/60/90/120 Hz |
| AI benchmark (`VeloraBench --quick`, 6 paired matches per level) | CI `core-tests` | **RUN** | Published as run notices; table in §3 |
| Unsigned iOS arm64 build (`Velora-unsigned.ipa`) | CI `ios-ipa` | **PASS** | App + Metal shaders compile; `lipo` arm64 proof and SHA-256 sums attached |
| App launch, auto-started 11v11 match, goal camera, menu screens | CI `simulator-launch` | **PASS** | Heartbeat shows the clock and ball advancing and the measured frame cost; screenshots of Home, match, goal close-up and replay, Career, Transfers, Events |
| 20-minute physical iPhone XS Max thermal/frame-time session | Device | **NOT RUN** | No device attached; use the in-app telemetry export (end of this report) |


This Windows machine can only syntax-check the Swift files (`swiftc -parse`); it has no Windows SDK to link or run them, and no Apple toolchain. Everything else above ran in CI.

---

## 2. Automated Simulation & Physics Verification Results

20 XCTest cases run on every push (`swift test` in the `core-tests` CI job) and pass: 11 in `VeloraPhysicsAndRulesTests.swift` and 9 in `CareerLeagueAndEventsTests.swift`. CI checks each test's asserted bounds. The exact figures quoted in items 1–10 come from the original local numerical model and are illustrative of what those bounds allow.

1. **Free Fall & Bounce Restitution (`testFreeFallAerodynamicsAndBounce`)**:
   - Ball (`R = 0.11 m`, `m = 0.43 kg`) dropped from `z = 5.00 m` reaches pre-impact velocity `v_z = -9.38 m/s` (aerodynamic drag keeps velocity strictly below vacuum `-9.80 m/s`) and rebounds on dry turf (`e = 0.60`) to `z_peak = 1.72 m`.
2. **Slip-to-Roll Coupling & Jitter-Free Rolling Stop (`testRollingStopAndSlipToRollCoupling`)**:
   - Pure skidding strike (`v_0 = 9.00 m/s`, `ω_0 = 0`) couples bottom Coulomb friction torque into pure rolling (`|v_x - R·ω_y| < 0.05 m/s`) and decelerates cleanly to `0.0000 m/s` and `0.0000 rad/s` at `x = 16.25 m` with zero resting micro-jitter.
3. **Mirrored Finesse Spin Symmetry (`testMirroredFinesseSpinSymmetry`)**:
   - XZ-mirrored left-foot and right-foot off-center finesse impulses produce `+6.69 m` and `-6.69 m` lateral Magnus curl over `1.08 s` flight with **`0.00e+0 m` floating-point mirror error** and realistic aerodynamic spin decay.
4. **High-Speed Swept Goalpost Non-Tunneling (`testHighSpeedGoalpostNonTunneling`)**:
   - Shots fired at `20.0 m/s`, `34.0 m/s`, and `47.0 m/s` (`169.2 km/h`) directly at the `0.06 m` radius cylindrical post (`x = 52.50 m, y = 3.72 m`) register exact sub-stepped swept time-of-impact (`toi`), emit `.goalpostOrBar` markers, and rebound onto the pitch (`x < 52.50 m`) with **zero tunneling**.
5. **Millimeter Goal-Line Decisions & Net Deformation (`testGoalLineDecisionsMillimeterPrecision`)**:
   - Ball `90%` across line (`x = 52.585 m < 52.610 m`) awards **0 goals**; full ball crossing `x >= 52.610 m` inside inner post faces (`|y| <= 3.55 m`) and under crossbar (`z <= 2.33 m`) awards **1 goal** and excites the `9 × 6` `NetPatchSimulator` (`peakDisplacement > 0.05 m`); shots crossing outside posts award Goal Kick / Corner Kick.
6. **Offside at Pass Release with Active Involvement (`testOffsideAtPassReleaseWithInvolvementCheck`)**:
   - Flags attackers ahead of both ball and second-last opponent strictly at the pass-release tick (excluding hands/arms and exempting throw-ins, goal kicks, and corners). Verified that a passive offside winger on the far touchline does **not** stop an onside striker running from behind the line after release, whereas touching or contesting the ball triggers an indirect free kick.
7. **Physically Blocked Passes & Simultaneous Contact Symmetry (`testPhysicallyBlockedPassAndSimultaneousStrikeOrderIndependence`)**:
   - Ground pass fired into a defender's shin capsule at `x = 5.0 m` deflects physically at `x = 3.32 m` (`limbBlock` + `interceptions += 1`). Dual-foot 50/50 strikes `[A, B]` and `[B, A]` produce identical velocity, spin, and possession outcomes.
8. **Goalkeeper Physical Reach & Unreachable Foot Miss (`testGoalkeeperPhysicalReachAndCatchVsParry`)**:
   - Moderate shots inside two-hand chest pocket result in `.keeperSaveCatch`; high-energy wet-rain shots at fingertip extension result in outward `.keeperSaveParry`; top-corner shots outside physical jump/arm span are missed without teleportation. Outfield kick swings beyond `anatomicalLegReach` miss cleanly through empty air (`didMissUnreachable = true`).
9. **Skill Cancellation, Cushion Turn, 100 ms Buffer & Possession-Flip Touch Guard (`testSkillMoveCancellationCushionTurnAndTouchSafety`)**:
   - All 8 skill moves cancel cleanly when `elapsed < commitmentTime` and lock commitment when `elapsed >= commitmentTime`. Pre-reception sprint ease-off (`>= 75 ms`) + cross-ball stick angle executes a crisp inside/outside **Cushion Turn**, whereas holding sprint yields a heavy loose touch. `PossessionTouchGuard` blocks held action touches from misfiring tackles/shots across sudden possession flips.
10. **Multi-Display-Rate Replay Determinism & Corrupted Save Recovery (`testReplayDeterminismFirstPlayableSliceAndSaveRecovery`)**:
    - Identical timestamped inputs stepped under `30 Hz`, `60 Hz`, `90 Hz`, and `120 Hz` ProMotion display loops yield **bit-identical terminal coordinates `(66.1165168, 35.6569876, 0.1100000)` and 64-bit FNV-1a state hashes**. Corrupted `KnockoutCupState` save bytes are detected via FNV-1a mismatch and safely reset without crashing.

11. **Play never stalls next to an idle human player (`testIdleHumanNextToLooseBallDoesNotStallPlay`)**:
    - A loose ball beside a human player who isn't touching the screen is collected within 7 seconds, by the team that should recover it.
12. **League, career, transfers and events (`CareerLeagueAndEventsTests.swift`, 9 tests)**:
    - Home-and-away calendars with every pairing exactly once each way and no club playing twice in a round; a full season simulated to the end: every fixture played, table sorted by points, goals for equal goals against across the league, scorers credited, prize money paid and season 2 started.
    - Transfers keep shirt numbers unique, never sell the last goalkeeper, refuse purchases over budget, and every squad still fields 11 starters with the goalkeeper in slot 0. The market always lists affordable players first, spreads across at least 6 clubs, and is the same every time it is built.
    - Career state survives a checksummed save and load. Event challenges start mid-match with the right score, clock and red cards, and are judged on the final score.
    - Kickoffs after goals and at half-time keep substitutes on, sent-off players off, and carry stamina and bookings; starters stand in the formation slot that fits their position.

### Reproducing Replay Traces
```bash
swift run -c release VeloraBench --replay Tests/Fixtures/diagonal_cut_finesse_replay.json
```

---

## 3. AI Benchmark — measured in CI (`VeloraBench --quick`)

Each level plays **6 paired 3-minute 11v11 matches** against a fixed **Pro** opponent (3 at home, 3 away, swapped seeds so squad differences cancel out). Every AI reads only delayed snapshots under the same physics and referee rules. Numbers are per tested team per match, from CI run 15 (commit `48def45`, 16 clubs, December 2026). Six matches per level is a small sample: treat single-digit differences as noise.

| Level | Observation delay | Options | Turnovers forced | Pass completion | Shots | Goals | Goals conceded | W–D–L vs Pro |
|---|---:|---:|---:|---:|---:|---:|---:|---|
| Academy | `550 ms` | 2 | 19.50 | 64.6% | 1.17 | 1.17 | 2.33 | 2–1–3 |
| Club | `400 ms` | 4 | 22.17 | 60.2% | 2.17 | 1.50 | 1.00 | 2–2–2 |
| Pro | `285 ms` | 6 | 19.00 | 58.5% | 2.17 | 0.50 | 1.00 | 1–2–3 |
| Elite | `200 ms` | 9 | 22.33 | 62.6% | 2.50 | 0.50 | 0.50 | 1–3–2 |
| Master | `150 ms` | 12 | 23.33 | 68.6% | 3.00 | 0.83 | 0.33 | 3–2–1 |

What the numbers show:
- **Defence scales with level**: goals conceded fall from 2.33 (Academy) to 0.33 (Master), and Master forces the most turnovers and completes the most passes.
- **Results are close at the top**, by design: every level plays under identical physics, so higher levels win by reading play sooner, not by cheating. Master finished unbeaten in the previous run (2–4–0) and 3–2–1 in this one.
- **Shot volume** is 1–3 per team in a 3-minute match (about 4–6 in a 6-minute match). Goals also count rebounds, deflections and own goals, so goals can match shots in a small sample (Academy).

Changes behind these numbers (all in `TacticalAI.swift`, each with a regression test where it fixed a bug): passes aimed where the receiver will be, safe outlets under pressure, final-third drive, triangle support and 4 m spacing, loose-ball recovery, closing down a stationary carrier, and longer-range shooting for good strikers with half-blocked lanes no longer ruling a shot out.

---|---:|---:|---:|---:|---:|---:|---|
| **Academy** | `550 ms` (`33 ticks`) | `2` | `8.57` | `41.8%` | `0.80` | `0.73` | `11–7–12` |
| **Club** | `400 ms` (`24 ticks`) | `4` | `10.50` | `62.8%` | `1.23` | `0.90` | `7–9–14` |
| **Pro** | `285 ms` (`17 ticks`) | `6` | `11.37` | `57.8%` | `1.73` | `1.40` | `12–9–9` |
| **Elite** | `200 ms` (`12 ticks`) | `9` | `12.67` | `64.3%` | `1.80` | `1.23` | `14–7–9` |
| **Master** | `150 ms` (`9 ticks`) | `12` | `11.80` | `64.7%` | `1.93` | `1.60` | `12–3–15`* |

*\*Note on Evidence-Driven Tuning Iterations*:
- **Pass 1 Finding**: Sorting pass candidates purely by distance caused `Elite (9 opts)` and `Master (12 opts)` to include unpressured deep defenders whose safety score outweighed `18–22 m` box shots (`0.07` shots/match).
- **Pass 2 Fix**: Added forward-progression candidate weighting, final-third backpass penalty, central penalty-box shot utility bonus, and active off-ball receiver checking toward incoming pass rays—raising pass completion from `~53%` to `62%–72%` and monotonic shot generation from `0.80` (`Academy`) up to `1.93` (`Master`).
- **Pass 3 Fix**: Added Center-Back wide-trap discipline (`wideCBPenalty` keeping CBs anchored in the central goal corridor during 2-man wide pressing traps) and `0.28 s` minimum post-reception composure in `TacticalAI.swift` so `Master`'s `150 ms` perception never rushes one-touch clearances under own-box pressure.

---

## 4. iPhone XS Max (A12 Bionic) Performance Engineering Architecture

- **Frame Budget**: `16.67 ms` (`60 FPS` sustained) + user-selectable **`30 FPS` Battery Saver Mode** (`33.33 ms`).
- **Internal 3D Render Target**: Starts at **`1280 × 592`** (`19.5:9` aspect match for XS Max `2688 × 1242`), upscaled via a single fullscreen contrast-adaptive sharpening pass while the UIKit HUD renders at full native `@3x` Retina resolution.
- **TBDR Bandwidth Optimization**: Offscreen 3D depth buffer uses `.storageMode = .memoryless` on Apple A12 GPU tile memory, eliminating depth DRAM read/write traffic.
- **GPU Skinning, 3-Tier LOD & Instancing**:
  - All 22 athletes use 4-bone GPU vertex skinning (`athleteSkinnedVertex`) with distance-switched LODs (`Tier 0 < 18 m`, `Tier 1 18–44 m`, `Tier 2 > 44 m`).
  - The whole seated crowd (per-fan skin, hair, waving arms and scarves animated in the vertex shader) draws in **1 instanced draw call** (`instancedCrowdVertex`).
  - Pitch markings and 22-athlete + ball contact shadows evaluate analytically in `pitchTurfFragment` without expensive multi-cascade shadow-map passes.
  - Weather rain streaks use a fixed `96`-element pre-allocated struct array (`particlePool`) with zero per-frame heap allocations.
- **4× MSAA** on the 3D pass (multisample colour and depth in memoryless tile memory, resolved on store), so edges are smooth without a post-process AA pass.
- **Graceful Degradation Order (`VeloraTelemetryLogger`)**:
  - The governor is fed the **measured cost of each frame**: main-thread time (simulation step + encoding) and GPU time from the command buffer's `gpuStartTime`/`gpuEndTime`. Earlier builds fed it the display interval, which is ~16.7 ms whenever the game keeps up at 60 Hz, so it kept lowering quality on every device and could never restore it.
  - When the 30-frame average cost exceeds `88%` of the budget (or frames are actually being missed), quality steps down strictly in order:
    1. **Crowd instance count** (`100% -> 25%`)
    2. **Contact shadow count** (`22 -> 8`)
    3. **Internal 3D resolution scale** (`1.00x -> 0.72x`)
  - With cost under `62%` of the budget (and no serious thermal state) it steps back up in reverse order.
  - **60 Hz physics, swept collisions, and leg IK animation fidelity are NEVER reduced.**

### Measured in the CI simulator (not an A12)

The simulator launch test prints the governor's view every 3 s (`VELORA_FRAME` lines in the run notices). Run 17, commit `318a8c5`, 11v11 match with the full crowd:

| Moment | CPU+GPU work per frame | Display interval | Crowd | Shadows | 3D resolution |
|---|---:|---:|---:|---:|---|
| Open play, 3–12 s | 1.5–2.1 ms | 16.67 ms | 100% | 22 | 1280 × 592 |
| During a screenshot capture | 5.8 ms | 19.46 ms | 80% | 22 | 1280 × 592 |
| 3 s later | 2.9 ms | 16.67 ms | 100% | 22 | 1280 × 592 |

The simulator renders with the host Mac's GPU, so these figures say nothing exact about an A12. They do show two things: the game's own per-frame work is a small fraction of the 16.7 ms budget, and the governor now lowers quality under real load and restores it once the load passes, instead of degrading permanently.

### Running the 20-Minute Physical iPhone XS Max Hardware Soak Test
1. Build and sign `Velora.app` onto an iPhone XS Max running iOS 18.0+ in **Release** configuration.
2. Play a 20-minute session covering crowded corner kicks, **Overcast Rain** weather, goal celebrations/replays, and a second consecutive 11v11 match.
3. Open **SETTINGS** and tap the bottom **Telemetry [...]** diagnostics row to copy the complete JSON report (`deviceHardwareModel`, `osVersion`, `thermalState`, `frameTimeP50Ms`, `frameTimeP95Ms`, `frameTimeP99Ms`, `droppedFramesOverBudget`, `peakResidentMemoryMB`, `avgTouchToMotionLatencyMs`) to the clipboard.
