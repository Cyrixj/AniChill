import SwiftUI
import AniChillCore

@MainActor
struct BatchSourceInstallView: View {
    let repo: SavedRepository
    @EnvironmentObject private var packages: InstalledModuleStore
    @Environment(\.dismiss) private var dismiss
    @State private var selected: Set<String> = []
    @State private var task: Task<Void,Never>?
    @State private var started = false
    private var eligible: [ModuleInfo] {
        repo.index.modules.filter { module in SourceCompatibility.evaluate(module).readyForInspection && !packages.modules.contains { $0.id == module.id } }
    }
    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Select up to eight modules. Archives are downloaded and verified, but no module runs automatically.").font(.footnote).foregroundStyle(.secondary)
                    if !started {
                        Button("Select recommended (up to 8)") { selected = Set(eligible.filter { $0.presentation?.recommended == true }.prefix(8).map(\.id)) }
                        Button("Download and save selected (\(selected.count))") {
                            let items = eligible.filter { selected.contains($0.id) }
                            started = true
                            task = Task { await packages.installBatch(items, repositoryURL: repo.url) }
                        }.buttonStyle(.borderedProminent).disabled(selected.isEmpty || packages.busy)
                    }
                    if packages.busy && started {
                        HStack { ProgressView(); Text(packages.batchCurrent).font(.caption); Spacer(); Button("Cancel") { task?.cancel() } }
                    }
                }
                if started {
                    Section("Results") {
                        ForEach(packages.batchOutcomes) { item in
                            VStack(alignment: .leading,spacing: 5) {
                                Label(item.title, systemImage: item.succeeded ? "checkmark.circle.fill" : "exclamationmark.circle").foregroundStyle(item.succeeded ? .green : .orange)
                                Text(item.message).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else {
                    Section("Available modules") {
                        ForEach(eligible) { module in
                            Button {
                                if selected.contains(module.id) { selected.remove(module.id) }
                                else if selected.count < 8 { selected.insert(module.id) }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(module.title).foregroundStyle(.primary)
                                        Text(module.category).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: selected.contains(module.id) ? "checkmark.circle.fill" : "circle").foregroundStyle(.cyan)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }
            }
            .navigationTitle("Install modules")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.disabled(packages.busy) } }
            .interactiveDismissDisabled(packages.busy)
            .onDisappear { task?.cancel() }
        }
    }
}
