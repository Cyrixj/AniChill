import XCTest
@testable import LibraryCore

final class LibraryCoreTests: XCTestCase {
    private func title(_ id: Int, _ name: String, episodes: Int? = 12, genres: [String] = [], year: Int? = nil, format: String? = "TV", synonyms: [String] = []) -> Title {
        Title(key: "kitsu:\(id)", catalogueId: id, malId: id, name: name, synonyms: synonyms, genres: genres, year: year, format: format, episodes: episodes)
    }

    func testProgressSurvivesReopening() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite")
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            let store = try LibraryStore(url: file)
            try await store.save(title(1, "One"))
            try await store.record(WatchProgress(titleKey: "kitsu:1", episode: 3, position: 400, duration: 1400, moduleId: "m"))
            try await store.set(.watchlist, title(2, "Two"), included: true)
        }
        let store = try LibraryStore(url: file)
        let entries = try await store.continueWatching()
        XCTAssertEqual(entries.first?.title.name, "One")
        XCTAssertEqual(entries.first?.progress.position, 400)
        let watchlist = try await store.titles(in: .watchlist)
        XCTAssertEqual(watchlist.map(\.name), ["Two"])
    }

    func testContinueWatchingRules() async throws {
        let store = try LibraryStore(url: nil)
        for (id, episodes) in [(1, 12), (2, 3)] { try await store.save(title(id, "T\(id)", episodes: episodes)) }
        let start = Date(timeIntervalSince1970: 1_000_000)
        try await store.record(WatchProgress(titleKey: "kitsu:1", episode: 4, position: 100, duration: 1400, updatedAt: start))
        try await store.record(WatchProgress(titleKey: "kitsu:1", episode: 5, position: 1390, duration: 1400, updatedAt: start + 1))
        try await store.record(WatchProgress(titleKey: "kitsu:2", episode: 3, position: 1390, duration: 1400, updatedAt: start + 2))
        var entries = try await store.continueWatching()
        XCTAssertEqual(entries.map(\.title.key), ["kitsu:1"], "a finished series is not offered")
        XCTAssertEqual(entries.first?.nextEpisode, 6)
        try await store.hideFromContinue("kitsu:1")
        entries = try await store.continueWatching()
        XCTAssertTrue(entries.isEmpty)
        // Watching again brings it back, and a seen episode stays seen.
        try await store.record(WatchProgress(titleKey: "kitsu:1", episode: 5, position: 20, duration: 1400, updatedAt: start + 3))
        let progress = try await store.progress(for: "kitsu:1")
        XCTAssertEqual(progress.map(\.watched), [false, true])
        entries = try await store.continueWatching()
        XCTAssertEqual(entries.count, 1)
    }

    func testWatchedMarksSearchesBindingsAndCache() async throws {
        let store = try LibraryStore(url: nil)
        try await store.setWatched(true, titleKey: "t", episodes: [1, 2, 3])
        try await store.setWatched(false, titleKey: "t", episodes: [2])
        let watched = try await store.progress(for: "t").map(\.episode)
        XCTAssertEqual(watched, [1, 3])
        for query in ["naruto", "bleach", "Naruto", "x"] { try await store.remember(search: query) }
        let searches = try await store.recentSearches()
        XCTAssertEqual(searches.count, 2)
        XCTAssertEqual(searches.first?.lowercased(), "naruto")
        try await store.bind(SourceBinding(titleKey: "t", moduleId: "m", ref: "chosen", name: "C", manual: true))
        try await store.bind(SourceBinding(titleKey: "t", moduleId: "m", ref: "auto", name: "A"))
        let binding = try await store.binding("t", "m")
        XCTAssertEqual(binding?.ref, "chosen")
        try await store.cache("k", Data("v".utf8))
        let fresh = try await store.cached("k", maxAge: 60), stale = try await store.cached("k", maxAge: -1)
        XCTAssertNotNil(fresh)
        XCTAssertNil(stale)
    }

    func testLargeLibraryStaysFast() async throws {
        let store = try LibraryStore(url: nil)
        for id in 1...300 {
            try await store.save(title(id, "Title \(id)", episodes: 24))
            for episode in 1...12 {
                try await store.record(WatchProgress(titleKey: "kitsu:\(id)", episode: Double(episode), position: 300, duration: 1400,
                                                     updatedAt: Date(timeIntervalSince1970: Double(id * 100 + episode))))
            }
        }
        let started = Date()
        let entries = try await store.continueWatching()
        let elapsed = Date().timeIntervalSince(started)
        XCTAssertEqual(entries.count, 20)
        XCTAssertEqual(entries.first?.title.key, "kitsu:300")
        XCTAssertLessThan(elapsed, 0.25, "3,600 saved episodes")
    }

    func testTitleMatching() {
        func same(_ a: String, _ b: String) -> Bool { TitleMatcher.similarity(a, b) >= TitleMatcher.confident }
        XCTAssertTrue(same("Attack on Titan", "Attack on Titan (Dub)"))
        XCTAssertTrue(same("Attack on Titan Season 2", "Attack on Titan 2nd Season"))
        XCTAssertTrue(same("Sword Art Online II", "Sword Art Online 2"))
        XCTAssertTrue(same("Frieren: Beyond Journey's End", "Frieren - Beyond Journeys End"))
        XCTAssertTrue(same("Pokémon", "pokemon (TV)"))
        XCTAssertFalse(same("Attack on Titan", "Attack on Titan Season 3"))
        XCTAssertFalse(same("Naruto", "Naruto Shippuden"))
        XCTAssertFalse(same("One Piece", "One Punch Man"))
        XCTAssertFalse(same("Demon Slayer", "Onigiri"))
        let show = title(5, "Your Name.", year: 2016, format: "MOVIE", synonyms: ["Kimi no Na wa."])
        XCTAssertGreaterThan(TitleMatcher.score(show, names: ["Kimi no Na wa"], year: 2016, format: "Movie"), 0.95)
        XCTAssertEqual(TitleMatcher.score(show, names: ["Anything"], malId: 5), 1)
        XCTAssertEqual(TitleMatcher.score(show, names: ["Your Name."], malId: 6), 0)
    }

    func testSkipTimes() {
        let json = Data(#"{"found":true,"results":[{"interval":{"startTime":70,"endTime":160},"skipType":"op","episodeLength":1420},{"interval":{"startTime":1300,"endTime":1390},"skipType":"ed","episodeLength":1300}]}"#.utf8)
        let marks = AniSkipClient.decode(json, duration: 1421)
        XCTAssertEqual(marks.count, 1, "times for a different cut are ignored")
        XCTAssertTrue(marks[0].isOpening)
    }

    func testFillerReading() async throws {
        let json = Data("""
        {"pagination":{"last_visible_page":3,"has_next_page":true},"data":[{"mal_id":25,"title":"A","filler":false,"recap":false},
          {"mal_id":26,"title":"B","filler":true,"recap":false},{"mal_id":27,"title":"C","filler":false,"recap":true,"score":null}]}
        """.utf8)
        let page = try XCTUnwrap(FillerClient.decode(json))
        XCTAssertEqual(page.kinds, EpisodeKinds(filler: [26], recap: [27]))
        XCTAssertTrue(page.hasMore)
        XCTAssertNil(FillerClient.decode(Data("<html>busy</html>".utf8)))

        // Marks that were read before need no connection.
        let store = try LibraryStore(url: nil)
        try await store.cache("filler:20", JSONEncoder().encode(page.kinds))
        let client = FillerClient(store: store), found = Found()
        let isComplete = await client.kinds(malId: 20, isFinished: true) { await found.set($0) }
        XCTAssertTrue(isComplete)
        let kinds = await found.kinds
        XCTAssertEqual(kinds?.filler, [26])
    }

    func testCatalogueReading() throws {
        let json = Data("""
        {"data":{"id":"1","type":"anime","attributes":{"synopsis":" Text ","titles":{"en":"Cowboy Bebop","en_jp":"Cowboy Bebop","ja_jp":"カウボーイビバップ","th_th":null},
          "canonicalTitle":"Cowboy Bebop","abbreviatedTitles":["COWBOY BEBOP"],"averageRating":"82.27","startDate":"1998-04-03","nextRelease":"2026-12-25T16:00:00.000+09:00",
          "subtype":"TV","status":"finished","posterImage":{"large":"https://m.example.com/l.jpg","meta":{"dimensions":{}}},"coverImage":null,"episodeCount":26,"episodeLength":25,"nsfw":false},
          "relationships":{"genres":{"links":{"self":"x"}},"categories":{"data":[{"type":"categories","id":"9"}]},"mappings":{"data":[{"type":"mappings","id":"3"}]}}},
         "included":[{"id":"9","type":"categories","attributes":{"slug":"science-fiction","nsfw":false}},{"id":"3","type":"mappings","attributes":{"externalSite":"myanimelist/anime","externalId":"1"}}]}
        """.utf8)
        let document = try XCTUnwrap(CatalogueClient.decode(json))
        let title = try XCTUnwrap(document.title(document.data[0]))
        XCTAssertEqual(title.key, "kitsu:1")
        XCTAssertEqual(title.malId, 1)
        XCTAssertEqual(title.genres, ["Sci-Fi"])
        XCTAssertEqual(title.score, 82)
        XCTAssertEqual(title.year, 1998)
        XCTAssertEqual(title.summary, "Text")
        XCTAssertNotNil(title.nextAirsAt)
        var adult = document.data[0]
        adult.attributes?.ageRating = "R18"
        XCTAssertNil(document.title(adult))
    }

    func testEpisodeNames() throws {
        XCTAssertNil(EpisodeInfo.realName("Episode 285"))
        XCTAssertNil(EpisodeInfo.realName(" ep. 12 "))
        XCTAssertNil(EpisodeInfo.realName("7.5"))
        XCTAssertNil(EpisodeInfo.realName(""))
        XCTAssertNil(EpisodeInfo.realName("#4"))
        XCTAssertNil(EpisodeInfo.realName("Full film"))
        XCTAssertEqual(EpisodeInfo.realName("Episode 5: The Road"), "Episode 5: The Road")
        XCTAssertEqual(EpisodeInfo.realName("Asteroid Blues"), "Asteroid Blues")
        XCTAssertEqual([1, 20, 21, 285].map(CatalogueClient.episodePage), [0, 0, 1, 14])
        let json = Data(#"{"data":[{"id":"9","type":"episodes","attributes":{"canonicalTitle":"Asteroid Blues","titles":{"en_us":"Asteroid Blues","ja_jp":null},"number":1,"airdate":"1998-10-24","synopsis":" ","length":25,"thumbnail":{"original":"https://media.kitsu.io/e/1.jpg","meta":{"dimensions":{}}}}},{"id":"10","type":"episodes","attributes":{"canonicalTitle":"Episode 2","titles":{},"number":2,"thumbnail":null}}]}"#.utf8)
        let document = try XCTUnwrap(CatalogueClient.decode(json))
        XCTAssertEqual(document.data.compactMap(document.episode), [
            EpisodeInfo(number: 1, name: "Asteroid Blues", image: "https://media.kitsu.io/e/1.jpg", airDate: "1998-10-24"), EpisodeInfo(number: 2)
        ])
    }

    /// Shows how much the catalogue really knows, long and new shows included.
    func testLiveEpisodes() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANICHILL_LIVE"] == "1", "live tests are off")
        let client = CatalogueClient(store: try LibraryStore(url: nil))
        for (query, page) in [("Cowboy Bebop", 0), ("Bleach", 0), ("Bleach", 14), ("One Piece", 50), ("Attack on Titan", 0), ("Frieren", 0), ("Spy x Family", 0), ("Reincarnated as a Sword", 0)] {
            guard let title = try await client.browse(BrowseFilter(query: query)).titles.first, let id = title.catalogueId else { continue }
            let found = try await client.episodes(id, page: page, isFinished: true)
            print("LIVE episodes \(title.name) (\(id), mal \(title.malId ?? 0)) page \(page): \(found.count), named \(found.filter { $0.name != nil }.count), pictures \(found.filter { $0.image != nil }.count), numbers \(found.first?.number ?? 0)-\(found.last?.number ?? 0); \(found.prefix(5).map { "\($0.number) \($0.name ?? "-") \($0.airDate ?? "-") \($0.image ?? "-")" })")
        }
    }

    func testLiveCatalogue() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANICHILL_LIVE"] == "1", "live tests are off")
        let client = CatalogueClient(store: try LibraryStore(url: nil))
        let home = try await client.home()
        print("LIVE home: trending \(home.trending.count), season \(home.season.count), popular \(home.popular.count), top \(home.topRated.count), upcoming \(home.upcoming.count)")
        print("LIVE trending: \(home.trending.prefix(4).map(\.name)); banners \(home.trending.filter { $0.banner != nil }.count); top: \(home.topRated.prefix(4).map(\.name))")
        print("LIVE season: \(home.season.prefix(6).map(\.name)), with posters \(home.season.filter { $0.poster != nil }.count)")
        for row in [home.trending, home.season, home.popular, home.topRated, home.upcoming] { XCTAssertGreaterThan(row.count, 5) }
        let next = try await client.upcomingEpisodes()
        print("LIVE next episodes: \(next.count) \(next.prefix(5).map { "\($0.title.name) \($0.airsAt)" })")
        XCTAssertFalse(next.isEmpty)
        let found = try await client.browse(BrowseFilter(query: "Cowboy Bebop"))
        XCTAssertEqual(found.titles.first?.catalogueId, 1)
        let details = try await client.details(1)
        print("LIVE details: mal \(String(describing: details.title.malId)), genres \(details.title.genres), relations \(details.relations.map { $0.relation + " " + $0.title.name }), similar \(details.recommendations.prefix(4).map(\.name))")
        XCTAssertEqual(details.title.malId, 1)
        XCTAssertFalse(details.relations.isEmpty)
        XCTAssertFalse(details.recommendations.isEmpty)
        for format in ["TV", "movie", "OVA", "ONA", "special"] {
            let page = try await client.browse(BrowseFilter(format: format))
            XCTAssertFalse(page.titles.isEmpty, format)
        }
        let filtered = try await client.browse(BrowseFilter(genres: ["Sports"], year: 2024, format: "TV", status: "FINISHED", sort: .score))
        XCTAssertFalse(filtered.titles.isEmpty)
        let second = try await client.browse(BrowseFilter(), page: 2)
        XCTAssertFalse(second.titles.isEmpty)
        XCTAssertTrue(second.hasMore)
        for genre in CatalogueClient.genres {
            let page = try await client.browse(BrowseFilter(genres: [genre]))
            XCTAssertGreaterThan(page.titles.count, 5, genre)
        }
    }
}

private actor Found {
    var kinds: EpisodeKinds?
    func set(_ value: EpisodeKinds) { kinds = value }
}

/// Reads the real service, so it runs only when CI sets ANICHILL_LIVE=1.
final class LiveFillerTests: XCTestCase {
    func testNarutoHasFiller() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["ANICHILL_LIVE"] == "1", "live tests are off")
        let found = Found()
        let isComplete = await FillerClient().kinds(malId: 20, isFinished: true) { await found.set($0) }
        let kinds = await found.kinds
        print("LIVE filler: complete \(isComplete), \(kinds?.filler.sorted() ?? []), recaps \(kinds?.recap.sorted() ?? [])")
        XCTAssertTrue(isComplete)
        XCTAssertGreaterThan(kinds?.filler.count ?? 0, 50)
        XCTAssertFalse(kinds?.filler.contains(1) ?? true)
    }
}
