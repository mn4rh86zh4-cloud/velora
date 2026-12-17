# VELORA • Independent Verification Review, Rating & Roast

Review date: 2026-12-17 · Reviewer host: Windows 11, Swift 6.1.2 (no Windows SDK), Python 3.9, Node 22

---

## 1. What was actually verified on this machine

| Check | Result | How |
|---|---|---|
| Swift syntax, all 17 `.swift` files (Core, App, Bench, Tests) | **PASS** | `swiftc -parse` per file |
| Swift type-check / compile / link | **NOT POSSIBLE HERE** | `swiftc -typecheck` fails before reading project code: `errno.h` not found (Windows SDK / UCRT missing). Visual Studio 2022 is installed, but not the "Windows 11 SDK" component. |
| `swift test`, `VeloraBench --replay`, `VeloraBench --quick` | **NOT RUN** | Needs a working compiler/linker (macOS CI or a Windows SDK) |
| iOS app build, Metal shaders, on-device play | **NOT RUN** | Needs macOS + Xcode 16 |
| JSON data files parse | **PASS** | `clubs_and_rosters.json`, `skill_moves.json`, `localization.json`, replay fixture |
| Data vs. Swift `Codable` models | **PASS** | 8 clubs × 18 players = 144 at the time (16 × 18 = 288 since Phase 10); 8 skill moves; JSON keys match `ClubDefinition`, `PlayerDefinition`, `SkillMoveDefinition` fields |
| Metal function names vs. renderer | **PASS** | All 10 `vertex`/`fragment` functions in `VeloraShaders.metal` match the names `VeloraMetalRenderer.swift` requests |
| Xcode project wiring | **PASS** | Core and App sources compiled into one `Velora` target; App files guard `import VeloraCore` with `#if canImport`; `@main` app delegate + scene manifest present |
| Free-fall numbers in the report (≈ −9.4 m/s impact, ≈ 1.7 m rebound) | **Plausible** | Checked by hand with Cd 0.26, e = 0.60 |

**Bottom line: the game has never been compiled, launched, or played.** Every "PASS" in the older reports beyond syntax parsing is a claim, not something this repo can show.

## 2. Change made in this pass

- `Tests/VeloraCoreTests/VeloraPhysicsAndRulesTests.swift`: `@testable import VeloraCore` had no guard. In the Xcode `VeloraTests` target there is no `VeloraCore` module (the core files are compiled into `Velora`), so `xcodebuild test` would fail with "No such module". It now imports `VeloraCore` under SwiftPM and `Velora` under Xcode. `swift test` in CI is unaffected.

## 3. Problems in the existing documents

1. **The benchmark evidence isn't in the repo.** `PERFORMANCE_AND_TESTING_REPORT.md` cites a Node "numerical twin" (`verify_and_tune_sim.js`) and 450 tuned matches. That script isn't in the project and no output logs exist. Treat the AI table as unverified until `VeloraBench --quick` runs in CI.
2. **The AI difficulty curve isn't monotonic.** Against Pro, Academy goes 11–7–12, while the harder Club goes 7–9–14 and Master goes 12–3–15. The easiest AI does about as well as the hardest one.
3. **The match stats aren't realistic.** About 0.8–1.9 shots per 11v11 match (real teams take about 12), with goals per shot as high as 91% (Academy: 0.73 goals from 0.80 shots).
4. **The iOS targets disagree.** `Package.swift` says iOS 17, Xcode and the docs say iOS 18. Harmless, but sloppy.
5. **`DEVELOPMENT_PROGRESS.md` listed `Velora-source.zip` as done when it didn't exist.** It now exists (see §6).
6. **The folder mixes in unrelated content.** PostgreSQL coursework (PDFs, `tp1/`, `guide/`, `tp_doc/`, `vscode/`) and **`postgres-credentials.txt`** sit in the game folder. All of it is left out of the source package. Don't commit the credentials file.

## 4. Rating

| Category | Score | Note |
|---|---:|---|
| Ambition / scope | 9 | Swept CCD, Magnus spin, offside at pass release, delayed-observation AI, Metal, three languages including RTL Arabic. Nothing small about it. |
| Code organization | 7 | Clean Core/App split, deterministic core that runs headless, real tests. Some 1,300–2,100-line files. |
| Data & assets | 7 | Consistent, original, well documented. The players are procedural tubes, and the docs say so. |
| Proven to work | 1 | 0 builds, 0 test runs, 0 frames rendered, 0 minutes played |
| Documentation honesty | 5 | Admits what isn't built, then quotes a benchmark whose script is missing |
| **Overall (as a game)** | **5 / 10** | A strong engine design. It is not yet a game anyone has played. One green CI run would likely put it at 7. |

## 5. The roast 🔥

- **13,000 lines of Swift, 0 binaries.** Velora is a quantum football game: it's both great and broken until someone builds it.
- The docs have a section literally titled **"Zero-Simulation Honesty Audit"**, and a few lines below it is a 450-match benchmark run on a script that isn't in the repo.
- The AI was "tuned from evidence" until the beginner AI performed about as well as the expert one. At Master difficulty the AI loses 15 of 30. Truly masterful.
- **0.8 shots per match at a 91% conversion rate.** Ninety minutes of rondo, one shot, top corner. It's not football, it's a sniper simulator with grass.
- There's a 19-bone skinned rig with "nose-bridge facial planes" and "cloth weave micro-normals" on characters the docs admit are procedural stand-ins. They're tubes with excellent fabric.
- The trademark clearance plan (USPTO, EUIPO, WIPO Class 9 *and* 41) was written before the app had launched once. Lawyer-ready, compiler-shy.
- Physics accurate to the millimetre on goal-line calls, and nobody has ever seen a goal.
- `MatchEngine.swift` is 2,116 lines. Its referee needs a referee.
- The most dangerous file in the folder isn't a shader. It's `postgres-credentials.txt`, sitting next to someone's database homework.
- Every doc uses "anatomically proportioned procedural lofted" where "placeholder" would do.

**Verdict:** great architecture, very confident brochure, zero gameplay footage. Push it to GitHub, let `unsigned.yml` run, and replace the adjectives with a green checkmark.

## 6. How to actually verify it (next steps)

1. Push this repo to GitHub and follow [`IOS_BUILD_GUIDE.md`](IOS_BUILD_GUIDE.md). The workflow now has two independent jobs: `core-tests` (`swift test`, replay check, quick AI benchmark) and `ios-ipa` (unsigned `Velora-unsigned.ipa`). On failure it posts the compiler errors to the run summary and uploads full logs.
   - **About 10/10:** the score can only go up once there's evidence. A green `ios-ipa` run (the app compiles) plus a green `core-tests` run (the physics and rules hold) would justify about 7–8. Getting near 10 also needs real gameplay on a device, a monotonic AI difficulty curve from real `VeloraBench` numbers, and final character art.
2. Or, on this PC: install the **Windows 11 SDK** component in the Visual Studio Installer, then run `swift build` and `swift test` in this folder. That would type-check and test the whole `VeloraCore` simulation locally. The iOS app still needs macOS.
3. Fix the AI difficulty curve and the shot volume once real `VeloraBench` numbers exist.

---

## 7. Re-review after CI (December 2026)

Everything in this section comes from GitHub Actions runs on `macos-15` / Xcode 16 that anyone can open on the repository's Actions page, and from the simulator screenshots on the `ci-screenshots` branch.

### What is now proven

| Check | Result |
|---|---|
| `swift build` + 25 XCTest cases (physics, rules, AI attacking/regressions, league, career squad/progression, transfers, 12 localized events) | **PASS** on Run 30 (`59c3f46`) |
| Replay determinism at 30/60/90/120 Hz | **PASS** (`0x1D5A014A7D823C09`) |
| Unsigned arm64 `Velora-unsigned.ipa` (app, Metal shaders, asset catalog) | **BUILDS** |
| App launch in the iOS Simulator, auto-started 11v11 match | **RUNS**: clock and ball advance, no crash; screenshots of Home, match, goal camera, Career (with `SQUAD` button), Transfers and 12 Events (`★ 0/25`) |
| AI benchmark (12 paired matches per level vs Pro; 60 matches total) | **RUN**: turnovers rise strictly `16.50 -> 22.92`; goals conceded fall strictly `1.92 -> 0.08`; shots `2.08–3.92`, mean `G/Sh = 0.29`, Elite `9–2–1`, Master `6–5–1` |
| 60 fps on a physical iPhone XS Max | **NOT MEASURED**: no device here. In the CI simulator the game's work per frame is 2.00–2.65 ms (Run 30) of the 16.67 ms budget at full quality, but that is the host Mac's GPU, not an A12. The in-app telemetry export gives p50/p95/p99 frame times for an on-device check |

### Bugs found by looking at the screenshots (all fixed, with tests where the logic is testable)

- The broadcast camera rose above the main-stand roof whenever play was in the near third of the pitch, so the roof hid the ball and most of the screen (23% of sampled ball positions). Present since the first version. Roof raised to 23 m; the camera's sight lines were rechecked against all stadium geometry.
- The goal close-up camera could end up inside the new dugouts. It is now kept between the touchline and the dugouts, films the scorer from the front so the face is in shot, and camera changes are hard cuts instead of flying through the stands. A CI probe screenshots the close-up and the replay on every push.
- Cup and league ties drawn away handed the user the opponent's team. Kickoffs after goals and at half-time brought sent-off players back, undid substitutions and refilled stamina. Starters were placed by roster order, not position. The quality governor read the vsync interval and kept lowering quality on every device. The transfer market listed only players the user couldn't afford, and its order changed on every launch.

### Rating now

Categories marked — weren't rated in the first review (it rated data and assets together at 7).

| Category | First review | Now | Note |
|---|---:|---:|---|
| Ambition / scope | 9 | 9 | Unchanged: real ball physics, offside at pass release, delayed-observation AI, Metal, EN/FR/AR |
| Code organization | 7 | 7 | Deterministic, testable core; `MatchEngine.swift` and the main view controller are still very large |
| Visuals | — | 7.0 | Broadcast view looks sharp (full stadium, animated crowd, LED boards, floodlights, 4× MSAA). After Phase 12 (Run 25, `c632d7a` / `aa65455`), the goal close-up shows sculpted 3D heads at `1/7.3` proportions, distinct chin/jaw/neck separation, compact 3D volumetric hair across 8 styles, readable anti-aliased faces, and muscular shoulders/arms/hands — while cutting LOD 0/1 triangle counts by 28%/22%. Still procedural stylized athletes rather than scanned/mocap AAA models |
| Content | — | 7.5 | 16 original clubs, friendlies, cup, league career with Squad/Formation editor, transfers, off-season player progression & seasons, 12 localized events (25 stars), training and skill tutorials |
| Gameplay / AI | — | 7.5 | Plays coherent 11v11 football with strictly monotonic pressing/defence (`1.92 -> 0.08` goals conceded across 60 paired matches), `2.08–3.92` shots per 3-minute match, `0.29` mean G/Sh, and clean pass completion (`56.7–65.6%`) |
| Proven to work | 1 | 7 | Builds, passes 25 tests + 60-match benchmark and runs in the simulator on every push; not yet measured on a real iPhone |
| Documentation honesty | 5 | 8.5 | Reports quote real CI Run 30 numbers and explicitly state what remains unmeasured (real A12 hardware soak) |
| **Overall** | **5 / 10** | **7.8 / 10** | A verified, playable offline 3D football game with sculpted stylized players, Career Squad depth, 12 localized events, and a well-calibrated 5-tier AI. Physical iPhone XS Max 60 fps telemetry remains the main unverified gate |

**What a 10 would still need:** a 20-minute session on a physical iPhone XS Max showing steady 60 fps (`p95 <= 16.7 ms`) with no thermal throttling; motion-captured or hand-keyed character animation; live match commentary; and breaking up `MatchEngine.swift` / `VeloraMainViewController.swift`. Real-device telemetry cannot be produced on this Windows machine.

### Roast, round two 🔥

- The game finally compiles, and its first act was hiding the ball behind its own roof. Velora: the only football game with a restricted-view seat in the broadcast camera.
- The new dugouts were so realistic that the goal camera went and sat in one. Then it filmed the scorer's back. Once it finally turned around, it revealed the scorer's face: a shop mannequin with a beehive.
- For a while the transfer market listed only players you couldn't afford. Realistic, at least.
- The quality governor spent its whole life lowering the graphics because the screen refreshed on time. It was punishing the game for being punctual.
- Master AI went unbeaten, then lost a game the next run. Six-match samples: where every result is a trend.

