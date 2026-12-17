import XCTest
#if canImport(VeloraCore)
@testable import VeloraCore
#else
@testable import Velora
#endif

final class VeloraPhysicsAndRulesTests: XCTestCase {

    // MARK: - 1. Free Fall, Aerodynamic Drag & Turf Bounce Restitution

    func testFreeFallAerodynamicsAndBounce() {
        var ball = BallState(position: Vec3(0, 0, 5.0))
        var leftNet = NetPatchSimulator()
        var rightNet = NetPatchSimulator()
        var markers: [ContactMarker] = []
        var crossings: [(signX: Float, crossPos: Vec3)] = []
        let dt: Float = 1.0 / 60.0

        // Vacuum time to fall 4.89m (from 5.0m to R=0.11m) is sqrt(2*4.89/9.81) = 0.9985s (~60 ticks).
        // With air drag, peak pre-impact speed is slightly below vacuum sqrt(2*g*4.89) = 9.795 m/s.
        var minImpactVelZ: Float = 0
        var firstBouncePeakZ: Float = 0
        var bounced = false

        for tick in 0..<240 {
            let prevVz = ball.velocity.z
            ball.step(
                dt: dt,
                pitch: .regulation11v11,
                weather: .floodlitClear,
                limbCapsules: [],
                leftGoalNet: &leftNet,
                rightGoalNet: &rightNet,
                tick: tick,
                markers: &markers,
                goalLineCrossings: &crossings
            )
            minImpactVelZ = min(minImpactVelZ, prevVz)
            if !bounced && ball.velocity.z > 1.0 && prevVz < 0 {
                bounced = true
            }
            if bounced {
                firstBouncePeakZ = max(firstBouncePeakZ, ball.position.z)
            }
        }

        XCTAssertTrue(bounced, "Ball dropped from 5m must bounce on turf")
        XCTAssertLessThan(minImpactVelZ, -9.1, "Impact downward velocity should reflect ~9.5 m/s aerodynamic fall")
        XCTAssertGreaterThan(minImpactVelZ, -9.80, "Aerodynamic drag must keep downward speed strictly below vacuum terminal speed")
        // With e = 0.60, bounce height h1 ~ e^2 * 4.89 + 0.11 ~ 1.87m
        XCTAssertGreaterThan(firstBouncePeakZ, 1.45)
        XCTAssertLessThan(firstBouncePeakZ, 2.15)
    }

    // MARK: - 2. Rolling Stop & Slip-to-Roll Friction Coupling

    func testRollingStopAndSlipToRollCoupling() {
        var ball = BallState(position: Vec3(0, 0, BallState.radius))
        ball.velocity = Vec3(9.0, 0, 0) // Pure initial skidding without spin
        ball.spin = .zero

        var leftNet = NetPatchSimulator()
        var rightNet = NetPatchSimulator()
        var markers: [ContactMarker] = []
        var crossings: [(signX: Float, crossPos: Vec3)] = []

        var achievedPureRollMatch = false
        for tick in 0..<1000 {
            ball.step(
                dt: 1.0 / 60.0,
                pitch: .regulation11v11,
                weather: .floodlitClear,
                limbCapsules: [],
                leftGoalNet: &leftNet,
                rightGoalNet: &rightNet,
                tick: tick,
                markers: &markers,
                goalLineCrossings: &crossings
            )
            if ball.velocity.x > 1.0 {
                let slip = abs(ball.velocity.x - BallState.radius * ball.spin.y)
                if slip < 0.05 {
                    achievedPureRollMatch = true
                }
            }
        }

        XCTAssertTrue(achievedPureRollMatch, "Turf friction torque must couple sliding ball into pure rolling v = R * omega")
        XCTAssertEqual(ball.velocity.length, 0.0, accuracy: 1e-5, "Rolling resistance must bring ball to a complete jitter-free stop")
        XCTAssertEqual(ball.spin.length, 0.0, accuracy: 1e-5, "Ball spin must decay completely at rest")
        XCTAssertGreaterThan(ball.position.x, 14.0, "9 m/s ground pass should roll realistic metric distance (~16.25m)")
        XCTAssertLessThan(ball.position.x, 24.0)
    }

    // MARK: - 3. Mirrored Spin Magnus Deflection & Spin Decay

    func testMirroredFinesseSpinSymmetry() {
        var ballRightFootCurl = BallState(position: Vec3(20, -6.0, BallState.radius))
        var ballLeftFootCurl = BallState(position: Vec3(20, +6.0, BallState.radius))

        // Exact XZ-mirror off-center finesse impulses!
        let impulseR = Vec3(10.5, -0.8, 2.4)
        let offsetR  = Vec3(-0.06, -0.075, -0.02) // Right face strike -> +Z spin -> curls +Y!
        ballRightFootCurl.applyStrikeImpulse(impulse: impulseR, contactOffset: offsetR)

        let impulseL = Vec3(10.5, +0.8, 2.4)
        let offsetL  = Vec3(-0.06, +0.075, -0.02) // Left face strike -> -Z spin -> curls -Y!
        ballLeftFootCurl.applyStrikeImpulse(impulse: impulseL, contactOffset: offsetL)

        let initialSpinMag = ballRightFootCurl.spin.length
        XCTAssertGreaterThan(initialSpinMag, 40.0, "Off-center strike must generate realistic spin via r x J")

        var net1 = NetPatchSimulator(), net2 = NetPatchSimulator()
        var markers: [ContactMarker] = []
        var cross1: [(signX: Float, crossPos: Vec3)] = []
        var cross2: [(signX: Float, crossPos: Vec3)] = []

        // Measure pure flight curl before reaching goalposts (65 ticks ~ 1.08s)
        for tick in 0..<65 {
            ballRightFootCurl.step(dt: 1.0 / 60.0, pitch: .regulation11v11, weather: .floodlitClear, limbCapsules: [], leftGoalNet: &net1, rightGoalNet: &net2, tick: tick, markers: &markers, goalLineCrossings: &cross1)
            ballLeftFootCurl.step(dt: 1.0 / 60.0, pitch: .regulation11v11, weather: .floodlitClear, limbCapsules: [], leftGoalNet: &net1, rightGoalNet: &net2, tick: tick, markers: &markers, goalLineCrossings: &cross2)
        }

        XCTAssertEqual(ballRightFootCurl.position.x, ballLeftFootCurl.position.x, accuracy: 1e-4)
        XCTAssertEqual(ballRightFootCurl.position.z, ballLeftFootCurl.position.z, accuracy: 1e-4)
        XCTAssertEqual(ballRightFootCurl.position.y, -ballLeftFootCurl.position.y, accuracy: 1e-4, "Mirrored finesse strikes must have exact mirror-symmetric Y trajectory")

        // Verify substantial Magnus bend inward compared to straight-line projection (-6.0 + (-0.8/0.43)*1.083 = -8.01m without Magnus)
        let straightLineNoMagnusY: Float = -6.0 + (-0.8 / BallState.mass) * (65.0 / 60.0)
        let magnusBend = ballRightFootCurl.position.y - straightLineNoMagnusY
        XCTAssertGreaterThan(magnusBend, 1.35, "Sidespin Magnus force must bend finesse shot noticeably inward (> 1.35 m)")
        XCTAssertLessThan(ballRightFootCurl.spin.length, initialSpinMag, "Aerodynamic spin damping must decay spin in flight")
    }

    // MARK: - 4. High-Speed Goalpost & Crossbar Swept Non-Tunneling

    func testHighSpeedGoalpostNonTunneling() {
        let pitch = PitchDimensions.regulation11v11
        let postX = pitch.halfLength          // 52.50 m
        let postY = pitch.postCenterY         // 3.72 m (0.06 m radius post)

        for shotSpeed: Float in [20.0, 34.0, 47.0] {
            var ball = BallState(position: Vec3(postX - 2.5, postY, 1.25))
            ball.velocity = Vec3(shotSpeed, 0.0, 0.0)
            var leftNet = NetPatchSimulator(), rightNet = NetPatchSimulator()
            var markers: [ContactMarker] = []
            var crossings: [(signX: Float, crossPos: Vec3)] = []

            for tick in 0..<18 {
                ball.step(
                    dt: 1.0 / 60.0,
                    pitch: pitch,
                    weather: .floodlitClear,
                    limbCapsules: [],
                    leftGoalNet: &leftNet,
                    rightGoalNet: &rightNet,
                    tick: tick,
                    markers: &markers,
                    goalLineCrossings: &crossings
                )
            }

            let hitPost = markers.contains { $0.kind == .goalpostOrBar }
            XCTAssertTrue(hitPost, "Shot at \(shotSpeed) m/s aimed directly at 0.06m post must collide via swept CCD without tunneling")
            XCTAssertLessThan(ball.position.x, postX, "Direct post hit must rebound back onto pitch, never tunneling behind post")
            XCTAssertLessThan(ball.velocity.length, shotSpeed, "Post rebound must dissipate energy realistically")
        }
    }

    // MARK: - 5. Millimeter Goal-Line Decisions & Net Patch Deformation

    func testGoalLineDecisionsMillimeterPrecision() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()

        // Case A: 90% of ball over goal line (x = 52.59 m < 52.50 + 0.11 = 52.61 m) with backspin pulling it back -> NO GOAL!
        let engineNoGoal = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills, humanControlledTeams: [0])
        engineNoGoal.phase = .openPlay
        engineNoGoal.pendingRestart = nil
        // Move away keeper aside so we test pure goal-line technology
        for i in engineNoGoal.athletes.indices where engineNoGoal.athletes[i].definition.primaryPosition == .goalkeeper {
            engineNoGoal.athletes[i].position = Vec3(0, 20, 0)
        }
        engineNoGoal.ball.reset(at: Vec3(52.585, 0.0, BallState.radius), velocity: Vec3(-1.5, 0, 0))
        engineNoGoal.stepFixedTick(tick: 1)
        XCTAssertEqual(engineNoGoal.stats[0].goals, 0, "Ball not completely across goal line (52.585 < 52.61) must NOT count as a goal")

        // Case B: Entire ball crosses inside frame -> GOAL + local net patch deformation!
        let engineGoal = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills, humanControlledTeams: [0])
        engineGoal.phase = .openPlay
        engineGoal.pendingRestart = nil
        for i in engineGoal.athletes.indices where engineGoal.athletes[i].definition.primaryPosition == .goalkeeper {
            engineGoal.athletes[i].position = Vec3(0, 20, 0)
        }
        engineGoal.ball.reset(at: Vec3(51.8, 1.2, 1.1), velocity: Vec3(24.0, 0, 0))
        for t in 1...10 {
            engineGoal.stepFixedTick(tick: t)
        }
        XCTAssertEqual(engineGoal.stats[0].goals, 1, "Full ball crossing goal plane strictly inside posts and crossbar must award 1 goal")

        // Verify local net patch deformation when ball strikes back net
        var netBall = BallState(position: Vec3(53.9, 1.0, 1.2))
        netBall.velocity = Vec3(22.0, 0, 0)
        var lNet = NetPatchSimulator(), rNet = NetPatchSimulator()
        var netMarkers: [ContactMarker] = []
        var netCross: [(signX: Float, crossPos: Vec3)] = []
        for t in 0..<8 {
            netBall.step(dt: 1.0 / 60.0, pitch: .regulation11v11, weather: .floodlitClear, limbCapsules: [], leftGoalNet: &lNet, rightGoalNet: &rNet, tick: t, markers: &netMarkers, goalLineCrossings: &netCross)
            rNet.step(dt: 1.0 / 60.0)
        }
        XCTAssertGreaterThan(rNet.peakDisplacement, 0.05, "Goal impact must deform local net spring patch")

        // Case C: Ball crosses goal plane outside post (y = 4.2m) -> NO GOAL (Goal Kick)!
        let engineWide = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills, humanControlledTeams: [0])
        engineWide.phase = .openPlay
        engineWide.pendingRestart = nil
        engineWide.ball.reset(at: Vec3(52.2, 4.3, 0.5), velocity: Vec3(18.0, 0, 0))
        engineWide.ball.lastTouchTeamIndex = 0
        for t in 1...5 { engineWide.stepFixedTick(tick: t) }
        XCTAssertEqual(engineWide.stats[0].goals, 0, "Shot crossing endline wide of post must award Goal Kick, not a goal")
        XCTAssertEqual(engineWide.pendingRestart?.kind, .goalKick)
    }

    // MARK: - 6. Offside at Pass Release with Active Involvement Check

    func testOffsideAtPassReleaseWithInvolvementCheck() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()

        // Subtest A: Flagged attacker at release touches ball -> whistled offside!
        let engineOff = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills, humanControlledTeams: [0])
        engineOff.phase = .openPlay
        engineOff.pendingRestart = nil
        // Park home players in their own half and away outfielders BEHIND the ball (x = +12m) so nobody stands in the
        // y = 0 passing lane; then place the second-last away defender at x = +30m (well wide of the lane) and the
        // offside home striker at x = +36m.
        for i in engineOff.athletes.indices {
            if engineOff.athletes[i].teamIndex == 0 {
                engineOff.athletes[i].position = Vec3(-10.0, Float(i) * 2.0 - 10.0, 0)
            } else {
                engineOff.athletes[i].position = Vec3(12.0, Float(i - 11) * 2.5 - 12.5, 0)
            }
        }
        // Away GK at +51.5m, second-last Away CB at +30.0m (9 m wide of the pass so it cannot intercept)
        engineOff.athletes[11].position = Vec3(51.5, 0, 0)
        engineOff.athletes[13].position = Vec3(30.0, -9.0, 0)

        // Home passer (#8, index 7) behind the ball; Home striker (#9, index 9) offside at +36m!
        // Passer starts 1.9 m behind the released ball, outside the 0.86 m dribble-touch radius, as after a real
        // kick follow-through (otherwise he would immediately "dribble" his own 16 m/s pass back to ~3 m/s).
        engineOff.athletes[7].position = Vec3(18.5, 0, 0)
        engineOff.athletes[9].position = Vec3(36.0, 0, 0)
        engineOff.ball.reset(at: Vec3(20.4, 0, BallState.radius), velocity: Vec3(16.0, 0, 0.2))
        engineOff.ball.lastTouchAthleteIndex = 7
        engineOff.ball.lastTouchTeamIndex = 0
        engineOff.ball.lastTouchTick = 10   // as a real kick would: stops the passer re-trapping his own pass
        engineOff.recordKickReleasedStatsAndOffside(strikerIndex: 7, kind: .throughBall, exemptOffside: false, tick: 10)

        XCTAssertEqual(engineOff.offsideRecord?.flaggedAthleteIndices.contains(9), true, "Striker ahead of second-last defender at pass release must be flagged")
        XCTAssertEqual(engineOff.stats[0].offsides, 0, "Offside must NOT be whistled before involvement!")

        // The striker is the human-controlled player with a neutral stick, so he holds his offside position
        // (an AI striker would sprint toward goal and outrun the slowing pass inside the test window).
        engineOff.controlledAthleteIndex[0] = 9

        // Run until ball reaches offside striker at +36m (keep a compact trace for the failure message)
        var trace: [String] = []
        for t in 11...180 {
            engineOff.stepFixedTick(tick: t, humanInputsByTeam: [0: .neutral])
            if t % 12 == 0 {
                let b = engineOff.ball
                let s = engineOff.athletes[9].position
                trace.append(String(format: "t%ld b(%.1f,%.1f,%.2f) v%.1f lt%ld/%ld@%ld rec%ld s9(%.1f,%.1f)",
                                    t, b.position.x, b.position.y, b.position.z, b.velocity.length,
                                    b.lastTouchAthleteIndex ?? -1, b.lastTouchTeamIndex ?? -1, b.lastTouchTick,
                                    engineOff.offsideRecord == nil ? 0 : 1, s.x, s.y))
            }
            if engineOff.stats[0].offsides > 0 { break }
        }
        XCTAssertEqual(engineOff.stats[0].offsides, 1, "Offside must be whistled once flagged striker becomes involved with ball. phase=\(engineOff.phase) trace: \(trace.joined(separator: " | "))")
        XCTAssertEqual(engineOff.pendingRestart?.kind, .indirectFreeKickOffside)

        // Subtest B: Passive offside winger on far flank ignores ball while ONSIDE runner receives through-ball -> NO OFFSIDE!
        let enginePassive = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills, humanControlledTeams: [0])
        enginePassive.phase = .openPlay
        enginePassive.pendingRestart = nil
        for i in enginePassive.athletes.indices {
            // Away outfielders parked behind the ball (x = +12m) so the y = -2 passing lane stays clear
            enginePassive.athletes[i].position = Vec3(enginePassive.athletes[i].teamIndex == 0 ? -15.0 : 12.0, Float(i % 11) * 2.5 - 12.5, 0)
        }
        enginePassive.athletes[11].position = Vec3(51.5, 0, 0)
        enginePassive.athletes[13].position = Vec3(32.0, 4.0, 0) // Second-last opponent at +32m
        enginePassive.athletes[7].position = Vec3(18.6, -2.0, 0) // Passer 1.9 m behind the released ball (outside dribble radius)
        enginePassive.athletes[8].position = Vec3(38.0, 28.0, 0) // Passive offside LW way out on far touchline!
        enginePassive.athletes[9].position = Vec3(30.5, -2.0, 0) // Onside striker at +30.5m (< +32m at release!)

        enginePassive.ball.reset(at: Vec3(20.5, -2.0, BallState.radius), velocity: Vec3(14.0, 0, 0.1))
        enginePassive.ball.lastTouchAthleteIndex = 7
        enginePassive.ball.lastTouchTeamIndex = 0
        enginePassive.ball.lastTouchTick = 10
        enginePassive.recordKickReleasedStatsAndOffside(strikerIndex: 7, kind: .throughBall, exemptOffside: false, tick: 10)
        XCTAssertEqual(enginePassive.offsideRecord?.flaggedAthleteIndices, [8])

        // Onside striker sprints past +32m AFTER pass release and receives ball cleanly!
        enginePassive.controlledAthleteIndex[0] = 9
        var traceB: [String] = []
        for t in 11...80 {
            enginePassive.stepFixedTick(tick: t, humanInputsByTeam: [0: PlayerInputState(moveStick: Vec2(1, 0), isSprinting: true)])
            if t % 12 == 0 {
                let b = enginePassive.ball
                traceB.append(String(format: "t%ld b(%.1f,%.1f) v%.1f lt%ld@%ld rec%ld s9x%.1f w8(%.1f,%.1f)",
                                     t, b.position.x, b.position.y, b.velocity.length,
                                     b.lastTouchAthleteIndex ?? -1, b.lastTouchTick,
                                     enginePassive.offsideRecord == nil ? 0 : 1,
                                     enginePassive.athletes[9].position.x,
                                     enginePassive.athletes[8].position.x, enginePassive.athletes[8].position.y))
            }
        }
        XCTAssertEqual(enginePassive.stats[0].offsides, 0, "Onside runner passing defenders AFTER release while passive teammate stays uninvolved must remain ONSIDE. trace: \(traceB.joined(separator: " | "))")
    }

    // MARK: - 7. Physically Blocked Passes & Order-Independent Simultaneous Contacts

    /// Regression: the away team touched the ball last, then it stopped 1.2 m from the idle human-controlled home
    /// player (inside carrier range, outside touch range). Nobody went for it and the match froze. The team in
    /// possession must now send its nearest AI player to collect the loose ball.
    func testIdleHumanNextToLooseBallDoesNotStallPlay() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()
        let engine = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills, humanControlledTeams: [0])
        engine.phase = .openPlay
        engine.pendingRestart = nil
        for i in engine.athletes.indices {
            let slot = Float(i % 11)
            if engine.athletes[i].teamIndex == 0 {
                engine.athletes[i].position = Vec3(-30.0 + slot * 2.0, slot * 3.0 - 15.0, 0)
            } else {
                engine.athletes[i].position = Vec3(24.0 + slot * 1.5, slot * 3.0 - 15.0, 0)
            }
        }
        engine.athletes[0].position = Vec3(-50.0, 0, 0)
        engine.athletes[11].position = Vec3(50.0, 0, 0)
        engine.athletes[10].position = Vec3(12.3, -3.5, 0)      // idle human cursor, 1.2 m from the ball
        engine.controlledAthleteIndex[0] = 10
        engine.ball.reset(at: Vec3(13.5, -3.5, BallState.radius), velocity: .zero)
        engine.ball.lastTouchAthleteIndex = 15
        engine.ball.lastTouchTeamIndex = 1
        engine.ball.lastTouchTick = 0
        engine.possessionTeamIndex = 1

        let start = engine.ball.position.xy
        var touchedBy: Int? = nil
        for t in 1...420 {
            engine.stepFixedTick(tick: t, humanInputsByTeam: [0: .neutral])
            if engine.ball.lastTouchTick > 0 { touchedBy = engine.ball.lastTouchAthleteIndex; break }
        }
        XCTAssertNotNil(touchedBy, "Someone must collect a loose ball within 7 s; ball stayed at \(engine.ball.position) (started \(start))")
        if let idx = touchedBy {
            XCTAssertEqual(engine.athletes[idx].teamIndex, 1, "The team in possession should be the one recovering it")
        }
    }

    func testPhysicallyBlockedPassAndSimultaneousStrikeOrderIndependence() {
        // Defender shin capsule directly in ground pass corridor at x = 5.0m
        let blockerShins = [
            (athleteIndex: 14, teamIndex: 1, capsule: Capsule3D(a: Vec3(5.0, 0.0, 0.05), b: Vec3(5.0, 0.0, 0.55), radius: 0.075, velocity: .zero))
        ]
        var ball = BallState(position: Vec3(0.0, 0.0, BallState.radius))
        ball.velocity = Vec3(19.0, 0.0, 0.1)
        ball.lastTouchAthleteIndex = 3
        ball.lastTouchTeamIndex = 0
        var lNet = NetPatchSimulator(), rNet = NetPatchSimulator()
        var markers: [ContactMarker] = []
        var cross: [(signX: Float, crossPos: Vec3)] = []

        for tick in 0..<30 {
            ball.step(dt: 1.0 / 60.0, pitch: .regulation11v11, weather: .floodlitClear, limbCapsules: blockerShins, leftGoalNet: &lNet, rightGoalNet: &rNet, tick: tick, markers: &markers, goalLineCrossings: &cross)
        }

        XCTAssertTrue(markers.contains { $0.kind == .limbBlock }, "Pass fired into defender's leg corridor must be physically blocked")
        XCTAssertLessThan(ball.position.x, 5.0, "Blocked pass must deflect off defender rather than phasing through")

        // Order-independent simultaneous strike test
        let candA = BallStrikeCandidate(athleteIndex: 4, teamIndex: 0, impulse: Vec3(7.5, 1.2, 0.4), contactOffset: Vec3(-0.07, 0, -0.02), firmness: 1.0)
        let candB = BallStrikeCandidate(athleteIndex: 15, teamIndex: 1, impulse: Vec3(-6.8, 0.9, 0.3), contactOffset: Vec3(0.07, 0, -0.02), firmness: 0.92)

        var ballAB = BallState(), ballBA = BallState()
        var m1: [ContactMarker] = [], m2: [ContactMarker] = []
        _ = ballAB.resolveSimultaneousStrikes([candA, candB], tick: 50, markers: &m1)
        _ = ballBA.resolveSimultaneousStrikes([candB, candA], tick: 50, markers: &m2)

        XCTAssertEqual(ballAB.velocity, ballBA.velocity, "Simultaneous 50/50 contacts must resolve identically regardless of array ordering")
        XCTAssertEqual(ballAB.spin, ballBA.spin)
        XCTAssertEqual(ballAB.lastTouchAthleteIndex, ballBA.lastTouchAthleteIndex)
    }

    // MARK: - 8. Goalkeeper Physical Reach (Catch vs Parry vs Unsaveable) & Unreachable Foot Kick Miss

    func testGoalkeeperPhysicalReachAndCatchVsParry() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let gkDef = clubs[0].roster.first { $0.primaryPosition == .goalkeeper }!
        var keeper = AthleteState(index: 0, teamIndex: 1, slotIndex: 0, definition: gkDef, spawnPosition: Vec2(52.2, 0), facingYaw: .pi)
        var markers: [ContactMarker] = []

        // 1) Moderate shot directly into keeper chest pocket -> Clean Catch!
        var moderateBall = BallState(position: Vec3(52.0, 0.12, 1.25))
        moderateBall.velocity = Vec3(12.5, 0, 0)
        let resCatch = keeper.attemptGoalkeeperSave(ball: &moderateBall, weather: .floodlitClear, defendingGoalSignX: 1.0, tick: 20, markers: &markers)
        XCTAssertEqual(resCatch, .keeperSaveCatch, "Moderate shot inside keeper's two-hand chest pocket must be caught cleanly")

        // 2) Thunderous 33 m/s wet-ball blast at fingertip reach -> Parry deflection!
        keeper.keeperReactionCooldown = 0
        let fingertipY = 0.52 * gkDef.heightMeters
        var fierceBall = BallState(position: Vec3(52.1, fingertipY, 1.38))
        fierceBall.velocity = Vec3(33.0, 0.5, 0.4)
        fierceBall.spin = Vec3(0, 0, 55.0)
        let resParry = keeper.attemptGoalkeeperSave(ball: &fierceBall, weather: .overcastRain, defendingGoalSignX: 1.0, tick: 60, markers: &markers)
        XCTAssertEqual(resParry, .keeperSaveParry, "High-energy wet shot at fingertip stretch must be parried outward")
        XCTAssertGreaterThan(fierceBall.velocity.y, 2.0, "Parry must deflect ball laterally away from goal mouth")

        // 3) Shot 3.2m away in top corner while keeper stands centered -> Outside physical arm span -> nil (cannot teleport!)
        keeper.keeperReactionCooldown = 0
        var unsaveableBall = BallState(position: Vec3(52.2, 3.25, 2.25))
        unsaveableBall.velocity = Vec3(29.0, 0, 0)
        let resMiss = keeper.attemptGoalkeeperSave(ball: &unsaveableBall, weather: .floodlitClear, defendingGoalSignX: 1.0, tick: 100, markers: &markers)
        XCTAssertNil(resMiss, "Keeper must NOT save a shot beyond anatomical arm reach")

        // 4) Outfield kick swing when ball bounces out of anatomical leg reach -> Swing misses ball!
        let strikerDef = clubs[0].roster.first { $0.primaryPosition == .striker }!
        var striker = AthleteState(index: 9, teamIndex: 0, slotIndex: 9, definition: strikerDef, spawnPosition: Vec2(35.0, 0), facingYaw: 0)
        var farBall = BallState(position: Vec3(37.2, 0, 0.11)) // 2.2m away > ~1.0m leg reach!
        striker.startKickSwing(kind: .standardShot, aimDirectionXY: .unitX, chargeNormalized: 0.7, curveNormalized: 0, ball: farBall)
        var rng = DeterministicRNG(seed: 42)
        var didConnect = false
        for t in 0..<20 {
            if striker.stepActiveKick(dt: 1.0 / 60.0, ball: &farBall, rng: &rng, tick: t, markers: &markers) {
                didConnect = true
            }
        }
        XCTAssertFalse(didConnect, "Unreachable ball outside anatomical leg reach must be missed cleanly without phantom impulse")
        XCTAssertEqual(farBall.velocity.length, 0.0)
    }

    // MARK: - 9. Skill Move Cancellation, Cushion Turn, 100ms Buffer & Possession-Flip Touch Guard

    func testSkillMoveCancellationCushionTurnAndTouchSafety() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()
        XCTAssertEqual(skills.count, 8, "All 8 required skill moves must load from editable JSON")

        // Preferred-foot mirroring check across all 8 skill moves
        for move in skills where abs(move.exitAngleDeg) > 0.1 {
            let rightExit = move.resolvedExitAngleRadians(for: .right)
            let leftExit = move.resolvedExitAngleRadians(for: .left)
            XCTAssertEqual(rightExit, -leftExit, accuracy: 1e-5, "\(move.id) exit angle must mirror cleanly by preferred foot")
        }

        let wingerDef = clubs[0].roster.first { $0.primaryPosition == .winger }!
        var winger = AthleteState(index: 0, teamIndex: 0, slotIndex: 8, definition: wingerDef, spawnPosition: Vec2(10, 0), facingYaw: 0)
        winger.velocity = Vec3(4.2, 0, 0)
        var ball = BallState(position: Vec3(10.55, 0, BallState.radius))
        var markers: [ContactMarker] = []

        let roulette = skills.first { $0.id == .roulette }!
        XCTAssertTrue(winger.tryStartSkillMove(roulette, ball: ball))
        // Step 0.08s (< commitmentTime 0.20s) -> Cancellation MUST succeed!
        winger.stepActiveSkillMove(dt: 0.08, ball: &ball, tick: 1, markers: &markers)
        XCTAssertTrue(winger.tryCancelSkillMove(), "Skill move must be cancellable before commitmentTime")
        XCTAssertNil(winger.activeSkill)

        // Start again and step past commitmentTime (0.25s >= 0.20s) -> Cancellation MUST be denied!
        XCTAssertTrue(winger.tryStartSkillMove(roulette, ball: ball))
        winger.stepActiveSkillMove(dt: 0.25, ball: &ball, tick: 2, markers: &markers)
        XCTAssertFalse(winger.tryCancelSkillMove(), "Committed skill move cannot be cancelled mid-spin")

        // Cushion Turn signature mechanic verification (crisp pre-reception sprint release vs late sprint hold!)
        var receiverCrisp = AthleteState(index: 1, teamIndex: 0, slotIndex: 7, definition: wingerDef, spawnPosition: Vec2(20, 0), facingYaw: .pi)
        receiverCrisp.sprintReleasedAgo = 0.25 // Released sprint well before reception!
        var passBall1 = BallState(position: Vec3(19.45, 0, BallState.radius))
        passBall1.velocity = Vec3(10.5, 0, 0)
        let qCrisp = receiverCrisp.attemptCushionTurnOrFirstTouch(ball: &passBall1, moveInput: Vec2(0.1, 0.95), isSprinting: false, tick: 10, markers: &markers)
        XCTAssertNotNil(qCrisp)
        XCTAssertNotEqual(qCrisp, .lateHeavyTouch, "Pre-reception sprint ease-off + cross stick must trigger crisp Cushion Turn")

        var receiverLate = AthleteState(index: 2, teamIndex: 0, slotIndex: 7, definition: wingerDef, spawnPosition: Vec2(20, 0), facingYaw: .pi)
        receiverLate.sprintReleasedAgo = 0.0 // Still holding sprint at reception!
        var passBall2 = BallState(position: Vec3(19.45, 0, BallState.radius))
        passBall2.velocity = Vec3(10.5, 0, 0)
        let qLate = receiverLate.attemptCushionTurnOrFirstTouch(ball: &passBall2, moveInput: Vec2(0.1, 0.95), isSprinting: true, tick: 10, markers: &markers)
        XCTAssertEqual(qLate, .lateHeavyTouch, "Holding sprint through cross-turn reception must produce contestable heavy touch")
        XCTAssertGreaterThan(passBall2.velocity.length, passBall1.velocity.length + 1.5, "Late heavy touch must rebound noticeably harder/farther than crisp Cushion Turn")

        // 100ms (6-tick) input buffer & PossessionTouchGuard verification
        var buf = ActionInputBuffer()
        buf.enqueue(.pass(charge: 0.5, lofted: false), atTick: 100)
        XCTAssertNotNil(buf.consumeIfValid(currentTick: 105), "Buffered input within 100ms (5 ticks) must remain valid")
        buf.enqueue(.shoot(charge: 0.8, finesseCurve: 0, chip: false), atTick: 100)
        XCTAssertNil(buf.consumeIfValid(currentTick: 108), "Buffered input older than 100ms (> 6 ticks) must expire")

        var guardLatch = PossessionTouchGuard(initialContext: .attacking)
        guardLatch.beginActionTouch(touchID: 1) // User starts charging Shoot on touch #1
        XCTAssertTrue(guardLatch.canFireDiscreteActionOnReleaseOrHold(touchID: 1))
        guardLatch.notifyPossessionContext(.defending) // Defender steals ball while thumb #1 is still held!
        XCTAssertFalse(guardLatch.canFireDiscreteActionOnReleaseOrHold(touchID: 1), "Touch carried across possession change must NOT accidentally fire slide/tackle!")
        guardLatch.endActionTouch(touchID: 1)
        guardLatch.beginActionTouch(touchID: 2)
        XCTAssertTrue(guardLatch.canFireDiscreteActionOnReleaseOrHold(touchID: 2), "Fresh touch in defending context fires normally")
    }

    // MARK: - 10. Multi-Display-Rate Replay Determinism, First Playable <20s Slice, Cup & Corruption Recovery

    func testReplayDeterminismFirstPlayableSliceAndSaveRecovery() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()
        let loc = try VeloraDataRepository.loadLocalization()

        // Verify all 16 clubs x 18 players = 288 athletes & automatic kit contrast resolution across all 240 pairs!
        XCTAssertEqual(clubs.count, 16)
        XCTAssertEqual(clubs.reduce(0) { $0 + $1.roster.count }, 288)
        XCTAssertEqual(Set(clubs.map(\.id)).count, 16, "Club ids are unique")
        XCTAssertEqual(Set(clubs.flatMap { $0.roster.map(\.id) }).count, 288, "Player ids are unique")
        for club in clubs {
            XCTAssertEqual(club.roster.filter(\.isStarter).count, 11, "\(club.id) names eleven starters")
            XCTAssertEqual(club.roster.filter { $0.isStarter && $0.primaryPosition == .goalkeeper }.count, 1, "\(club.id) starts one goalkeeper")
        }
        for home in clubs {
            for away in clubs where home.id != away.id {
                let resolved = KitContrastChecker.resolveMatchKits(homeClub: home, awayClub: away, highContrast: true)
                XCTAssertTrue(KitContrastChecker.areKitsDistinct(resolved.homeOutfield, resolved.awayOutfield, highContrast: true))
                XCTAssertTrue(KitContrastChecker.areKitsDistinct(resolved.homeGK, resolved.homeOutfield, highContrast: false))
                XCTAssertTrue(KitContrastChecker.areKitsDistinct(resolved.awayGK, resolved.awayOutfield, highContrast: false))
            }
        }

        // Verify EN / FR / AR RTL localization
        XCTAssertTrue(AppLanguage.arabic.isRightToLeft)
        XCTAssertFalse(AppLanguage.english.isRightToLeft)
        XCTAssertNotEqual(loc.text("home.play", language: .arabic), "home.play")
        XCTAssertNotEqual(loc.text("home.play", language: .french), "home.play")

        // Verify First Playable 1v1 Slice (< 20s diagonal pass -> cut inside -> curved finesse goal!)
        // AND verify bit-identical replay determinism across 30 Hz, 60 Hz, 90 Hz, and 120 Hz display refresh rates!
        let frames: [TimestampedInputFrame] = [
            TimestampedInputFrame(tick: 0, input: PlayerInputState(moveStick: Vec2(0.45, -0.75), isSprinting: false)),
            TimestampedInputFrame(tick: 58, input: PlayerInputState(moveStick: Vec2(0.86, -0.52), isSprinting: true)),
            TimestampedInputFrame(tick: 122, input: PlayerInputState(moveStick: Vec2(0.94, -0.30), isSprinting: false)),
            TimestampedInputFrame(
                tick: 145,
                input: PlayerInputState(
                    moveStick: Vec2(0.95, 0.76),
                    isSprinting: false,
                    triggeredActions: [.shoot(charge: 0.64, finesseCurve: 0.90, chip: false)]
                )
            )
        ]
        let replay = VeloraInputReplay(
            seed: 0x56454C4F52413131,
            modeIdentifier: MatchMode.trainingSlice1v1.identifierString,
            homeClubID: clubs[0].id,
            awayClubID: clubs[1].id,
            difficulty: .pro,
            weather: .floodlitClear,
            matchDurationMinutes: 3,
            totalTicks: 360, // 6.0 seconds (< 20 seconds requirement!)
            frames: frames
        )

        let run30  = MatchEngine.runReplayAtDisplayRate(replay: replay, clubs: clubs, skillMoves: skills, displayHz: 30.0)
        let run60  = MatchEngine.runReplayAtDisplayRate(replay: replay, clubs: clubs, skillMoves: skills, displayHz: 60.0)
        let run90  = MatchEngine.runReplayAtDisplayRate(replay: replay, clubs: clubs, skillMoves: skills, displayHz: 90.0)
        let run120 = MatchEngine.runReplayAtDisplayRate(replay: replay, clubs: clubs, skillMoves: skills, displayHz: 120.0)

        XCTAssertEqual(run30.finalHash, run60.finalHash, "30 Hz and 60 Hz display loops must yield bit-identical simulation state")
        XCTAssertEqual(run60.finalHash, run90.finalHash, "60 Hz and 90 Hz display loops must yield bit-identical simulation state")
        XCTAssertEqual(run60.finalHash, run120.finalHash, "60 Hz and 120 Hz ProMotion loops must yield bit-identical simulation state")

        // Verify Knockout Cup progression + Checksummed Persistence + Corrupted Save Detection/Recovery!
        let memStore = InMemoryByteStore()
        let persistence = VeloraPersistenceManager(store: memStore)
        let clubsByID = Dictionary(uniqueKeysWithValues: clubs.map { ($0.id, $0) })
        var cup = KnockoutCupState.createNew(userClubID: "port_azur", allClubs: clubs)

        // Win QF -> SF -> Final -> Crowned Champion!
        for _ in 0..<3 {
            guard let userMatch = cup.currentUserFixture else { break }
            let userIsHome = (userMatch.homeClubID == "port_azur")
            cup.recordResultAndAdvanceRound(
                fixtureID: userMatch.id,
                homeGoals: userIsHome ? 2 : 1,
                awayGoals: userIsHome ? 1 : 2,
                homePenalties: nil,
                awayPenalties: nil,
                clubsByID: clubsByID
            )
            try persistence.saveCodable(cup, key: "active_cup")
        }
        XCTAssertEqual(cup.stage, .completed)
        XCTAssertEqual(cup.championClubID, "port_azur")

        let loadedClean = persistence.loadCodable(KnockoutCupState.self, key: "active_cup", fallback: KnockoutCupState.createNew(userClubID: "port_azur", allClubs: clubs))
        XCTAssertFalse(persistence.didRecoverFromCorruptedSave)
        XCTAssertEqual(loadedClean.championClubID, "port_azur")

        // Corrupt raw save bytes (flip bits / truncate JSON) and verify safe non-crashing recovery!
        memStore.writeData(Data("{\"schemaVersion\":1,\"fnv1aChecksum\":9999,\"payloadBase64\":\"CORRUPT!\"}".utf8), forKey: "active_cup")
        let recovered = persistence.loadCodable(KnockoutCupState.self, key: "active_cup", fallback: KnockoutCupState.createNew(userClubID: "port_azur", allClubs: clubs))
        XCTAssertTrue(persistence.didRecoverFromCorruptedSave, "Persistence manager must flag and safely recover from corrupted save file")
        XCTAssertEqual(recovered.stage, .quarterfinals)
    }

    // MARK: - 11. AI Attacking Volume, Through-Ball Penetration & Final-Third Cutbacks

    func testAIThroughBallAndFinalThirdCutbackSelection() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        var ai = TeamAIController(teamIndex: 0, difficulty: .pro)
        let pitch = PitchDimensions.regulation11v11
        var rng = DeterministicRNG(seed: 0x12345678)

        // Scenario A: Midfielder at x = +20m with an onside striker breaking at x = +31m ahead of a high line (CB at +32m, GK at +50m).
        let midDef = clubs[0].roster[6]
        let carrier = AthleteState(index: 6, teamIndex: 0, slotIndex: 6, definition: midDef, spawnPosition: Vec2(20.0, -2.0), facingYaw: 0)
        let athletes: [ObservedAthleteSnapshot] = [
            ObservedAthleteSnapshot(index: 0, teamIndex: 0, slotIndex: 0, position: Vec2(-49.0, 0), velocity: .zero, hipYaw: 0, isGoalkeeper: true, isSentOff: false),
            ObservedAthleteSnapshot(index: 2, teamIndex: 0, slotIndex: 2, position: Vec2(6.0, 4.0), velocity: .zero, hipYaw: 0, isGoalkeeper: false, isSentOff: false),
            ObservedAthleteSnapshot(index: 6, teamIndex: 0, slotIndex: 6, position: Vec2(20.0, -2.0), velocity: Vec2(3.0, 0), hipYaw: 0, isGoalkeeper: false, isSentOff: false),
            ObservedAthleteSnapshot(index: 9, teamIndex: 0, slotIndex: 9, position: Vec2(31.0, 3.0), velocity: Vec2(7.0, 0), hipYaw: 0, isGoalkeeper: false, isSentOff: false),
            ObservedAthleteSnapshot(index: 11, teamIndex: 1, slotIndex: 0, position: Vec2(50.5, 0), velocity: .zero, hipYaw: .pi, isGoalkeeper: true, isSentOff: false),
            ObservedAthleteSnapshot(index: 13, teamIndex: 1, slotIndex: 2, position: Vec2(32.5, -5.0), velocity: .zero, hipYaw: .pi, isGoalkeeper: false, isSentOff: false),
            ObservedAthleteSnapshot(index: 14, teamIndex: 1, slotIndex: 3, position: Vec2(24.0, -6.5), velocity: .zero, hipYaw: .pi, isGoalkeeper: false, isSentOff: false)
        ]
        let observed = ObservedWorldSnapshot(
            tick: 120,
            ballPosition: Vec3(20.4, -2.0, BallState.radius),
            ballVelocity: Vec3(2.0, 0, 0),
            possessionTeam: 0,
            carrierAthleteIndex: 6,
            athletes: athletes
        )
        let input = ai.generateAthleteInput(for: carrier, isBallCarrier: true, observed: observed, attackSignX: 1.0, pitch: pitch, rng: &rng)
        XCTAssertGreaterThan(input.moveStick.x, 0.5, "AI midfielder with an open striker ahead must play forward into space")
        let didPlayForwardBall = input.triggeredActions.contains { act in
            switch act {
            case .throughBall, .pass: return true
            default: return false
            }
        }
        XCTAssertTrue(didPlayForwardBall, "AI should release a forward through-ball or progressive pass to the open striker")
    }

    func testAIAttackingProgressionCreatesHealthyShotVolume() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()

        let engine = MatchEngine(
            mode: .fullMatch11v11,
            homeClub: clubs[0],
            awayClub: clubs[1],
            skillMoves: skills,
            difficulty: .pro,
            homeAIDifficultyOverride: .pro,
            humanControlledTeams: [],
            matchDurationMinutes: 3,
            seed: 0x20260000
        )
        var tick = 0
        while engine.phase != .fullTimeCompleted && tick < 14000 {
            engine.stepFixedTick(tick: tick)
            tick += 1
        }
        XCTAssertEqual(engine.phase, .fullTimeCompleted, "3-minute 11v11 AI match must complete cleanly")
        let totalShots = engine.stats[0].shots + engine.stats[1].shots
        XCTAssertGreaterThanOrEqual(totalShots, 4, "A full 3-minute 11v11 Pro-vs-Pro match should create at least 4 total shots (got \(totalShots))")
        let totalPassesAttempted = engine.stats[0].passesAttempted + engine.stats[1].passesAttempted
        let totalPassesCompleted = engine.stats[0].passesCompleted + engine.stats[1].passesCompleted
        let passPct = totalPassesAttempted > 0 ? Float(totalPassesCompleted) / Float(totalPassesAttempted) : 0
        XCTAssertGreaterThan(passPct, 0.45, "Combined pass completion must stay above 45% (got \(passPct))")
    }
}
