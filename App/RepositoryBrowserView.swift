import SwiftUI
import AniChillCore

@MainActor
struct RepositoryBrowserView: View {
    let repositoryURL: String
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var packages: InstalledModuleStore
    @Environment(\.dismiss) private var dismiss
    @State private var kind: CatalogueKind = .videos
    @State private var category: String?
    @State private var query = ""
    @State private var filter = "All"
    @State private var removeConfirm = false
    @State private var batchSheet = false
    private var repo: SavedRepository? { state.repositories.first(where: { $0.url == repositoryURL }) }

    private func visible(_ modules: [ModuleInfo]) -> [ModuleInfo] {
        SourceCatalogue.filter(modules, kind: kind, category: category, query: query).filter { module in
            let installed = packages.modules.first { $0.id == module.id }
            let status = packages.updateStatus(module, repositoryURL: repositoryURL)
            switch filter {
            case "Installed": return installed != nil
            case "Enabled": return packages.sessionGrants[module.id] != nil
            case "Updates": return status == .versionChanged || status == .republished
            default: return true
            }
        }
    }

    var body: some View {
        List {
            if let repo {
                Section {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(repo.index.modules.filter(\.isVideo).count) video modules").font(.title3.bold())
                            Text("\(repo.index.modules.count) total · \(repo.index.modules.filter { m in packages.modules.contains { $0.id == m.id } }.count) installed").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button { Task { await state.importRepository(repositoryURL) } } label: {
                            if state.importing { ProgressView() } else { Image(systemName: "arrow.clockwise").font(.title3) }
                        }.disabled(state.importing).accessibilityLabel("Refresh catalogue")
                    }
                    Picker("Catalogue", selection: $kind) {
                        ForEach(CatalogueKind.allCases) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented)
                    Button { batchSheet = true } label: { Label("Install multiple modules", systemImage: "square.stack.badge.plus") }.disabled(packages.busy)
                    Picker("Category", selection: $category) {
                        Text("All categories").tag(String?.none)
                        ForEach(SourceCatalogue.categories(repo.index.modules, kind: kind), id: \.self) { Text($0).tag(Optional($0)) }
                    }
                    Picker("Status", selection: $filter) {
                        ForEach(["All","Installed","Enabled","Updates"], id: \.self) { Text($0).tag($0) }
                    }.pickerStyle(.segmented)
                }
                let shown = visible(repo.index.modules)
                Section("\(shown.count) modules") {
                    if shown.isEmpty { Text("No matching modules").foregroundStyle(.secondary) }
                    ForEach(shown) { module in
                        NavigationLink { ModuleDetail(module: module, repositoryURL: repositoryURL) } label: {
                            HStack(spacing: 12) {
                                Image(systemName: module.isVideo ? "play.rectangle.fill" : "square.stack").font(.title2).foregroundStyle(.cyan).frame(width: 36)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(module.title).font(.headline)
                                    Text([module.category, module.presentation?.language, module.version].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                                    if packages.sessionGrants[module.id] != nil {
                                        Label("Enabled", systemImage: "checkmark.circle.fill").font(.caption2).foregroundStyle(.green)
                                    } else if packages.modules.contains(where: { $0.id == module.id }) {
                                        Label("Installed", systemImage: "checkmark.circle").font(.caption2).foregroundStyle(.secondary)
                                    } else if !module.isVideo {
                                        Text("Catalogue only · unsupported content type").font(.caption2).foregroundStyle(.secondary)
                                    }
                                    if packages.updateStatus(module, repositoryURL: repositoryURL) == .versionChanged || packages.updateStatus(module, repositoryURL: repositoryURL) == .republished {
                                        Text("Update available").font(.caption2).foregroundStyle(.orange)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(repo?.index.name ?? "Repository")
        .searchable(text: $query, prompt: "Name, language or category")
        .onChange(of: kind) { _, _ in category = nil }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    ShareLink(item: repositoryURL) { Label("Share repository URL", systemImage: "square.and.arrow.up") }
                    Button("Remove repository", systemImage: "trash", role: .destructive) { removeConfirm = true }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $batchSheet) { if let repo { BatchSourceInstallView(repo: repo) } }
        .confirmationDialog("Remove catalogue?", isPresented: $removeConfirm) {
            Button("Remove", role: .destructive) { if let repo { state.removeRepository(repo) }; dismiss() }
        } message: { Text("Installed modules are kept.") }
    }
}
