import Foundation

// MARK: - Quick Result Simulator (rating-based Poisson) shared by League, Career and the Cup

/// Instant results for fixtures the user does not play. Team strength is the mean position-fit overall of the
/// starting eleven; goals are Poisson draws whose means shift with the strength gap and home advantage.
public enum QuickResultSimulator {
    public static func strength(ofSquad squad: [PlayerDefinition]) -> Float {
        let starters = squad.filter(\.isStarter)
        let pool = starters.isEmpty ? squad : starters
        guard !pool.isEmpty else { return 70.0 }
        let total = pool.reduce(0) { $0 + $1.attributes.overall(for: $1.primaryPosition) }
        return Float(total) / Float(pool.count)
    }

    public static func samplePoisson(lambda: Float, rng: inout DeterministicRNG) -> Int {
        let limit = exp(-max(0.05, lambda))
        var k = 0
        var p: Float = 1.0
        repeat {
            k += 1
            p *= max(1e-5, rng.nextFloat())
        } while p > limit && k < 10
        return k - 1
    }

    /// `homeBoost` / `awayBoost` add rating points (morale, form) on top of squad strength.
    public static func simulate(
        homeStrength: Float,
        awayStrength: Float,
        rng: inout DeterministicRNG,
        homeBoost: Float = 0,
        awayBoost: Float = 0
    ) -> (home: Int, away: Int) {
        let gap = (homeStrength + homeBoost + 1.5) - (awayStrength + awayBoost)
        let homeLambda = MathUtil.clamp(1.30 + gap * 0.075, 0.25, 4.0)
        let awayLambda = MathUtil.clamp(1.05 - gap * 0.075, 0.20, 3.6)
        return (samplePoisson(lambda: homeLambda, rng: &rng), samplePoisson(lambda: awayLambda, rng: &rng))
    }

    /// Picks a scorer for a simulated goal, weighted toward strikers, wingers and good finishers.
    public static func pickScorer(from squad: [PlayerDefinition], rng: inout DeterministicRNG) -> PlayerDefinition? {
        let starters = squad.filter { $0.isStarter && $0.primaryPosition != .goalkeeper }
        let pool = starters.isEmpty ? squad.filter { $0.primaryPosition != .goalkeeper } : starters
        guard !pool.isEmpty else { return nil }
        func weight(_ p: PlayerDefinition) -> Float {
            let roleWeight: Float
            switch p.primaryPosition {
            case .striker: roleWeight = 5.0
            case .winger: roleWeight = 3.0
            case .centralMid: roleWeight = 1.6
            case .defensiveMid, .fullBack: roleWeight = 0.7
            case .centerBack: roleWeight = 0.6
            case .goalkeeper: roleWeight = 0.0
            }
            return roleWeight * (0.4 + Float(p.attributes.shooting) / 100.0)
        }
        let total = pool.reduce(Float(0)) { $0 + weight($1) }
        var roll = rng.nextFloat() * total
        for p in pool {
            roll -= weight(p)
            if roll <= 0 { return p }
        }
        return pool.last
    }
}

// MARK: - Squad Lineup Builder

public enum SquadLineupBuilder {
    /// Re-orders a squad so the best fit for each formation slot starts, in slot order (goalkeeper first, as the
    /// match engine expects), and everyone else becomes a substitute ordered by shirt number.
    public static func arrange(_ squad: [PlayerDefinition], formation: FormationID) -> [PlayerDefinition] {
        var pool = squad
        var starters: [PlayerDefinition] = []
        for anchor in formation.anchors {
            guard !pool.isEmpty else { break }
            let natural = pool.indices.filter { pool[$0].primaryPosition == anchor.slotRole }
            let candidates: [Int]
            if !natural.isEmpty {
                candidates = natural
            } else if anchor.slotRole == .goalkeeper {
                candidates = Array(pool.indices)
            } else {
                let outfield = pool.indices.filter { pool[$0].primaryPosition != .goalkeeper }
                candidates = outfield.isEmpty ? Array(pool.indices) : outfield
            }
            var bestIndex = candidates[0]
            for idx in candidates.dropFirst()
            where pool[idx].attributes.overall(for: anchor.slotRole) > pool[bestIndex].attributes.overall(for: anchor.slotRole) {
                bestIndex = idx
            }
            var chosen = pool.remove(at: bestIndex)
            chosen.isStarter = true
            starters.append(chosen)
        }
        let subs = pool
            .map { p -> PlayerDefinition in
                var sub = p
                sub.isStarter = false
                return sub
            }
            .sorted { $0.shirtNumber < $1.shirtNumber }
        return starters + subs
    }

    /// Lowest shirt number from 2...99 that nobody in `squad` wears (1 is kept for goalkeepers).
    public static func freeShirtNumber(in squad: [PlayerDefinition], preferred: Int) -> Int {
        let taken = Set(squad.map(\.shirtNumber))
        if !taken.contains(preferred) && preferred >= 1 && preferred <= 99 { return preferred }
        return (2...99).first { !taken.contains($0) } ?? 99
    }
}

// MARK: - League Season (double round robin, table, top scorers)

public struct LeagueFixture: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var round: Int
    public var homeClubID: String
    public var awayClubID: String
    public var homeGoals: Int?
    public var awayGoals: Int?

    public init(id: String, round: Int, homeClubID: String, awayClubID: String) {
        self.id = id
        self.round = round
        self.homeClubID = homeClubID
        self.awayClubID = awayClubID
    }

    public var isPlayed: Bool { homeGoals != nil && awayGoals != nil }

    public func involves(_ clubID: String) -> Bool {
        homeClubID == clubID || awayClubID == clubID
    }
}

public struct LeagueTableRow: Sendable, Codable, Equatable {
    public var clubID: String
    public var played = 0
    public var won = 0
    public var drawn = 0
    public var lost = 0
    public var goalsFor = 0
    public var goalsAgainst = 0

    public init(clubID: String) {
        self.clubID = clubID
    }

    public var goalDifference: Int { goalsFor - goalsAgainst }
    public var points: Int { won * 3 + drawn }
}

public struct LeagueSeasonState: Sendable, Codable, Equatable {
    public var seasonNumber: Int
    public var userClubID: String
    public var clubIDs: [String]
    public var fixtures: [LeagueFixture]
    public var currentRound: Int
    public var totalRounds: Int
    public var seed: UInt64
    /// Goals per player id this season (user matches and simulated matches)
    public var goalsByPlayer: [String: Int]

    /// Builds a round-robin calendar with the circle method: every club plays once per round and meets every
    /// other club once (or twice, home and away, with `doubleRoundRobin`). Needs an even number of clubs; with an
    /// odd count the last non-user club sits out the season.
    public static func createNew(
        userClubID: String,
        clubIDs: [String],
        doubleRoundRobin: Bool = true,
        seasonNumber: Int = 1,
        seed: UInt64 = 0x56454C4F52414C47
    ) -> LeagueSeasonState {
        var ids: [String] = []
        for id in clubIDs where !ids.contains(id) { ids.append(id) }
        if !ids.contains(userClubID) { ids.insert(userClubID, at: 0) }
        if ids.count % 2 == 1, let dropIndex = ids.lastIndex(where: { $0 != userClubID }) {
            ids.remove(at: dropIndex)
        }

        var rng = DeterministicRNG(seed: seed)
        if ids.count > 1 {
            for i in stride(from: ids.count - 1, through: 1, by: -1) {
                ids.swapAt(i, rng.nextInt(upperBound: i + 1))
            }
        }

        let n = ids.count
        var fixtures: [LeagueFixture] = []
        guard n >= 2 else {
            return LeagueSeasonState(seasonNumber: seasonNumber, userClubID: userClubID, clubIDs: ids, fixtures: [],
                                     currentRound: 0, totalRounds: 0, seed: seed, goalsByPlayer: [:])
        }
        var rotation = ids
        let firstLegRounds = n - 1
        for round in 0..<firstLegRounds {
            for i in 0..<(n / 2) {
                let a = rotation[i]
                let b = rotation[n - 1 - i]
                let aAtHome = (i == 0) ? (round % 2 == 0) : ((round + i) % 2 == 0)
                fixtures.append(LeagueFixture(
                    id: "S\(seasonNumber)_R\(round + 1)_M\(i + 1)",
                    round: round,
                    homeClubID: aAtHome ? a : b,
                    awayClubID: aAtHome ? b : a
                ))
            }
            let last = rotation.removeLast()
            rotation.insert(last, at: 1)
        }
        if doubleRoundRobin {
            let firstLeg = fixtures
            for f in firstLeg {
                let round = f.round + firstLegRounds
                let match = f.id.split(separator: "_").last.map(String.init) ?? "M"
                fixtures.append(LeagueFixture(
                    id: "S\(seasonNumber)_R\(round + 1)_\(match)",
                    round: round,
                    homeClubID: f.awayClubID,
                    awayClubID: f.homeClubID
                ))
            }
        }

        return LeagueSeasonState(
            seasonNumber: seasonNumber,
            userClubID: userClubID,
            clubIDs: ids,
            fixtures: fixtures,
            currentRound: 0,
            totalRounds: doubleRoundRobin ? firstLegRounds * 2 : firstLegRounds,
            seed: seed,
            goalsByPlayer: [:]
        )
    }

    public var isComplete: Bool { currentRound >= totalRounds }

    public func fixtures(inRound round: Int) -> [LeagueFixture] {
        fixtures.filter { $0.round == round }
    }

    /// The user's unplayed fixture in the current round, if any.
    public var userFixtureThisRound: LeagueFixture? {
        fixtures.first { $0.round == currentRound && !$0.isPlayed && $0.involves(userClubID) }
    }

    /// League table sorted by points, goal difference, goals scored, then club id (stable and deterministic).
    public func table() -> [LeagueTableRow] {
        var rows: [String: LeagueTableRow] = [:]
        for id in clubIDs { rows[id] = LeagueTableRow(clubID: id) }
        for f in fixtures {
            guard let hg = f.homeGoals, let ag = f.awayGoals else { continue }
            var home = rows[f.homeClubID] ?? LeagueTableRow(clubID: f.homeClubID)
            var away = rows[f.awayClubID] ?? LeagueTableRow(clubID: f.awayClubID)
            home.played += 1
            away.played += 1
            home.goalsFor += hg
            home.goalsAgainst += ag
            away.goalsFor += ag
            away.goalsAgainst += hg
            if hg > ag {
                home.won += 1
                away.lost += 1
            } else if hg < ag {
                away.won += 1
                home.lost += 1
            } else {
                home.drawn += 1
                away.drawn += 1
            }
            rows[f.homeClubID] = home
            rows[f.awayClubID] = away
        }
        return rows.values.sorted { a, b in
            if a.points != b.points { return a.points > b.points }
            if a.goalDifference != b.goalDifference { return a.goalDifference > b.goalDifference }
            if a.goalsFor != b.goalsFor { return a.goalsFor > b.goalsFor }
            return a.clubID < b.clubID
        }
    }

    /// 1-based table position.
    public func position(of clubID: String) -> Int {
        (table().firstIndex { $0.clubID == clubID } ?? (clubIDs.count - 1)) + 1
    }

    /// Records the user's result (if they played), simulates every other unplayed fixture of the current round and
    /// moves to the next round. `boosts` adds rating points per club (e.g. the career squad's morale).
    public mutating func completeCurrentRound(
        userResult: (fixtureID: String, homeGoals: Int, awayGoals: Int)?,
        scorerIDs: [String] = [],
        squadsByClubID: [String: [PlayerDefinition]],
        boosts: [String: Float] = [:]
    ) {
        guard !isComplete else { return }
        var rng = DeterministicRNG(seed: seed ^ (UInt64(currentRound + 1) &* 0x9E37_79B9_7F4A_7C15))
        for i in fixtures.indices where fixtures[i].round == currentRound && !fixtures[i].isPlayed {
            if let result = userResult, fixtures[i].id == result.fixtureID {
                fixtures[i].homeGoals = result.homeGoals
                fixtures[i].awayGoals = result.awayGoals
                for id in scorerIDs { goalsByPlayer[id, default: 0] += 1 } // both sides' scorers from the played match
                continue
            }
            let homeSquad = squadsByClubID[fixtures[i].homeClubID] ?? []
            let awaySquad = squadsByClubID[fixtures[i].awayClubID] ?? []
            let score = QuickResultSimulator.simulate(
                homeStrength: QuickResultSimulator.strength(ofSquad: homeSquad),
                awayStrength: QuickResultSimulator.strength(ofSquad: awaySquad),
                rng: &rng,
                homeBoost: boosts[fixtures[i].homeClubID] ?? 0,
                awayBoost: boosts[fixtures[i].awayClubID] ?? 0
            )
            fixtures[i].homeGoals = score.home
            fixtures[i].awayGoals = score.away
            for _ in 0..<score.home {
                if let p = QuickResultSimulator.pickScorer(from: homeSquad, rng: &rng) { goalsByPlayer[p.id, default: 0] += 1 }
            }
            for _ in 0..<score.away {
                if let p = QuickResultSimulator.pickScorer(from: awaySquad, rng: &rng) { goalsByPlayer[p.id, default: 0] += 1 }
            }
        }
        currentRound += 1
    }

    /// Top scorers as (player id, goals), most goals first.
    public func topScorers(limit: Int = 5) -> [(playerID: String, goals: Int)] {
        goalsByPlayer
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map { (playerID: $0.key, goals: $0.value) }
    }
}

// MARK: - Manager Career (squads, budget, transfers, board objective, morale, seasons)

public struct CareerSeasonSummary: Sendable, Codable, Equatable {
    public var seasonNumber: Int
    public var finalPosition: Int
    public var points: Int
    public var objectivePosition: Int
    public var objectiveMet: Bool
    public var prizeMoney: Int
    public var championClubID: String
}

public struct TransferListing: Sendable, Codable, Equatable, Identifiable {
    public var player: PlayerDefinition
    public var fromClubID: String
    public var fee: Int

    public var id: String { player.id }
}

public enum CareerError: Error, Equatable {
    case notFound
    case insufficientBudget
    case squadFull
    case squadTooSmall
    case sellerSquadTooSmall
    case lastGoalkeeper
    case seasonFinished
}

public struct ManagerCareerState: Sendable, Codable, Equatable {
    public var managerName: String
    public var clubID: String
    /// Every club's current squad, ordered as the match engine expects (starters in formation slot order first)
    public var squads: [String: [PlayerDefinition]]
    public var formations: [String: FormationID]
    /// Transfer budget in thousands of Velora credits
    public var budget: Int
    public var season: LeagueSeasonState
    /// Board target: finish at this table position or better
    public var objectivePosition: Int
    /// 0...1; above 0.5 lifts the user squad in simulated matches, below it drags them down
    public var morale: Float
    public var history: [CareerSeasonSummary]
    public var transferLog: [String]
    public var leagueTitles: Int
    public var seed: UInt64

    public static let minimumSquadSize = 16
    public static let maximumSquadSize = 25

    public static func start(
        clubID: String,
        clubs: [ClubDefinition],
        managerName: String = "Manager",
        seed: UInt64 = 0x56454C4F52414341,
        doubleRoundRobin: Bool? = nil
    ) -> ManagerCareerState {
        var squads: [String: [PlayerDefinition]] = [:]
        var formations: [String: FormationID] = [:]
        for club in clubs {
            formations[club.id] = club.defaultTactics.formation
            squads[club.id] = SquadLineupBuilder.arrange(club.roster, formation: club.defaultTactics.formation)
        }
        // Home-and-away seasons for small leagues; with more than 10 clubs everyone meets once (15 rounds for 16)
        let homeAndAway = doubleRoundRobin ?? (clubs.count <= 10)
        let season = LeagueSeasonState.createNew(userClubID: clubID, clubIDs: clubs.map(\.id),
                                                 doubleRoundRobin: homeAndAway, seasonNumber: 1, seed: seed)
        var career = ManagerCareerState(
            managerName: managerName,
            clubID: clubID,
            squads: squads,
            formations: formations,
            budget: 0,
            season: season,
            objectivePosition: 1,
            morale: 0.6,
            history: [],
            transferLog: [],
            leagueTitles: 0,
            seed: seed
        )
        career.setBoardTargets()
        return career
    }

    /// Board objective and budget from the club's strength rank: favourites must win the league with a modest
    /// budget; underdogs need a mid-table finish and get more money to build.
    private mutating func setBoardTargets() {
        let ranked = season.clubIDs.sorted { strength(of: $0) > strength(of: $1) }
        let rank = (ranked.firstIndex(of: clubID) ?? ranked.count / 2) + 1
        let clubCount = max(2, ranked.count)
        switch rank {
        case 1...2: objectivePosition = 1
        case 3...4: objectivePosition = 3
        default: objectivePosition = min(clubCount, max(4, rank - 2))
        }
        budget += 6_000 + rank * 650
    }

    public func strength(of clubID: String) -> Float {
        QuickResultSimulator.strength(ofSquad: squads[clubID] ?? [])
    }

    public var userSquad: [PlayerDefinition] { squads[clubID] ?? [] }

    /// `base` with this career's squad and formation for that club (use when starting a match).
    public func club(_ base: ClubDefinition) -> ClubDefinition {
        var c = base
        if let squad = squads[base.id], !squad.isEmpty { c.roster = squad }
        if let formation = formations[base.id] { c.defaultTactics.formation = formation }
        return c
    }

    public var userFormation: FormationID {
        formations[clubID] ?? .f433
    }

    /// Switches the user's career formation and arranges the best fit into every slot.
    public mutating func setUserFormation(_ formation: FormationID) {
        formations[clubID] = formation
        if let squad = squads[clubID] {
            squads[clubID] = SquadLineupBuilder.arrange(squad, formation: formation)
        }
    }

    /// Swaps two players in the user's career squad (e.g. a starter with a bench substitute), preserving slot 0 as
    /// a goalkeeper so the match engine always receives a valid starting XI.
    @discardableResult
    public mutating func swapUserSquadPlayers(playerAID: String, playerBID: String) -> Bool {
        guard playerAID != playerBID, var squad = squads[clubID],
              let idxA = squad.firstIndex(where: { $0.id == playerAID }),
              let idxB = squad.firstIndex(where: { $0.id == playerBID }) else { return false }
        // Slot 0 is strictly the starting goalkeeper
        if idxA == 0 && squad[idxB].primaryPosition != .goalkeeper { return false }
        if idxB == 0 && squad[idxA].primaryPosition != .goalkeeper { return false }
        squad.swapAt(idxA, idxB)
        for i in squad.indices {
            squad[i].isStarter = (i < 11)
        }
        squads[clubID] = squad
        return true
    }

    /// Market value in thousands: grows ~12% per overall point (60 -> 900k, 70 -> 2.8M, 80 -> 8.7M).
    public static func marketValue(of player: PlayerDefinition) -> Int {
        let ovr = Float(player.attributes.overall(for: player.primaryPosition))
        let raw = pow(1.12, ovr - 60.0) * 900.0
        return max(150, Int((raw / 50.0).rounded()) * 50)
    }

    /// Every player another club could sell right now (clubs above the minimum squad size), at the asking fee
    public func allAvailableListings() -> [TransferListing] {
        var listings: [TransferListing] = []
        for (id, squad) in squads.sorted(by: { $0.key < $1.key }) where id != clubID && squad.count > Self.minimumSquadSize {
            for p in squad {
                listings.append(TransferListing(player: p, fromClubID: id, fee: Int(Float(Self.marketValue(of: p)) * 1.15)))
            }
        }
        return listings
    }

    /// Players other clubs will sell this round: a few headline stars, then a rotating pick in which at least half of
    /// the list is within the current budget. Affordable players come first (best first), then the rest by fee.
    /// Deterministic for a given season, round and budget.
    public func transferMarket(limit: Int = 12) -> [TransferListing] {
        let listings = allAvailableListings()
        let salt = UInt64(season.seasonNumber * 101 + season.currentRound)
        func rotation(_ l: TransferListing) -> UInt64 {
            var h: UInt64 = 1469598103934665603 ^ salt
            for b in l.player.id.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
            // Final avalanche so players whose ids share a club prefix don't cluster together
            h ^= h >> 33; h = h &* 0xff51afd7ed558ccd
            h ^= h >> 33; h = h &* 0xc4ceb9fe1a85ec53
            h ^= h >> 33
            return h
        }
        // At most two players from any one club, so the list shows the whole league
        func clubHasRoom(_ l: TransferListing, in list: [TransferListing]) -> Bool {
            list.filter { $0.fromClubID == l.fromClubID }.count < 2
        }
        let shuffled = listings.sorted { rotation($0) < rotation($1) }
        let stars = listings
            .sorted {
                let a = $0.player.attributes.overall(for: $0.player.primaryPosition)
                let b = $1.player.attributes.overall(for: $1.player.primaryPosition)
                return a != b ? a > b : $0.id < $1.id
            }
            .prefix(limit / 3)
        var result: [TransferListing] = Array(stars)
        // Make sure the user can actually buy someone: fill up to half the list with affordable players first
        let affordableTarget = max(1, limit / 2)
        for l in shuffled where l.fee <= budget
            && result.filter({ $0.fee <= budget }).count < affordableTarget
            && result.count < limit
            && clubHasRoom(l, in: result)
            && !result.contains(where: { $0.id == l.id }) {
            result.append(l)
        }
        for l in shuffled where result.count < limit && clubHasRoom(l, in: result) && !result.contains(where: { $0.id == l.id }) {
            result.append(l)
        }
        // Small leagues may not have enough clubs for the cap; fill up without it
        for l in shuffled where result.count < limit && !result.contains(where: { $0.id == l.id }) {
            result.append(l)
        }
        func overall(_ l: TransferListing) -> Int { l.player.attributes.overall(for: l.player.primaryPosition) }
        return result.sorted { a, b in
            let aFits = a.fee <= budget, bFits = b.fee <= budget
            if aFits != bFits { return aFits }
            if aFits { return overall(a) != overall(b) ? overall(a) > overall(b) : a.fee > b.fee }
            return a.fee != b.fee ? a.fee < b.fee : a.id < b.id
        }
    }

    public mutating func buy(playerID: String) throws {
        guard !season.isComplete else { throw CareerError.seasonFinished }
        guard let listing = allAvailableListings().first(where: { $0.player.id == playerID }) else { throw CareerError.notFound }
        guard budget >= listing.fee else { throw CareerError.insufficientBudget }
        guard userSquad.count < Self.maximumSquadSize else { throw CareerError.squadFull }
        guard var seller = squads[listing.fromClubID], seller.count > Self.minimumSquadSize else { throw CareerError.sellerSquadTooSmall }

        seller.removeAll { $0.id == playerID }
        var buyer = userSquad
        var player = listing.player
        player.shirtNumber = SquadLineupBuilder.freeShirtNumber(in: buyer, preferred: player.shirtNumber)
        buyer.append(player)

        squads[listing.fromClubID] = SquadLineupBuilder.arrange(seller, formation: formations[listing.fromClubID] ?? .f433)
        squads[clubID] = SquadLineupBuilder.arrange(buyer, formation: formations[clubID] ?? .f433)
        budget -= listing.fee
        morale = min(1.0, morale + 0.05)
        transferLog.append("IN  \(player.displayShortName) from \(listing.fromClubID) for \(listing.fee)k")
    }

    /// Sells to the AI club with the most room; returns the fee received (in thousands).
    @discardableResult
    public mutating func sell(playerID: String) throws -> Int {
        guard !season.isComplete else { throw CareerError.seasonFinished }
        var squad = userSquad
        guard let player = squad.first(where: { $0.id == playerID }) else { throw CareerError.notFound }
        guard squad.count > Self.minimumSquadSize else { throw CareerError.squadTooSmall }
        if player.primaryPosition == .goalkeeper && squad.filter({ $0.primaryPosition == .goalkeeper }).count <= 1 {
            throw CareerError.lastGoalkeeper
        }
        let buyerID = squads
            .filter { $0.key != clubID && $0.value.count < Self.maximumSquadSize }
            .min { a, b in a.value.count != b.value.count ? a.value.count < b.value.count : a.key < b.key }?
            .key
        guard let destination = buyerID, var buyer = squads[destination] else { throw CareerError.notFound }

        let fee = Int(Float(Self.marketValue(of: player)) * 0.9)
        squad.removeAll { $0.id == playerID }
        var moved = player
        moved.shirtNumber = SquadLineupBuilder.freeShirtNumber(in: buyer, preferred: player.shirtNumber)
        buyer.append(moved)
        squads[clubID] = SquadLineupBuilder.arrange(squad, formation: formations[clubID] ?? .f433)
        squads[destination] = SquadLineupBuilder.arrange(buyer, formation: formations[destination] ?? .f433)
        budget += fee
        transferLog.append("OUT \(player.displayShortName) to \(destination) for \(fee)k")
        return fee
    }

    /// Morale as rating points for simulated matches (-2...+2).
    public var moraleBoost: Float { (morale - 0.5) * 4.0 }

    /// After the user plays their league match: store the result and the scorers, adjust morale, simulate the
    /// rest of the round.
    public mutating func recordUserMatch(fixtureID: String, homeGoals: Int, awayGoals: Int, scorerIDs: [String] = []) {
        // Only the current round's unplayed fixture can be recorded (a repeated full-time call is ignored)
        guard let fixture = season.fixtures.first(where: { $0.id == fixtureID && !$0.isPlayed && $0.round == season.currentRound })
        else { return }
        let userIsHome = fixture.homeClubID == clubID
        let scored = userIsHome ? homeGoals : awayGoals
        let conceded = userIsHome ? awayGoals : homeGoals
        adjustMorale(scored: scored, conceded: conceded)
        season.completeCurrentRound(
            userResult: (fixtureID: fixtureID, homeGoals: homeGoals, awayGoals: awayGoals),
            scorerIDs: scorerIDs,
            squadsByClubID: squads,
            boosts: [clubID: moraleBoost]
        )
    }

    /// "Simulate" button: the whole round, the user's fixture included, is decided by the quick simulator.
    public mutating func simulateRound() {
        let before = season.userFixtureThisRound
        season.completeCurrentRound(userResult: nil, squadsByClubID: squads, boosts: [clubID: moraleBoost])
        if let f = before, let played = season.fixtures.first(where: { $0.id == f.id }),
           let hg = played.homeGoals, let ag = played.awayGoals {
            let userIsHome = played.homeClubID == clubID
            adjustMorale(scored: userIsHome ? hg : ag, conceded: userIsHome ? ag : hg)
        }
    }

    private mutating func adjustMorale(scored: Int, conceded: Int) {
        let delta: Float = scored > conceded ? 0.08 : (scored == conceded ? 0.0 : -0.08)
        morale = MathUtil.clamp(morale * 0.92 + 0.04 + delta, 0.1, 1.0)
    }

    /// Closes a finished season: prize money by position, a bonus for meeting the board objective, then a new
    /// calendar. Returns the summary of the season that just ended (nil while it is still running).
    @discardableResult
    public mutating func startNextSeasonIfComplete() -> CareerSeasonSummary? {
        guard season.isComplete else { return nil }
        let table = season.table()
        let position = season.position(of: clubID)
        let points = table.first { $0.clubID == clubID }?.points ?? 0
        let clubCount = max(2, season.clubIDs.count)
        let objectiveMet = position <= objectivePosition
        let prize = (clubCount + 1 - position) * 700 + (objectiveMet ? 3_000 : 0) + (position == 1 ? 5_000 : 0)
        let summary = CareerSeasonSummary(
            seasonNumber: season.seasonNumber,
            finalPosition: position,
            points: points,
            objectivePosition: objectivePosition,
            objectiveMet: objectiveMet,
            prizeMoney: prize,
            championClubID: table.first?.clubID ?? clubID
        )
        history.append(summary)
        if position == 1 { leagueTitles += 1 }
        budget += prize
        morale = objectiveMet ? max(morale, 0.65) : min(morale, 0.45)
        developSquadsBetweenSeasons(completedSeason: season.seasonNumber)
        let homeAndAway = season.totalRounds > max(1, season.clubIDs.count - 1)
        season = LeagueSeasonState.createNew(
            userClubID: clubID,
            clubIDs: season.clubIDs,
            doubleRoundRobin: homeAndAway,
            seasonNumber: season.seasonNumber + 1,
            seed: seed &+ UInt64(season.seasonNumber) &* 0x2545_F491_4F6C_DD1D
        )
        setBoardTargets()
        return summary
    }

    /// Deterministic off-season player progression across all clubs: emerging players (<76 OVR) grow faster,
    /// peak players hold steady or nudge up, and elite veterans (83+) show slight wear. AI clubs re-pick their best XI.
    private mutating func developSquadsBetweenSeasons(completedSeason: Int) {
        var rng = DeterministicRNG(seed: seed ^ (UInt64(completedSeason) &* 0x517C_C1B7_2722_0A95))
        let sortedClubIDs = squads.keys.sorted()
        for cid in sortedClubIDs {
            guard var squad = squads[cid] else { continue }
            for i in squad.indices {
                let pos = squad[i].primaryPosition
                let ovr = squad[i].attributes.overall(for: pos)
                let delta: Int
                if ovr < 76 {
                    delta = rng.nextInt(upperBound: 3) // 0, +1, or +2
                } else if ovr <= 82 {
                    delta = rng.nextInt(upperBound: 3) - 1 // -1, 0, or +1 (biased neutral)
                } else {
                    delta = rng.nextInt(upperBound: 2) - 1 // -1 or 0
                }
                if delta != 0 {
                    func bump(_ v: Int, floor: Int = 35) -> Int { max(floor, min(95, v + delta)) }
                    var attr = squad[i].attributes
                    attr.pace = bump(attr.pace, floor: 50)
                    attr.acceleration = bump(attr.acceleration, floor: 50)
                    attr.dribbling = bump(attr.dribbling, floor: 40)
                    attr.passing = bump(attr.passing, floor: 45)
                    attr.shooting = bump(attr.shooting, floor: 35)
                    attr.defending = bump(attr.defending, floor: 30)
                    attr.physical = bump(attr.physical, floor: 45)
                    attr.composure = bump(attr.composure, floor: 50)
                    if pos == .goalkeeper {
                        attr.goalkeeping = max(40, min(92, attr.goalkeeping + delta))
                    }
                    squad[i].attributes = attr
                }
            }
            if cid != clubID {
                squads[cid] = SquadLineupBuilder.arrange(squad, formation: formations[cid] ?? .f433)
            } else {
                squads[cid] = squad
            }
        }
    }
}

// MARK: - Offline Event Challenges

public enum ChallengeGoal: String, Sendable, Codable, CaseIterable {
    case win
    case avoidDefeat
    case cleanSheet
    case scoreThree
    case winByTwo
}

public enum ChallengeOpponent: String, Sendable, Codable {
    case strongest     // best squad that is not the user's
    case weakest
    case closestRival  // nearest in strength
}

public struct MatchChallengeDefinition: Sendable, Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var brief: String
    public var opponent: ChallengeOpponent
    public var difficulty: AIDifficulty
    public var weather: PitchWeather
    public var startMinute: Int
    public var startHomeGoals: Int
    public var startAwayGoals: Int
    public var homeSentOff: Int
    public var goal: ChallengeGoal
    public var rewardStars: Int

    /// The user is always the home side. Goals are final totals, including the scenario's starting score.
    public func isCompleted(finalHomeGoals: Int, finalAwayGoals: Int) -> Bool {
        switch goal {
        case .win: return finalHomeGoals > finalAwayGoals
        case .avoidDefeat: return finalHomeGoals >= finalAwayGoals
        case .cleanSheet: return finalAwayGoals == startAwayGoals && finalHomeGoals >= finalAwayGoals
        case .scoreThree: return finalHomeGoals - startHomeGoals >= 3
        case .winByTwo: return finalHomeGoals - finalAwayGoals >= 2
        }
    }

    public func resolveOpponent(userClubID: String, clubs: [ClubDefinition]) -> ClubDefinition? {
        let others = clubs.filter { $0.id != userClubID }
        guard !others.isEmpty else { return nil }
        let userStrength = QuickResultSimulator.strength(ofSquad: clubs.first { $0.id == userClubID }?.roster ?? [])
        func s(_ c: ClubDefinition) -> Float { QuickResultSimulator.strength(ofSquad: c.roster) }
        switch opponent {
        case .strongest: return others.max { s($0) < s($1) }
        case .weakest: return others.min { s($0) < s($1) }
        case .closestRival: return others.min { abs(s($0) - userStrength) < abs(s($1) - userStrength) }
        }
    }
}

public enum VeloraEventCatalog {
    /// Original offline challenge set; every challenge can be replayed, stars are awarded once.
    public static let challenges: [MatchChallengeDefinition] = [
        MatchChallengeDefinition(id: "late_show", title: "The Late Show", brief: "0-1 down at 70'. Rescue at least a point.",
                                 opponent: .closestRival, difficulty: .pro, weather: .floodlitClear, startMinute: 70,
                                 startHomeGoals: 0, startAwayGoals: 1, homeSentOff: 0, goal: .avoidDefeat, rewardStars: 1),
        MatchChallengeDefinition(id: "full_turnaround", title: "Full Turnaround", brief: "0-2 down after 55'. Win it.",
                                 opponent: .closestRival, difficulty: .pro, weather: .goldenDusk, startMinute: 55,
                                 startHomeGoals: 0, startAwayGoals: 2, homeSentOff: 0, goal: .win, rewardStars: 3),
        MatchChallengeDefinition(id: "ten_men", title: "Ten Men Stand", brief: "1-0 up at 60' with ten men. Hold on and win.",
                                 opponent: .strongest, difficulty: .elite, weather: .overcastRain, startMinute: 60,
                                 startHomeGoals: 1, startAwayGoals: 0, homeSentOff: 1, goal: .win, rewardStars: 2),
        MatchChallengeDefinition(id: "storm_derby", title: "Storm Derby", brief: "Full match in the rain against your closest rival. Win.",
                                 opponent: .closestRival, difficulty: .pro, weather: .overcastRain, startMinute: 0,
                                 startHomeGoals: 0, startAwayGoals: 0, homeSentOff: 0, goal: .win, rewardStars: 2),
        MatchChallengeDefinition(id: "the_wall", title: "The Wall", brief: "Keep a clean sheet against the strongest side.",
                                 opponent: .strongest, difficulty: .elite, weather: .floodlitClear, startMinute: 0,
                                 startHomeGoals: 0, startAwayGoals: 0, homeSentOff: 0, goal: .cleanSheet, rewardStars: 2),
        MatchChallengeDefinition(id: "hat_trick_hunt", title: "Hat-Trick Hunt", brief: "Score three goals in one match.",
                                 opponent: .weakest, difficulty: .club, weather: .goldenDusk, startMinute: 0,
                                 startHomeGoals: 0, startAwayGoals: 0, homeSentOff: 0, goal: .scoreThree, rewardStars: 1),
        MatchChallengeDefinition(id: "final_push", title: "Final Push", brief: "1-1 at 80'. Find the winner.",
                                 opponent: .strongest, difficulty: .pro, weather: .goldenDusk, startMinute: 80,
                                 startHomeGoals: 1, startAwayGoals: 1, homeSentOff: 0, goal: .win, rewardStars: 2),
        MatchChallengeDefinition(id: "masterclass", title: "Masterclass", brief: "Beat the strongest side on Master by two goals.",
                                 opponent: .strongest, difficulty: .master, weather: .floodlitClear, startMinute: 0,
                                 startHomeGoals: 0, startAwayGoals: 0, homeSentOff: 0, goal: .winByTwo, rewardStars: 3),
        MatchChallengeDefinition(id: "stoppage_miracle", title: "Stoppage Miracle", brief: "0-1 down at 82'. Find a late equalizer.",
                                 opponent: .strongest, difficulty: .pro, weather: .floodlitClear, startMinute: 82,
                                 startHomeGoals: 0, startAwayGoals: 1, homeSentOff: 0, goal: .avoidDefeat, rewardStars: 2),
        MatchChallengeDefinition(id: "rain_fortress", title: "Rain Fortress", brief: "1-0 up at 65' in heavy rain. Keep a clean sheet.",
                                 opponent: .strongest, difficulty: .elite, weather: .overcastRain, startMinute: 65,
                                 startHomeGoals: 1, startAwayGoals: 0, homeSentOff: 0, goal: .cleanSheet, rewardStars: 2),
        MatchChallengeDefinition(id: "goal_feast", title: "Goal Feast", brief: "Score three goals against your closest rival.",
                                 opponent: .closestRival, difficulty: .pro, weather: .goldenDusk, startMinute: 0,
                                 startHomeGoals: 0, startAwayGoals: 0, homeSentOff: 0, goal: .scoreThree, rewardStars: 2),
        MatchChallengeDefinition(id: "underdog_upset", title: "Underdog Upset", brief: "0-1 down at 60' with ten men on Master. Avoid defeat.",
                                 opponent: .strongest, difficulty: .master, weather: .overcastRain, startMinute: 60,
                                 startHomeGoals: 0, startAwayGoals: 1, homeSentOff: 1, goal: .avoidDefeat, rewardStars: 3)
    ]
}

public struct EventProgressState: Sendable, Codable, Equatable {
    public var completedChallengeIDs: [String]
    public var stars: Int
    public var attempts: [String: Int]

    public init() {
        completedChallengeIDs = []
        stars = 0
        attempts = [:]
    }

    public func isCompleted(_ id: String) -> Bool { completedChallengeIDs.contains(id) }

    /// Records an attempt; returns true when it completed the challenge. Stars are only awarded the first time.
    @discardableResult
    public mutating func record(_ challenge: MatchChallengeDefinition, finalHomeGoals: Int, finalAwayGoals: Int) -> Bool {
        attempts[challenge.id, default: 0] += 1
        let done = challenge.isCompleted(finalHomeGoals: finalHomeGoals, finalAwayGoals: finalAwayGoals)
        if done && !completedChallengeIDs.contains(challenge.id) {
            completedChallengeIDs.append(challenge.id)
            stars += challenge.rewardStars
        }
        return done
    }
}
