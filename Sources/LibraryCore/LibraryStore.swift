import Foundation

/// Everything the app remembers, in one SQLite file.
public actor LibraryStore {
    private let database: Database
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL?) throws {
        database = try Database(path: url?.path ?? ":memory:")
        try database.execute("""
        CREATE TABLE IF NOT EXISTS titles(key TEXT PRIMARY KEY, body BLOB NOT NULL, updated REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS progress(title TEXT NOT NULL, episode REAL NOT NULL, position REAL NOT NULL, duration REAL NOT NULL,
          watched INTEGER NOT NULL, module TEXT, updated REAL NOT NULL, PRIMARY KEY(title, episode)) WITHOUT ROWID;
        CREATE INDEX IF NOT EXISTS progress_recent ON progress(updated DESC);
        CREATE TABLE IF NOT EXISTS lists(list TEXT NOT NULL, title TEXT NOT NULL, added REAL NOT NULL, PRIMARY KEY(list, title)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS bindings(title TEXT NOT NULL, module TEXT NOT NULL, body BLOB NOT NULL, PRIMARY KEY(title, module)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS hidden(title TEXT PRIMARY KEY, at REAL NOT NULL) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS searches(query TEXT PRIMARY KEY COLLATE NOCASE, at REAL NOT NULL);
        CREATE TABLE IF NOT EXISTS records(kind TEXT NOT NULL, id TEXT NOT NULL, body BLOB NOT NULL, PRIMARY KEY(kind, id)) WITHOUT ROWID;
        CREATE TABLE IF NOT EXISTS cache(key TEXT PRIMARY KEY, body BLOB NOT NULL, stored REAL NOT NULL);
        """)
    }

    // MARK: Titles

    public func save(_ title: Title) throws {
        try database.run("INSERT INTO titles VALUES(?,?,?) ON CONFLICT(key) DO UPDATE SET body=excluded.body, updated=excluded.updated",
                         [.text(title.key), .blob(try encoder.encode(title)), .real(Date().timeIntervalSince1970)])
    }

    public func title(_ key: String) throws -> Title? {
        try database.rows("SELECT body FROM titles WHERE key=?", [.text(key)]) { try decoder.decode(Title.self, from: $0.blob(0)) }.first
    }

    // MARK: Progress

    /// Stores a position. A finished episode stays marked as watched even if
    /// the viewer opens it again.
    public func record(_ progress: WatchProgress) throws {
        let done = progress.watched || WatchProgress.isComplete(position: progress.position, duration: progress.duration)
        try database.run("""
        INSERT INTO progress VALUES(?,?,?,?,?,?,?) ON CONFLICT(title, episode) DO UPDATE SET
          position=excluded.position, duration=CASE WHEN excluded.duration>0 THEN excluded.duration ELSE duration END,
          watched=MAX(watched, excluded.watched), module=COALESCE(excluded.module, module), updated=excluded.updated
        """, [.text(progress.titleKey), .real(progress.episode), .real(progress.position), .real(progress.duration),
              .integer(done ? 1 : 0), .text(progress.moduleId), .real(progress.updatedAt.timeIntervalSince1970)])
        try database.run("DELETE FROM hidden WHERE title=?", [.text(progress.titleKey)])
    }

    public func setWatched(_ watched: Bool, titleKey: String, episodes: [Double]) throws {
        let now = Date().timeIntervalSince1970
        try database.transaction {
            for episode in episodes {
                if watched {
                    try database.run("INSERT INTO progress VALUES(?,?,0,0,1,NULL,?) ON CONFLICT(title, episode) DO UPDATE SET watched=1, updated=excluded.updated",
                                     [.text(titleKey), .real(episode), .real(now)])
                } else {
                    try database.run("DELETE FROM progress WHERE title=? AND episode=?", [.text(titleKey), .real(episode)])
                }
            }
        }
    }

    private static let progressColumns = "p.title, p.episode, p.position, p.duration, p.watched, p.module, p.updated"

    private func progress(_ row: Database.Row, from column: Int32 = 0) -> WatchProgress {
        WatchProgress(titleKey: row.text(column) ?? "", episode: row.real(column + 1), position: row.real(column + 2), duration: row.real(column + 3),
                      watched: row.integer(column + 4) != 0, moduleId: row.text(column + 5), updatedAt: Date(timeIntervalSince1970: row.real(column + 6)))
    }

    public func progress(for titleKey: String) throws -> [WatchProgress] {
        try database.rows("SELECT \(Self.progressColumns) FROM progress p WHERE p.title=? ORDER BY p.episode", [.text(titleKey)]) { progress($0) }
    }

    /// The most recently touched episode of each title.
    public func continueWatching(limit: Int = 20) throws -> [ContinueEntry] {
        let entries = try database.rows("""
        SELECT t.body, \(Self.progressColumns) FROM progress p JOIN titles t ON t.key=p.title
        WHERE p.updated=(SELECT MAX(q.updated) FROM progress q WHERE q.title=p.title)
          AND p.title NOT IN (SELECT title FROM hidden)
        GROUP BY p.title ORDER BY p.updated DESC LIMIT ?
        """, [.integer(Int64(limit * 2))]) { row in
            ContinueEntry(title: try decoder.decode(Title.self, from: row.blob(0)), progress: progress(row, from: 1))
        }
        // A finished series, or one waiting for its next episode, has nothing to continue.
        return Array(entries.filter { entry in
            guard entry.progress.watched else { return true }
            guard let aired = entry.title.airedEpisodes else { return entry.title.format != "MOVIE" }
            return entry.nextEpisode <= Double(aired)
        }.prefix(limit))
    }

    public func hideFromContinue(_ titleKey: String) throws {
        try database.run("INSERT OR REPLACE INTO hidden VALUES(?,?)", [.text(titleKey), .real(Date().timeIntervalSince1970)])
    }

    public func history(limit: Int = 200) throws -> [ContinueEntry] {
        try database.rows("SELECT t.body, \(Self.progressColumns) FROM progress p JOIN titles t ON t.key=p.title ORDER BY p.updated DESC LIMIT ?",
                          [.integer(Int64(limit))]) { row in
            ContinueEntry(title: try decoder.decode(Title.self, from: row.blob(0)), progress: progress(row, from: 1))
        }
    }

    public func clearHistory() throws { try database.run("DELETE FROM progress") }

    // MARK: Lists

    public func set(_ list: LibraryList, _ title: Title, included: Bool) throws {
        if included {
            try save(title)
            try database.run("INSERT OR IGNORE INTO lists VALUES(?,?,?)", [.text(list.rawValue), .text(title.key), .real(Date().timeIntervalSince1970)])
        } else {
            try database.run("DELETE FROM lists WHERE list=? AND title=?", [.text(list.rawValue), .text(title.key)])
        }
    }

    public func contains(_ list: LibraryList, _ titleKey: String) throws -> Bool {
        try !database.rows("SELECT 1 FROM lists WHERE list=? AND title=?", [.text(list.rawValue), .text(titleKey)]) { _ in true }.isEmpty
    }

    public func titles(in list: LibraryList) throws -> [Title] {
        try database.rows("SELECT t.body FROM lists l JOIN titles t ON t.key=l.title WHERE l.list=? ORDER BY l.added DESC", [.text(list.rawValue)]) {
            try decoder.decode(Title.self, from: $0.blob(0))
        }
    }

    /// Genres ranked by how much the viewer watched and saved them.
    public func favoriteGenres(limit: Int = 3) throws -> [String] {
        let titles = try database.rows("""
        SELECT t.body FROM titles t WHERE t.key IN (SELECT title FROM progress UNION SELECT title FROM lists) ORDER BY t.updated DESC LIMIT 60
        """) { try decoder.decode(Title.self, from: $0.blob(0)) }
        var counts: [String: Int] = [:]
        titles.flatMap(\.genres).forEach { counts[$0, default: 0] += 1 }
        return counts.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(limit).map(\.key)
    }

    // MARK: Source matches

    public func bind(_ binding: SourceBinding) throws {
        if !binding.manual, try self.binding(binding.titleKey, binding.moduleId)?.manual == true { return }
        try database.run("INSERT OR REPLACE INTO bindings VALUES(?,?,?)",
                         [.text(binding.titleKey), .text(binding.moduleId), .blob(try encoder.encode(binding))])
    }

    public func binding(_ titleKey: String, _ moduleId: String) throws -> SourceBinding? {
        try database.rows("SELECT body FROM bindings WHERE title=? AND module=?", [.text(titleKey), .text(moduleId)]) {
            try decoder.decode(SourceBinding.self, from: $0.blob(0))
        }.first
    }

    public func removeBindings(module: String) throws { try database.run("DELETE FROM bindings WHERE module=?", [.text(module)]) }

    // MARK: Searches

    public func remember(search: String) throws {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query.count >= 2 else { return }
        try database.run("INSERT INTO searches VALUES(?,?) ON CONFLICT(query) DO UPDATE SET at=excluded.at", [.text(query), .real(Date().timeIntervalSince1970)])
        try database.run("DELETE FROM searches WHERE query NOT IN (SELECT query FROM searches ORDER BY at DESC LIMIT 20)")
    }

    public func recentSearches() throws -> [String] {
        try database.rows("SELECT query FROM searches ORDER BY at DESC LIMIT 12") { $0.text(0) ?? "" }
    }

    public func removeSearch(_ query: String?) throws {
        if let query { try database.run("DELETE FROM searches WHERE query=?", [.text(query)]) } else { try database.run("DELETE FROM searches") }
    }

    // MARK: Generic records (repositories, modules, approvals, downloads)

    public func put<T: Encodable & Sendable>(_ kind: String, id: String, _ value: T) throws {
        try database.run("INSERT OR REPLACE INTO records VALUES(?,?,?)", [.text(kind), .text(id), .blob(try encoder.encode(value))])
    }

    /// Records written by a newer or older version that no longer decode are skipped.
    public func all<T: Decodable & Sendable>(_ kind: String, as type: T.Type) throws -> [T] {
        try database.rows("SELECT body FROM records WHERE kind=? ORDER BY id", [.text(kind)]) { try? decoder.decode(T.self, from: $0.blob(0)) }.compactMap { $0 }
    }

    public func delete(_ kind: String, id: String) throws { try database.run("DELETE FROM records WHERE kind=? AND id=?", [.text(kind), .text(id)]) }

    // MARK: Response cache

    public func cached(_ key: String, maxAge: TimeInterval) throws -> Data? {
        try database.rows("SELECT body FROM cache WHERE key=? AND stored>?", [.text(key), .real(Date().timeIntervalSince1970 - maxAge)]) { $0.blob(0) }.first
    }

    public func cache(_ key: String, _ data: Data) throws {
        try database.run("INSERT OR REPLACE INTO cache VALUES(?,?,?)", [.text(key), .blob(data), .real(Date().timeIntervalSince1970)])
        try database.run("DELETE FROM cache WHERE stored<?", [.real(Date().timeIntervalSince1970 - 14 * 86_400)])
    }

    public func clearCache() throws { try database.run("DELETE FROM cache") }
}
