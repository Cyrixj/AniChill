import Foundation

public struct SourceSearchResult: Equatable {
    public let sourceID: String
    public let card: ModuleCard
}
public struct SourceSearchObservation: Equatable {
    public let cards: [ModuleCard]
    public let issue: String?
    public let diagnostic: SourceRequestDiagnostic?

    public init(cards: [ModuleCard], issue: String? = nil, diagnostic: SourceRequestDiagnostic? = nil) {
        self.cards = cards
        self.issue = issue
        self.diagnostic = diagnostic
    }
}
public struct SourceSearchReport: Equatable {
    public let sourceID: String
    public let count: Int
    public let failure: String?
    public let diagnostic: SourceRequestDiagnostic?
}
public struct SourceSearchBatch: Equatable {
    public let results: [SourceSearchResult]
    public let reports: [SourceSearchReport]
}

/// Bounded fan-out, one WebKit runtime at a time. Failures never hide other sources.
@MainActor
public enum UnifiedSourceSearch {
    public static func run(query: String, sourceIDs: [String], allowEmpty: Bool = false, search: (String, String) async throws -> [ModuleCard]) async -> SourceSearchBatch {
        await runReported(query: query, sourceIDs: sourceIDs, allowEmpty: allowEmpty) { id, term in
            SourceSearchObservation(cards: try await search(id, term))
        }
    }

    public static func runReported(query: String, sourceIDs: [String], allowEmpty: Bool = false, search: (String, String) async throws -> SourceSearchObservation) async -> SourceSearchBatch {
        let query = String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
        guard allowEmpty || !query.isEmpty else { return SourceSearchBatch(results: [], reports: []) }
        var seen = Set<String>(), results: [SourceSearchResult] = [], reports: [SourceSearchReport] = []
        for id in sourceIDs.prefix(24) {
            guard !Task.isCancelled else { break }
            guard seen.insert(id).inserted else { continue }
            do {
                let observation = try await search(id, query)
                guard !Task.isCancelled else { break }
                var cards = Set<String>()
                let bounded = observation.cards.prefix(100).filter { cards.insert($0.id).inserted }
                results += bounded.map { SourceSearchResult(sourceID: id, card: $0) }
                reports.append(SourceSearchReport(sourceID: id, count: bounded.count, failure: observation.issue, diagnostic: observation.diagnostic))
            } catch {
                reports.append(SourceSearchReport(sourceID: id, count: 0, failure: SourceFailure.message(stage: "Search", error: error), diagnostic: nil))
            }
        }
        return SourceSearchBatch(results: results, reports: reports)
    }
}
