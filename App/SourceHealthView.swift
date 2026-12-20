import SwiftUI
import AniChillCore

@MainActor
struct SourceHealthView: View {
    @EnvironmentObject private var packages: InstalledModuleStore
    @State private var running = false
    @State private var batch: SourceSearchBatch?
    @State private var task: Task<Void,Never>?
    @State private var current = ""
    @State private var query = ""
    @State private var checkedAt: Date?

    var body: some View {
        List {
            Section {
                Text("Checks runtime startup and catalogue responses for enabled modules. This does not test every episode or video stream.").font(.footnote).foregroundStyle(.secondary)
                TextField("Optional test search", text: $query)
                Button("Check enabled sources") { check() }.disabled(running || packages.sessionGrants.isEmpty)
                if running {
                    HStack { ProgressView(); Text(current).font(.caption); Spacer(); Button("Cancel") { task?.cancel() } }
                }
                if let checkedAt { LabeledContent("Last check", value: checkedAt.formatted(date: .omitted, time: .shortened)) }
            }
            if packages.modules.isEmpty {
                ContentUnavailableView("No installed sources", systemImage: "square.stack.3d.up")
            }
            ForEach(packages.modules) { module in
                Section(module.manifest.name) {
                    if packages.sessionGrants[module.id] == nil {
                        Label("Not enabled", systemImage: "pause.circle").foregroundStyle(.secondary)
                        NavigationLink("Review authorization") { ModuleAuthorizationView(item: module) }
                    } else if let report = batch?.reports.first(where: { $0.sourceID == module.id }) {
                        if let failure = report.failure {
                            Label("Check failed", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                            Text(failure).font(.caption).textSelection(.enabled)
                            if let grant = packages.sessionGrants[module.id], !grant.publisherVerified, report.diagnostic?.reason == .endpoint {
                                NavigationLink("Review source permissions") {
                                    LocalModuleReviewView(item: module, initialScope: grant.payload, suggestedRoute: report.diagnostic?.suggestedRoute)
                                }
                            }
                        } else {
                            Label("Catalogue responded", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            Text("\(report.count) titles returned").font(.caption).foregroundStyle(.secondary)
                        }
                    } else { Label("Enabled · not checked", systemImage: "circle.dashed").foregroundStyle(.secondary) }
                }
            }
        }.navigationTitle("Source health").onDisappear { task?.cancel() }
    }

    private func check() {
        guard !running else { return }
        let items = packages.orderedModules.filter { packages.sessionGrants[$0.id] != nil }
        let grants = packages.sessionGrants
        running = true; batch = nil; checkedAt = nil
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        task = Task { @MainActor in
            defer { running = false; current = "" }
            let response = await UnifiedSourceSearch.runReported(query: term, sourceIDs: items.map(\.id), allowEmpty: true) { id, term in
                guard let item = items.first(where: { $0.id == id }), let grant = grants[id], packages.sessionGrants[id] == grant else { throw ModuleGrantError.invalid }
                current = item.manifest.name
                let engine = try IsolatedModulePreview(authorizedPackage: packages.load(item), grant: grant)
                try await engine.prepare()
                return await engine.catalogueObservation(term, preferDiscovery: true)
            }
            if !Task.isCancelled { batch = response; checkedAt = Date() }
        }
    }
}
