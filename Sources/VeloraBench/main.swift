import Foundation
import VeloraCore

// MARK: - VeloraBench CLI: Empirical AI 30-Paired-Match Suite, Seeded Scenarios & Replay Reproducer

struct DifficultyAggregateReport: Codable {
    var difficulty: String
    var observationDelayMs: Int
    var candidateOptions: Int
    var matchesPlayed: Int
    var avgTurnoversForcedByDiffAI: Float
    var diffAIPassCompletionPct: Float
    var diffAIShotsPerMatch: Float
    var diffAIGoalsPerMatch: Float
    var baselineProGoalsPerMatch: Float
    var diffAIWinDrawLoss: String
}

enum VeloraBenchCLI {
    static func run() throws {
        let args = CommandLine.arguments
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()

        if let replayIdx = args.firstIndex(of: "--replay"), replayIdx + 1 < args.count {
            let path = args[replayIdx + 1]
            try runReplayVerification(path: path, clubs: clubs, skills: skills)
            return
        }

        if args.contains("--export-sample-replay") {
            let outPath = args.last ?? "Tests/Fixtures/diagonal_cut_finesse_replay.json"
            try exportSample1v1FinesseReplay(to: outPath, clubs: clubs, skills: skills)
            return
        }

        print("=== VELORA • Empirical AI & Physics Simulation Benchmark ===")
        print("Loaded \(clubs.count) clubs (\(clubs.reduce(0) { $0 + $1.roster.count }) athletes) and \(skills.count) skill moves.")

        // 1. CPU Tick Micro-Benchmark (60 Hz full 11v11 tick cost)
        let benchEngine = MatchEngine(
            mode: .fullMatch11v11,
            homeClub: clubs[0],
            awayClub: clubs[1],
            skillMoves: skills,
            difficulty: .master,
            humanControlledTeams: [],
            weather: .overcastRain,
            matchDurationMinutes: 3,
            seed: 0xABCD1234
        )
        let benchTicks = 3600 // 60 seconds of full 11v11 + rain physics
        let t0 = Date()
        for t in 0..<benchTicks {
            benchEngine.stepFixedTick(tick: t)
        }
        let elapsedSec = Date().timeIntervalSince(t0)
        let avgTickUs = (elapsedSec / Double(benchTicks)) * 1_000_000.0
        print(String(format: "11v11 60Hz Simulation CPU Cost: %.1f microseconds/tick (%.2f%% of 16,667 us frame budget)", avgTickUs, (avgTickUs / 16666.7) * 100.0))

        // 2. Seeded Tactical Scenarios (Wing Attacks, Counterattacks, Low Blocks, 1v1s) across all 5 Difficulties
        runSeededScenarioProbes(clubs: clubs, skills: skills)

        // 3. Paired Matches Per Difficulty (12 in --quick, 30 in full mode; equal home + away with swapped sides & identical seeds vs Baseline Pro)
        let pairedCount = args.contains("--quick") ? 12 : 30
        runPairedDifficultyBenchmark(pairedMatchesPerDifficulty: pairedCount, clubs: clubs, skills: skills)
    }

    static func runReplayVerification(path: String, clubs: [ClubDefinition], skills: [SkillMoveDefinition]) throws {
        let url = URL(fileURLWithPath: path)
        let data = try Data(contentsOf: url)
        let replay = try JSONDecoder().decode(VeloraInputReplay.self, from: data)

        let rates: [Double] = [30.0, 60.0, 90.0, 120.0]
        var hashes: [UInt64] = []
        for hz in rates {
            let res = MatchEngine.runReplayAtDisplayRate(replay: replay, clubs: clubs, skillMoves: skills, displayHz: hz)
            hashes.append(res.finalHash)
            print(String(format: "Replay @ %5.1f Hz -> Hash: 0x%016llX | Score: %d-%d", hz, res.finalHash, res.engine.stats[0].goals, res.engine.stats[1].goals))
        }
        let allEqual = Set(hashes).count == 1
        if let expected = replay.expectedStateHash, expected != hashes[0] {
            print("FAIL: Expected hash \(String(format: "0x%016llX", expected)) != actual \(String(format: "0x%016llX", hashes[0]))")
            exit(1)
        }
        if !allEqual {
            print("FAIL: Display rate hash mismatch across refresh rates!")
            exit(1)
        }
        print("PASS: Bit-exact replay determinism verified across 30/60/90/120 Hz.")
    }

    static func exportSample1v1FinesseReplay(to path: String, clubs: [ClubDefinition], skills: [SkillMoveDefinition]) throws {
        // Record a scripted < 20s 1v1 Diagonal Cut & Curved Finesse Shot fixture
        var frames: [TimestampedInputFrame] = []
        // Ticks 0..50: jog slightly across while sprint released to cushion incoming diagonal pass inside!
        frames.append(TimestampedInputFrame(tick: 0, input: PlayerInputState(moveStick: Vec2(0.45, -0.75), isSprinting: false)))
        // Ticks 55..135: cut inside diagonally toward central penalty arc!
        frames.append(TimestampedInputFrame(tick: 55, input: PlayerInputState(moveStick: Vec2(0.82, -0.58), isSprinting: true)))
        frames.append(TimestampedInputFrame(tick: 120, input: PlayerInputState(moveStick: Vec2(0.92, -0.35), isSprinting: false)))
        // Tick 142 (~2.37s): bend a right-footed finesse curler around the keeper toward far corner!
        frames.append(TimestampedInputFrame(
            tick: 142,
            input: PlayerInputState(
                moveStick: Vec2(0.95, 0.72),
                isSprinting: false,
                triggeredActions: [.shoot(charge: 0.62, finesseCurve: 0.88, chip: false)]
            )
        ))

        var replay = VeloraInputReplay(
            seed: 0x56454C4F52413131,
            modeIdentifier: MatchMode.trainingSlice1v1.identifierString,
            homeClubID: clubs[0].id,
            awayClubID: clubs[1].id,
            difficulty: .pro,
            weather: .floodlitClear,
            matchDurationMinutes: 3,
            totalTicks: 300,
            frames: frames,
            expectedStateHash: nil
        )
        let result = MatchEngine.runReplayAtDisplayRate(replay: replay, clubs: clubs, skillMoves: skills, displayHz: 60.0)
        replay.expectedStateHash = result.finalHash

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let encoded = try encoder.encode(replay)
        let outURL = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoded.write(to: outURL)
        print("Exported deterministic replay fixture to \(path) (hash: \(String(format: "0x%016llX", result.finalHash)), goals: \(result.engine.stats[0].goals))")
    }

    static func runSeededScenarioProbes(clubs: [ClubDefinition], skills: [SkillMoveDefinition]) {
        print("\n--- Seeded Scenario Counterplay Audit (Identical Seed 0x778899AA) ---")
        for diff in AIDifficulty.allCases {
            var wingGoals = 0
            var counterShots = 0
            for s in 0..<4 {
                let seed = UInt64(0x778899AA + s * 101)
                let engine = MatchEngine(
                    mode: .scrimmage3v3,
                    homeClub: clubs[0],
                    awayClub: clubs[2],
                    skillMoves: skills,
                    difficulty: diff,
                    homeAIDifficultyOverride: .pro,
                    humanControlledTeams: [],
                    matchDurationMinutes: 3,
                    seed: seed
                )
                // Wing overload scenario start
                engine.ball.reset(at: Vec3(6.0, 14.0, BallState.radius))
                for t in 0..<900 {
                    engine.stepFixedTick(tick: t)
                }
                wingGoals += engine.stats[1].goals
                counterShots += engine.stats[1].shots + engine.stats[1].tacklesWon + engine.stats[1].interceptions
            }
            print(String(format: "  %-8s (%3d ms, %2d opts) -> Defensive Disruptions+Shots: %2d | Goals: %d",
                         (diff.rawValue as NSString).utf8String!,
                         diff.observationDelayMs,
                         diff.candidateOptionCount,
                         counterShots,
                         wingGoals))
        }
    }

    static func runPairedDifficultyBenchmark(
        pairedMatchesPerDifficulty: Int,
        clubs: [ClubDefinition],
        skills: [SkillMoveDefinition]
    ) {
        let pairs = max(2, pairedMatchesPerDifficulty / 2)
        let totalMatches = pairs * 2
        print("\n--- \(totalMatches) Paired Full 11v11 Matches Per Difficulty (Baseline Opponent: Pro, Swapped Home/Away Seeds) ---")
        print("| Difficulty | Delay | Opts | Turnovers | Pass % | Shots | Goals | G/Sh | Opp G | W-D-L |")
        print("|---|---:|---:|---:|---:|---:|---:|---:|---:|---|")

        for diff in AIDifficulty.allCases {
            var totalTurnoversForced = 0
            var totalPassesAttempted = 0
            var totalPassesCompleted = 0
            var totalShots = 0
            var totalGoals = 0
            var totalOppGoals = 0
            var wins = 0, draws = 0, losses = 0

            for p in 0..<pairs {
                let seed = UInt64(0x20260000 + p * 7919)
                let clubA = clubs[p % clubs.count]
                let clubB = clubs[(p + 3) % clubs.count]

                // Leg 1: Evaluated Difficulty plays Away (Team 1) vs Baseline Pro (Team 0)
                let leg1 = MatchEngine(
                    mode: .fullMatch11v11,
                    homeClub: clubA,
                    awayClub: clubB,
                    skillMoves: skills,
                    difficulty: diff,
                    homeAIDifficultyOverride: .pro,
                    humanControlledTeams: [],
                    matchDurationMinutes: 3,
                    seed: seed
                )
                var tick = 0
                while leg1.phase != .fullTimeCompleted && tick < 14000 {
                    leg1.stepFixedTick(tick: tick)
                    tick += 1
                }
                totalTurnoversForced += leg1.stats[0].turnoversLost
                totalPassesAttempted += leg1.stats[1].passesAttempted
                totalPassesCompleted += leg1.stats[1].passesCompleted
                totalShots += leg1.stats[1].shots
                totalGoals += leg1.stats[1].goals
                totalOppGoals += leg1.stats[0].goals
                if leg1.stats[1].goals > leg1.stats[0].goals { wins += 1 }
                else if leg1.stats[1].goals == leg1.stats[0].goals { draws += 1 }
                else { losses += 1 }

                // Leg 2: Paired Mirror! Evaluated Difficulty plays Home (Team 0) with swapped clubs & same seed!
                let leg2 = MatchEngine(
                    mode: .fullMatch11v11,
                    homeClub: clubB,
                    awayClub: clubA,
                    skillMoves: skills,
                    difficulty: .pro,
                    homeAIDifficultyOverride: diff,
                    humanControlledTeams: [],
                    matchDurationMinutes: 3,
                    seed: seed
                )
                tick = 0
                while leg2.phase != .fullTimeCompleted && tick < 14000 {
                    leg2.stepFixedTick(tick: tick)
                    tick += 1
                }
                totalTurnoversForced += leg2.stats[1].turnoversLost
                totalPassesAttempted += leg2.stats[0].passesAttempted
                totalPassesCompleted += leg2.stats[0].passesCompleted
                totalShots += leg2.stats[0].shots
                totalGoals += leg2.stats[0].goals
                totalOppGoals += leg2.stats[1].goals
                if leg2.stats[0].goals > leg2.stats[1].goals { wins += 1 }
                else if leg2.stats[0].goals == leg2.stats[1].goals { draws += 1 }
                else { losses += 1 }
            }

            let m = Float(totalMatches)
            let passPct = totalPassesAttempted > 0 ? (Float(totalPassesCompleted) / Float(totalPassesAttempted)) * 100.0 : 0
            let goalsPerShot = totalShots > 0 ? (Float(totalGoals) / Float(totalShots)) : 0
            print(String(
                format: "| %-10s | %3d ms | %4d | %9.2f | %5.1f%% | %5.2f | %5.2f | %4.2f | %5.2f | %d-%d-%d |",
                (diff.rawValue as NSString).utf8String!,
                diff.observationDelayMs,
                diff.candidateOptionCount,
                Float(totalTurnoversForced) / m,
                passPct,
                Float(totalShots) / m,
                Float(totalGoals) / m,
                goalsPerShot,
                Float(totalOppGoals) / m,
                wins, draws, losses
            ))
        }
    }
}

do {
    try VeloraBenchCLI.run()
} catch {
    fputs("VeloraBench error: \(error)\n", stderr)
    exit(1)
}
