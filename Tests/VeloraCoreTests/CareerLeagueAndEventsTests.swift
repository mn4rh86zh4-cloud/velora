import XCTest
#if canImport(VeloraCore)
@testable import VeloraCore
#else
@testable import Velora
#endif

final class CareerLeagueAndEventsTests: XCTestCase {

    // MARK: - League calendar & table

    func testDoubleRoundRobinCalendarIsComplete() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let ids = clubs.map(\.id)
        let league = LeagueSeasonState.createNew(userClubID: ids[0], clubIDs: ids, doubleRoundRobin: true)
        let n = ids.count - (ids.count % 2)

        XCTAssertEqual(league.totalRounds, 2 * (n - 1))
        XCTAssertEqual(league.fixtures.count, n * (n - 1))
        XCTAssertEqual(Set(league.fixtures.map(\.id)).count, league.fixtures.count, "Fixture ids must be unique")

        // Every club plays exactly once per round
        for round in 0..<league.totalRounds {
            let inRound = league.fixtures(inRound: round)
            let teams = inRound.flatMap { [$0.homeClubID, $0.awayClubID] }
            XCTAssertEqual(teams.count, n)
            XCTAssertEqual(Set(teams).count, n, "Round \(round) has a club playing twice")
        }
        // Every ordered pair (home, away) appears exactly once: each club hosts every other club once
        var pairs = Set<String>()
        for f in league.fixtures {
            XCTAssertNotEqual(f.homeClubID, f.awayClubID)
            XCTAssertTrue(pairs.insert("\(f.homeClubID)>\(f.awayClubID)").inserted, "Duplicate fixture \(f.homeClubID) v \(f.awayClubID)")
        }
        // Home/away balance: nobody hosts more than one game above half
        for id in league.clubIDs {
            let homeGames = league.fixtures.filter { $0.homeClubID == id }.count
            XCTAssertEqual(homeGames, n - 1)
        }
    }

    func testSeasonPlaysToCompletionAndTableIsConsistent() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        var career = ManagerCareerState.start(clubID: clubs[0].id, clubs: clubs)
        var rounds = 0
        while !career.season.isComplete && rounds < 200 {
            if let fixture = career.season.userFixtureThisRound, rounds % 2 == 0 {
                let userHome = fixture.homeClubID == career.clubID
                career.recordUserMatch(fixtureID: fixture.id, homeGoals: userHome ? 2 : 0, awayGoals: userHome ? 0 : 1)
            } else {
                career.simulateRound()
            }
            rounds += 1
        }
        XCTAssertTrue(career.season.isComplete)
        XCTAssertTrue(career.season.fixtures.allSatisfy(\.isPlayed))

        let table = career.season.table()
        XCTAssertEqual(table.count, career.season.clubIDs.count)
        let totalPlayed = table.reduce(0) { $0 + $1.played }
        XCTAssertEqual(totalPlayed, career.season.fixtures.count * 2)
        XCTAssertEqual(table.reduce(0) { $0 + $1.goalsFor }, table.reduce(0) { $0 + $1.goalsAgainst })
        for i in 1..<table.count {
            XCTAssertGreaterThanOrEqual(table[i - 1].points, table[i].points, "Table must be sorted by points")
        }
        XCTAssertFalse(career.season.topScorers().isEmpty, "Simulated goals must be credited to scorers")

        let budgetBefore = career.budget
        let summary = try XCTUnwrap(career.startNextSeasonIfComplete())
        XCTAssertEqual(summary.seasonNumber, 1)
        XCTAssertGreaterThan(career.budget, budgetBefore, "Prize money is paid at season end")
        XCTAssertEqual(career.season.seasonNumber, 2)
        XCTAssertEqual(career.season.currentRound, 0)
        XCTAssertEqual(career.history.count, 1)
    }

    // MARK: - Transfers & lineups

    func testTransfersMovePlayersAndKeepValidLineups() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        var career = ManagerCareerState.start(clubID: clubs[0].id, clubs: clubs)
        career.budget = 200_000

        let listing = try XCTUnwrap(career.transferMarket().first)
        let sellerCountBefore = career.squads[listing.fromClubID]?.count ?? 0
        try career.buy(playerID: listing.player.id)
        XCTAssertTrue(career.userSquad.contains { $0.id == listing.player.id })
        XCTAssertEqual(career.squads[listing.fromClubID]?.count, sellerCountBefore - 1)
        XCTAssertEqual(career.budget, 200_000 - listing.fee)
        XCTAssertEqual(Set(career.userSquad.map(\.shirtNumber)).count, career.userSquad.count, "Shirt numbers stay unique")

        // Selling the only goalkeeper is refused
        let keepers = career.userSquad.filter { $0.primaryPosition == .goalkeeper }
        if keepers.count == 1 {
            XCTAssertThrowsError(try career.sell(playerID: keepers[0].id))
        }
        let outfielder = try XCTUnwrap(career.userSquad.last { $0.primaryPosition != .goalkeeper })
        let fee = try career.sell(playerID: outfielder.id)
        XCTAssertGreaterThan(fee, 0)
        XCTAssertFalse(career.userSquad.contains { $0.id == outfielder.id })

        // Every squad still fields eleven starters in slot order with a goalkeeper in slot 0
        for (id, squad) in career.squads {
            let starters = squad.filter(\.isStarter)
            XCTAssertEqual(starters.count, 11, "\(id) must field 11 starters")
            XCTAssertEqual(starters.first?.primaryPosition, .goalkeeper, "\(id) slot 0 must be the goalkeeper")
            XCTAssertTrue(squad.prefix(11).allSatisfy(\.isStarter), "\(id) starters must come first")
        }

        // Too poor to buy
        career.budget = 0
        if let expensive = career.transferMarket().first {
            XCTAssertThrowsError(try career.buy(playerID: expensive.player.id)) { error in
                XCTAssertEqual(error as? CareerError, .insufficientBudget)
            }
        }
    }

    func testTransferMarketAlwaysOffersAffordablePlayersFirst() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        for club in clubs {
            let career = ManagerCareerState.start(clubID: club.id, clubs: clubs)
            let market = career.transferMarket(limit: 14)
            XCTAssertEqual(market.count, 14)
            XCTAssertEqual(Set(market.map(\.id)).count, market.count, "No duplicate listings")
            let affordable = market.filter { $0.fee <= career.budget }
            XCTAssertGreaterThanOrEqual(affordable.count, 7, "\(club.id): half the market must be within the starting budget")
            XCTAssertEqual(Array(market.prefix(affordable.count)).map(\.id), affordable.map(\.id), "Affordable players are listed first")
            XCTAssertFalse(market.contains { $0.fromClubID == club.id }, "Never offered your own players")
            XCTAssertGreaterThanOrEqual(Set(market.map(\.fromClubID)).count, 6, "\(club.id): the market spreads across the league")
            XCTAssertEqual(market.map(\.id), career.transferMarket(limit: 14).map(\.id), "Same list every time it is asked for")
        }
        // Anything listed can be bought even though buy() doesn't rebuild the display list
        var career = ManagerCareerState.start(clubID: clubs[0].id, clubs: clubs)
        career.budget = 500_000
        var sellers = Set<String>()
        let fromDifferentClubs = career.transferMarket(limit: 14).filter { sellers.insert($0.fromClubID).inserted }.prefix(3)
        XCTAssertEqual(fromDifferentClubs.count, 3)
        for listing in fromDifferentClubs {
            XCTAssertNoThrow(try career.buy(playerID: listing.player.id))
        }
    }

    func testCareerStateSurvivesSaveAndLoad() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        var career = ManagerCareerState.start(clubID: clubs[1].id, clubs: clubs)
        career.simulateRound()
        let store = InMemoryByteStore()
        let persistence = VeloraPersistenceManager(store: store)
        try persistence.saveCodable(career, key: "career")
        let loaded = persistence.loadCodable(ManagerCareerState.self, key: "career", fallback: ManagerCareerState.start(clubID: clubs[0].id, clubs: clubs))
        XCTAssertEqual(loaded, career)
    }

    // MARK: - Event challenges & scenario starts

    func testChallengeGoalsAreEvaluatedOnFinalScore() {
        let catalog = VeloraEventCatalog.challenges
        XCTAssertGreaterThanOrEqual(catalog.count, 6)
        XCTAssertEqual(Set(catalog.map(\.id)).count, catalog.count)

        let lateShow = catalog.first { $0.id == "late_show" }!
        XCTAssertFalse(lateShow.isCompleted(finalHomeGoals: 0, finalAwayGoals: 1))
        XCTAssertTrue(lateShow.isCompleted(finalHomeGoals: 1, finalAwayGoals: 1))

        let hatTrick = catalog.first { $0.id == "hat_trick_hunt" }!
        XCTAssertFalse(hatTrick.isCompleted(finalHomeGoals: 2, finalAwayGoals: 0))
        XCTAssertTrue(hatTrick.isCompleted(finalHomeGoals: 3, finalAwayGoals: 2))

        let wall = catalog.first { $0.id == "the_wall" }!
        XCTAssertTrue(wall.isCompleted(finalHomeGoals: 0, finalAwayGoals: 0))
        XCTAssertFalse(wall.isCompleted(finalHomeGoals: 3, finalAwayGoals: 1))

        var progress = EventProgressState()
        XCTAssertTrue(progress.record(lateShow, finalHomeGoals: 2, finalAwayGoals: 1))
        XCTAssertTrue(progress.record(lateShow, finalHomeGoals: 2, finalAwayGoals: 1))
        XCTAssertEqual(progress.stars, lateShow.rewardStars, "Stars are awarded once per challenge")
        XCTAssertEqual(progress.attempts["late_show"], 2)
    }

    func testScenarioStartSetsScoreClockAndSendOffs() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()
        let engine = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills,
                                 humanControlledTeams: [0], matchDurationMinutes: 5)
        engine.applyScenarioStart(homeGoals: 1, awayGoals: 0, startMinute: 60, homeSentOff: 1)
        XCTAssertEqual(engine.stats[0].goals, 1)
        XCTAssertEqual(engine.halfNumber, 2)
        XCTAssertTrue((59...60).contains(engine.displayMatchMinute), "clock should read 60', got \(engine.displayMatchMinute)")
        XCTAssertEqual(engine.athletes.filter { $0.teamIndex == 0 && $0.isSentOff }.count, 1)
        XCTAssertEqual(engine.athletes.filter { $0.teamIndex == 1 && $0.isSentOff }.count, 0)

        // The scenario plays on to full time
        var tick = 0
        while engine.phase != .fullTimeCompleted && tick < 20_000 {
            engine.stepFixedTick(tick: tick, humanInputsByTeam: [0: .neutral])
            tick += 1
        }
        XCTAssertEqual(engine.phase, .fullTimeCompleted, "A 60' start must reach full time")
        XCTAssertLessThan(tick, 13_000, "Only the last 30 minutes are played (a full 5-minute match is 18,000 ticks)")
    }

    /// Kickoffs after a goal (and at half-time) must not revive sent-off players, undo substitutions or refill stamina;
    /// starters are placed in the formation slots that fit them whatever the roster order.
    func testKickoffRespawnKeepsSendOffsAndFatigueAndSlotsFitRoles() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let skills = try VeloraDataRepository.loadSkillMoves()
        let engine = MatchEngine(mode: .fullMatch11v11, homeClub: clubs[0], awayClub: clubs[1], skillMoves: skills,
                                 humanControlledTeams: [0])

        // Every side: goalkeeper in slot 0; a 4-2-3-1 puts its striker in slot 10
        for team in 0...1 {
            XCTAssertEqual(engine.athletes.first { $0.teamIndex == team && $0.slotIndex == 0 }?.definition.primaryPosition, .goalkeeper)
        }
        if clubs[1].defaultTactics.formation == .f4231 {
            XCTAssertEqual(engine.athletes.first { $0.teamIndex == 1 && $0.slotIndex == 10 }?.definition.primaryPosition, .striker)
        }

        engine.applyScenarioStart(homeGoals: 0, awayGoals: 0, startMinute: 20, homeSentOff: 1)
        let sentOff = try XCTUnwrap(engine.athletes.first { $0.teamIndex == 0 && $0.isSentOff })
        let tiredIndex = try XCTUnwrap(engine.athletes.first { $0.teamIndex == 1 && $0.slotIndex == 6 }).index
        engine.athletes[tiredIndex].stamina = 0.4

        // Home scores (first half: home attacks +X), which triggers the kickoff respawn
        engine.phase = .openPlay
        engine.pendingRestart = nil
        for i in engine.athletes.indices where engine.athletes[i].definition.primaryPosition == .goalkeeper {
            engine.athletes[i].position = Vec3(0, 20, 0)
        }
        engine.ball.reset(at: Vec3(51.8, 1.2, 1.1), velocity: Vec3(24.0, 0, 0))
        var tick = 1
        while engine.stats[0].goals == 0 && tick < 30 {
            engine.stepFixedTick(tick: tick)
            tick += 1
        }
        XCTAssertEqual(engine.stats[0].goals, 1)
        XCTAssertTrue(engine.athletes[sentOff.index].isSentOff, "A sent-off player must not come back after a goal")
        XCTAssertEqual(engine.athletes.filter { $0.teamIndex == 0 && $0.isSentOff }.count, 1)
        XCTAssertGreaterThan(abs(engine.athletes[sentOff.index].position.y), engine.pitch.halfWidth, "Sent-off player stays off the pitch")
        XCTAssertLessThan(engine.athletes[tiredIndex].stamina, 0.6, "Stamina carries across kickoffs")
        let restart = try XCTUnwrap(engine.pendingRestart)
        XCTAssertEqual(restart.kind, .kickoff)
        XCTAssertFalse(engine.athletes[restart.takerAthleteIndex].isSentOff, "The kickoff taker must be on the pitch")
    }

    func testOpponentResolutionForChallenges() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        let user = clubs[0]
        for challenge in VeloraEventCatalog.challenges {
            let opponent = try XCTUnwrap(challenge.resolveOpponent(userClubID: user.id, clubs: clubs))
            XCTAssertNotEqual(opponent.id, user.id)
        }
    }

    func testCareerFormationChangeAndStarterSwap() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        var career = ManagerCareerState.start(clubID: clubs[0].id, clubs: clubs)

        career.setUserFormation(.f343)
        XCTAssertEqual(career.userFormation, .f343)
        XCTAssertEqual(career.club(clubs[0]).defaultTactics.formation, .f343)
        XCTAssertEqual(career.userSquad.filter(\.isStarter).count, 11)
        XCTAssertEqual(career.userSquad.first?.primaryPosition, .goalkeeper)

        let starterOutfield = career.userSquad[9]
        let benchOutfield = try XCTUnwrap(career.userSquad.dropFirst(11).first { $0.primaryPosition != .goalkeeper })
        XCTAssertTrue(career.swapUserSquadPlayers(playerAID: starterOutfield.id, playerBID: benchOutfield.id))
        XCTAssertEqual(career.userSquad[9].id, benchOutfield.id, "Bench player should move into starter slot 9")
        XCTAssertTrue(career.userSquad[9].isStarter)
        XCTAssertFalse(career.userSquad.first(where: { $0.id == starterOutfield.id })?.isStarter ?? true)
        XCTAssertEqual(career.userSquad.filter(\.isStarter).count, 11)

        // Swapping an outfielder into GK slot 0 must be refused
        let gk = career.userSquad[0]
        XCTAssertFalse(career.swapUserSquadPlayers(playerAID: gk.id, playerBID: benchOutfield.id))
        XCTAssertEqual(career.userSquad[0].id, gk.id)
    }

    func testOffSeasonPlayerDevelopmentIsDeterministic() throws {
        let clubs = try VeloraDataRepository.loadClubs()
        var careerA = ManagerCareerState.start(clubID: clubs[0].id, clubs: clubs, seed: 0xABCDEF01)
        var careerB = ManagerCareerState.start(clubID: clubs[0].id, clubs: clubs, seed: 0xABCDEF01)

        while !careerA.season.isComplete {
            careerA.simulateRound()
            careerB.simulateRound()
        }
        let squadsBefore = careerA.squads
        _ = careerA.startNextSeasonIfComplete()
        _ = careerB.startNextSeasonIfComplete()

        XCTAssertEqual(careerA.squads, careerB.squads, "Off-season squad progression must be bit-identical for identical seeds")
        XCTAssertNotEqual(careerA.squads, squadsBefore, "Off-season progression should update player attributes between seasons")
        for (id, squad) in careerA.squads {
            XCTAssertEqual(squad.filter(\.isStarter).count, 11, "\(id) keeps 11 starters after season rollover")
            XCTAssertEqual(squad.first?.primaryPosition, .goalkeeper, "\(id) keeps GK in slot 0 after season rollover")
            for p in squad {
                XCTAssertTrue((20...95).contains(p.attributes.pace))
                XCTAssertTrue((20...95).contains(p.attributes.passing))
                XCTAssertTrue((20...95).contains(p.attributes.shooting))
                XCTAssertTrue((20...95).contains(p.attributes.defending))
            }
        }
    }

    func testAllEventChallengesHaveCompleteTrilingualLocalization() throws {
        let loc = try VeloraDataRepository.loadLocalization()
        XCTAssertGreaterThanOrEqual(VeloraEventCatalog.challenges.count, 12)
        for challenge in VeloraEventCatalog.challenges {
            let titleKey = "event.\(challenge.id).title"
            let briefKey = "event.\(challenge.id).brief"
            for lang in AppLanguage.allCases {
                XCTAssertNotEqual(loc.text(titleKey, language: lang), titleKey, "Missing \(lang.rawValue) title for \(challenge.id)")
                XCTAssertNotEqual(loc.text(briefKey, language: lang), briefKey, "Missing \(lang.rawValue) brief for \(challenge.id)")
            }
        }
    }
}
