import LibraryCore
import SourceEngine
import SwiftUI
import UniformTypeIdentifiers

struct ModuleIcon: View {
    let address: String?
    let name: String
    var size: CGFloat = 46
    var body: some View {
        ZStack {
            if let address { Artwork(address: address, symbol: "puzzlepiece.extension") } else {
                Theme.lifted
                Text(name.prefix(1)).font(.system(size: size * 0.45, weight: .black).width(.expanded)).foregroundStyle(Theme.accent)
            }
        }
        .frame(width: size, height: size).clipShape(RoundedRectangle(cornerRadius: size * 0.24))
    }
}

/// Installed sources and the repositories they come from.
struct SourcesView: View {
    @State private var showsAdd = false
    @State private var showsFile = false
    @State private var review: ReviewRequest?
    @State private var isPreparing = false
    @State private var message: String?
    @Environment(SourceManager.self) private var sources
    @Environment(AppModel.self) private var model

    var body: some View {
        List {
            if !sources.updates.isEmpty {
                Section {
                    Button { Task { await updateAll() } } label: {
                        HStack {
                            Label(sources.updates.count == 1 ? "1 update ready" : "\(sources.updates.count) updates ready", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if isPreparing { ProgressView() } else { Text("Update").fontWeight(.bold).foregroundStyle(Theme.accent) }
                        }
                    }
                    .disabled(isPreparing)
                }
                .listRowBackground(Theme.raised)
            }
            Section {
                ForEach(sources.modules) { module in
                    NavigationLink(value: Route.sourceSettings(module.id)) { row(module) }
                }
                .onMove { from, to in Task { await sources.move(from: from, to: to) } }
                .onDelete { offsets in
                    let gone = offsets.map { sources.modules[$0] }
                    Task { for module in gone { await sources.remove(module) } }
                }
                if sources.modules.isEmpty { Text("No sources installed. Add a repository below, then choose modules from it.").font(.subheadline).foregroundStyle(Theme.muted) }
            } header: { Text("Your sources") } footer: {
                if sources.modules.count > 1 { Text("AniChill tries sources from top to bottom. Tap Edit to change the order.") }
            }
            .listRowBackground(Theme.raised)

            Section {
                ForEach(sources.repositories) { repository in
                    NavigationLink(value: Route.repository(repository.id)) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(repository.name).font(.headline)
                            Text("\(repository.videoModules.count) video modules · \(repository.trust == .signed ? "Signed" : "Unsigned")").font(.caption).foregroundStyle(Theme.muted)
                        }
                    }
                }
                .onDelete { offsets in
                    let gone = offsets.map { sources.repositories[$0] }
                    Task { for repository in gone { await sources.removeRepository(repository) } }
                }
                Button { showsAdd = true } label: { Label("Add a repository", systemImage: "plus") }.accessibilityIdentifier("add-repository")
                Button { showsFile = true } label: { Label("Install a module file", systemImage: "doc.zipper") }
                if sources["anichill-open-cinema"] == nil {
                    Button { Task { try? await sources.installBuiltIn("open-cinema") } } label: { Label("Add Open Cinema", systemImage: "film.stack") }.accessibilityIdentifier("add-open-cinema")
                }
            } header: { Text("Repositories") } footer: {
                if sources["anichill-open-cinema"] == nil { Text("Open Cinema is AniChill's own source: a dozen animated films released under Creative Commons.") }
            }
            .listRowBackground(Theme.raised)
        }
        .page().navigationTitle("Sources")
        .toolbar { EditButton() }
        .refreshable {
            let problems = await sources.refreshRepositories()
            if !problems.isEmpty { message = problems.joined(separator: "\n") }
        }
        .sheet(isPresented: $showsAdd) {
            AddRepositoryView { repository in model.open(.repository(repository.id)) }
        }
        .sheet(item: $review) { QuickReviewView(request: $0) }
        .fileImporter(isPresented: $showsFile, allowedContentTypes: [.zip]) { result in
            guard case .success(let url) = result else { return }
            Task { await open(url) }
        }
        .alert("Sources", isPresented: Binding { message != nil } set: { if !$0 { message = nil } }) { Button("OK") {} } message: { Text(message ?? "") }
    }

    private func row(_ module: InstalledModule) -> some View {
        HStack(spacing: 14) {
            ModuleIcon(address: module.iconUrl, name: module.name)
            VStack(alignment: .leading, spacing: 3) {
                Text(module.name).font(.headline)
                if let health = sources.health[module.id], let error = health.lastError {
                    Text(error).font(.caption).foregroundStyle(Theme.warning).lineLimit(2)
                } else {
                    Text(["v" + module.manifest.version, module.manifest.language].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
            }
            Spacer()
            Toggle(module.name, isOn: Binding { sources[module.id]?.enabled ?? false } set: { value in Task { await sources.setEnabled(module, value) } }).labelsHidden().tint(Theme.accent)
        }
        .opacity(module.enabled ? 1 : 0.55)
    }

    private func open(_ url: URL) async {
        let allowed = url.startAccessingSecurityScopedResource()
        defer { if allowed { url.stopAccessingSecurityScopedResource() } }
        do { review = ReviewRequest(pending: [try await sources.inspect(Data(contentsOf: url))]) } catch { message = error.localizedDescription }
    }

    private func updateAll() async {
        isPreparing = true
        defer { isPreparing = false }
        var ready: [PendingModule] = [], problems: [String] = []
        for (_, group) in Dictionary(grouping: sources.updates, by: { $0.repository.id }) {
            let result = await sources.prepare(group.map(\.listing), from: group[0].repository)
            ready += result.pending
            problems += result.failures.map { "\($0.name): \($0.message)" }
        }
        // Updates that ask for nothing new are applied straight away.
        let quiet = ready.filter { $0.need == .carryOver || $0.need == .none }
        do { try await sources.install(quiet) } catch { problems.append(error.localizedDescription) }
        let changed = ready.filter { !quiet.contains($0) }
        if !changed.isEmpty { review = ReviewRequest(pending: changed) }
        if !problems.isEmpty { message = problems.joined(separator: "\n") }
    }
}

struct AddRepositoryView: View {
    let added: (ModuleRepository) -> Void
    @State private var address = ""
    @State private var problem: String?
    @State private var isLoading = false
    @FocusState private var focused: Bool
    @Environment(SourceManager.self) private var sources
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                Text("Paste the address of a module repository. A GitHub link works too.").foregroundStyle(Theme.muted)
                TextField("https://github.com/owner/repository", text: $address)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.go).focused($focused)
                    .padding(16).background(Theme.raised, in: RoundedRectangle(cornerRadius: 14)).onSubmit(load).accessibilityIdentifier("repository-address")
                if let problem { InlineProblem(message: problem) }
                Button(action: load) { HStack { if isLoading { ProgressView().tint(.black) }; Text("Add repository") }.frame(maxWidth: .infinity) }
                    .buttonStyle(MainButtonStyle(tint: Theme.accent)).disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || isLoading)
                Spacer()
            }
            .padding(Theme.gutter).page().navigationTitle("Add a repository").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium, .large])
    }

    private func load() {
        guard !isLoading else { return }
        isLoading = true
        problem = nil
        Task {
            defer { isLoading = false }
            do {
                let repository = try await sources.addRepository(address)
                dismiss()
                added(repository)
            } catch { problem = error.localizedDescription }
        }
    }
}

/// One repository's modules: search, filter, pick several, install once.
struct RepositoryView: View {
    let id: String
    @State private var query = ""
    @State private var category = "All"
    @State private var selected: Set<String> = []
    @State private var isPreparing = false
    @State private var review: ReviewRequest?
    @State private var message: String?
    @Environment(SourceManager.self) private var sources

    private var repository: ModuleRepository? { sources.repositories.first { $0.id == id } }
    private var categories: [String] { ["All"] + Set(repository?.videoModules.compactMap(\.category) ?? []).sorted() }

    private var visible: [ModuleListing] {
        (repository?.videoModules ?? []).filter { module in
            (category == "All" || module.category == category)
                && (query.isEmpty || [module.name, module.language ?? "", module.category ?? ""].contains { $0.localizedCaseInsensitiveContains(query) })
        }
        .sorted { ($0.recommended ? 0 : 1, $0.name.lowercased()) < ($1.recommended ? 0 : 1, $1.name.lowercased()) }
    }

    var body: some View {
        List {
            if let repository {
                Section {
                    Label(repository.trust == .signed ? "Signed by its publisher. Every module is checked before it's installed." : "This publisher doesn't sign its modules. Downloads are still checked for damage.",
                          systemImage: repository.trust == .signed ? "checkmark.seal.fill" : "seal").font(.subheadline).foregroundStyle(Theme.muted)
                    let other = repository.modules.count - repository.videoModules.count
                    if other > 0 { Text("\(other) manga, novel and music modules are hidden because AniChill plays video.").font(.caption).foregroundStyle(Theme.faint) }
                }
                .listRowBackground(Color.clear)
                Section {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) { ForEach(categories, id: \.self) { name in Button { category = name } label: { Chip(text: name, isOn: category == name) }.buttonStyle(PressStyle()) } }
                    }
                    .scrollIndicators(.hidden).listRowInsets(EdgeInsets(top: 4, leading: 4, bottom: 4, trailing: 0)).listRowBackground(Color.clear)
                    ForEach(visible) { listing in row(listing).listRowBackground(selected.contains(listing.id) ? Theme.lifted : Theme.raised) }
                }
            }
        }
        .page().navigationTitle(repository?.name ?? "Repository").navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name or language")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                let open = visible.filter(isInstallable).map(\.id)
                Button(!open.isEmpty && selected.isSuperset(of: open) ? "Clear" : "Select all") {
                    if selected.isSuperset(of: open) { selected.subtract(open) } else { selected.formUnion(open) }
                }
                .disabled(open.isEmpty).accessibilityIdentifier("select-all")
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !selected.isEmpty {
                Button { prepare() } label: {
                    HStack { if isPreparing { ProgressView().tint(.black) }; Text(selected.count == 1 ? "Review and install" : "Review and install \(selected.count)") }.frame(maxWidth: 420)
                }
                .buttonStyle(MainButtonStyle(tint: Theme.accent)).disabled(isPreparing).padding(.horizontal, Theme.gutter).padding(.bottom, 10)
                .accessibilityIdentifier("review-install").transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: selected.isEmpty)
        .sheet(item: $review) { request in QuickReviewView(request: request) { selected = [] } }
        .alert("Couldn't prepare everything", isPresented: Binding { message != nil } set: { if !$0 { message = nil } }) { Button("OK") {} } message: { Text(message ?? "") }
    }

    private func row(_ listing: ModuleListing) -> some View {
        let installed = sources[listing.moduleId]
        let isCurrent = installed.map { !VersionOrder.isNewer(listing.version, than: $0.manifest.version) } ?? false
        return Button {
            if selected.remove(listing.id) == nil { selected.insert(listing.id) }
        } label: {
            HStack(spacing: 14) {
                ModuleIcon(address: listing.iconUrl, name: listing.name)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(listing.name).font(.headline).foregroundStyle(Theme.text)
                        if listing.version.contains("-") { Tag(text: "Beta") }
                    }
                    Text([listing.category, listing.language].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Theme.muted).lineLimit(1)
                }
                Spacer()
                if isCurrent { Text("Installed").font(.caption.weight(.semibold)).foregroundStyle(Theme.faint) } else {
                    Image(systemName: selected.contains(listing.id) ? "checkmark.circle.fill" : "circle").font(.title2).foregroundStyle(selected.contains(listing.id) ? Theme.accent : Theme.faint)
                }
            }
        }
        .disabled(isCurrent).accessibilityIdentifier("module-\(listing.moduleId)")
        .accessibilityAddTraits(selected.contains(listing.id) ? .isSelected : [])
    }

    private func isInstallable(_ listing: ModuleListing) -> Bool {
        guard let installed = sources[listing.moduleId] else { return true }
        return VersionOrder.isNewer(listing.version, than: installed.manifest.version)
    }

    private func prepare() {
        guard let repository else { return }
        let listings = repository.videoModules.filter { selected.contains($0.id) }
        isPreparing = true
        Task {
            let result = await sources.prepare(listings, from: repository)
            isPreparing = false
            if !result.failures.isEmpty { message = result.failures.map { "\($0.name): \($0.message)" }.joined(separator: "\n") }
            let quiet = result.pending.filter { $0.need == .none || $0.need == .carryOver }
            try? await sources.install(quiet)
            let rest = result.pending.filter { !quiet.contains($0) }
            if rest.isEmpty { selected = [] } else { review = ReviewRequest(pending: rest) }
        }
    }
}

struct ReviewRequest: Identifiable {
    let id = UUID()
    var pending: [PendingModule]
}

/// One summary, one approval, for one module or twenty.
struct QuickReviewView: View {
    let request: ReviewRequest
    var finished: () -> Void = {}
    @State private var limited: Set<String> = []
    @State private var showsDetails = false
    @State private var isInstalling = false
    @State private var problem: String?
    @Environment(SourceManager.self) private var sources
    @Environment(\.dismiss) private var dismiss

    private var hosts: [String] { Array(Set(request.pending.flatMap(\.permissions.allHosts))).sorted() }
    private var isUpdate: Bool { request.pending.allSatisfy { if case .changed = $0.need { return true } else { return false } } }
    private var unsigned: Int { request.pending.filter { !$0.isSigned }.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(spacing: -10) {
                        ForEach(request.pending.prefix(6)) { ModuleIcon(address: $0.iconUrl, name: $0.package.manifest.name, size: 52).overlay(RoundedRectangle(cornerRadius: 12.5).stroke(Theme.ground, lineWidth: 3)) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(heading).font(.display(24)).fixedSize(horizontal: false, vertical: true)
                        if isUpdate { Text("These updates ask for something new.").foregroundStyle(Theme.muted) }
                    }
                    VStack(alignment: .leading, spacing: 16) {
                        point("network", "Can use the internet", hosts.isEmpty ? "Public websites the source chooses." : "Including \(hosts.prefix(3).joined(separator: ", "))\(hosts.count > 3 ? " and \(hosts.count - 3) more" : ""), plus the video servers they point to.")
                        point("lock.shield", "Can't reach the rest", "No access to your files, photos, accounts, home network or other sources.")
                        if unsigned > 0 { point("seal", unsigned == request.pending.count ? "Not signed" : "\(unsigned) not signed", "AniChill can't confirm who published \(unsigned == 1 ? "it" : "them").", tint: Theme.warning) }
                    }
                    if isUpdate {
                        ForEach(request.pending) { item in
                            if case .changed(let changes) = item.need {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(item.package.manifest.name).font(.headline)
                                    ForEach(changes, id: \.self) { Label($0, systemImage: "plus").font(.subheadline).foregroundStyle(Theme.muted) }
                                }
                            }
                        }
                    }
                    DisclosureGroup("Details for each module", isExpanded: $showsDetails) {
                        VStack(alignment: .leading, spacing: 18) { ForEach(request.pending) { detail($0) } }.padding(.top, 12)
                    }
                    .tint(Theme.muted).font(.subheadline.weight(.semibold))
                    if let problem { InlineProblem(message: problem) }
                }
                .padding(Theme.gutter)
            }
            .page()
            .safeAreaInset(edge: .bottom) {
                VStack(spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.warning)
                        Text("By approving, I accept full responsibility for \(request.pending.count == 1 ? "this source" : "these sources"), for what I watch or download with \(request.pending.count == 1 ? "it" : "them"), and for any consequences.")
                            .font(.subheadline.weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.warning.opacity(0.13), in: RoundedRectangle(cornerRadius: Theme.corner))
                    .accessibilityElement(children: .combine).accessibilityIdentifier("responsibility")
                    Button(action: approve) {
                        HStack { if isInstalling { ProgressView().tint(.black) }; Text(isUpdate ? "I accept, update" : "I accept, install") }.frame(maxWidth: .infinity)
                    }
                    .buttonStyle(MainButtonStyle(tint: Theme.accent)).disabled(isInstalling).accessibilityIdentifier("approve-install")
                }
                .padding(.horizontal, Theme.gutter).padding(.vertical, 14).background(Theme.ground)
            }
            .navigationTitle("Quick Review").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private var heading: String {
        if request.pending.count == 1 { return (isUpdate ? "Update " : "Install ") + request.pending[0].package.manifest.name }
        return (isUpdate ? "Update " : "Install ") + "\(request.pending.count) sources"
    }

    private func point(_ symbol: String, _ name: String, _ text: String, tint: Color = Theme.accent) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol).font(.title3).foregroundStyle(tint).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(.headline)
                Text(text).font(.subheadline).foregroundStyle(Theme.muted)
            }
        }
    }

    private func detail(_ item: PendingModule) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(item.package.manifest.name)  v\(item.package.manifest.version)").font(.subheadline.weight(.bold)).foregroundStyle(Theme.text)
            ForEach(item.permissions.allHosts, id: \.self) { Text($0).font(.caption.monospaced()).foregroundStyle(Theme.muted) }
            Text("Up to \(item.permissions.maxConcurrentRequests) requests at once, \(Int64(item.permissions.maxResponseBytes).formatted(.byteCount(style: .memory))) each. Checksum \(item.package.sha256.prefix(12))…").font(.caption).foregroundStyle(Theme.faint)
            Toggle("Only allow the sites above", isOn: Binding { limited.contains(item.id) } set: { if $0 { limited.insert(item.id) } else { limited.remove(item.id) } })
                .font(.subheadline).tint(Theme.accent)
        }
    }

    private func approve() {
        isInstalling = true
        Task {
            do {
                try await sources.install(request.pending, limitToListedHosts: limited)
                finished()
                dismiss()
            } catch { problem = error.localizedDescription }
            isInstalling = false
        }
    }
}

struct SourceSettingsView: View {
    let id: String
    @State private var steps: [TestStep] = []
    @State private var isTesting = false
    @State private var query = ""
    @State private var confirmsRemove = false
    @Environment(SourceManager.self) private var sources
    @Environment(\.dismiss) private var dismiss

    struct TestStep: Identifiable {
        let id = UUID()
        var name: String
        var passed: Bool
        var detail: String
    }

    var body: some View {
        List {
            if let module = sources[id] {
                Section {
                    HStack(spacing: 16) {
                        ModuleIcon(address: module.iconUrl, name: module.name, size: 60)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(module.name).font(.title3.weight(.bold))
                            Text("Version \(module.manifest.version)").font(.subheadline).foregroundStyle(Theme.muted)
                        }
                    }
                    if let summary = module.manifest.summary { Text(summary).font(.subheadline).foregroundStyle(Theme.muted) }
                    Toggle("Use this source", isOn: Binding { sources[id]?.enabled ?? false } set: { value in Task { await sources.setEnabled(module, value) } }).tint(Theme.accent)
                    if module.manifest.supportsDiscovery || module.manifest.supportsLive { NavigationLink("Browse", value: Route.source(id)) }
                }
                .listRowBackground(Theme.raised)
                Section {
                    TextField("Title to test with", text: $query).autocorrectionDisabled()
                    Button { Task { await test(module) } } label: { HStack { Text("Run the test"); Spacer(); if isTesting { ProgressView() } } }.disabled(isTesting || query.isEmpty && !module.manifest.supportsLive)
                    ForEach(steps) { step in
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: step.passed ? "checkmark.circle.fill" : "xmark.circle.fill").foregroundStyle(step.passed ? Theme.accent : Theme.danger)
                            VStack(alignment: .leading, spacing: 2) { Text(step.name).font(.subheadline.weight(.semibold)); Text(step.detail).font(.caption).foregroundStyle(Theme.muted) }
                        }
                    }
                } header: { Text("Test") } footer: { Text("Searches, opens a title, lists its episodes and asks for a stream, so you can see which step stops working.") }
                .listRowBackground(Theme.raised)
                Section("Approved access") {
                    ForEach(module.permissions.allHosts, id: \.self) { Text($0).font(.footnote.monospaced()) }
                    if sources.approval(for: id)?.limitToListedHosts == true { Text("Limited to these sites").font(.caption).foregroundStyle(Theme.muted) }
                    Text(module.isSigned ? "Signed by its repository" : "Not signed").font(.caption).foregroundStyle(Theme.muted)
                    if let approval = sources.approval(for: id) {
                        Text("You accepted responsibility for this source on \(approval.approvedAt.formatted(date: .long, time: .shortened)).").font(.caption).foregroundStyle(Theme.muted)
                    }
                }
                .listRowBackground(Theme.raised)
                Section { Button("Remove source", role: .destructive) { confirmsRemove = true } }.listRowBackground(Theme.raised)
                    .confirmationDialog("Remove \(module.name)?", isPresented: $confirmsRemove, titleVisibility: .visible) {
                        Button("Remove", role: .destructive) { Task { await sources.remove(module); dismiss() } }
                    } message: { Text("Your history and downloads stay.") }
            }
        }
        .page().navigationTitle("Source").navigationBarTitleDisplayMode(.inline)
    }

    private func test(_ module: InstalledModule) async {
        isTesting = true
        steps = []
        defer { isTesting = false }
        func attempt<T: Sendable>(_ name: String, _ describe: (T) -> String, _ work: @Sendable (SourceClient) async throws -> T) async -> T? {
            let started = Date()
            do {
                let value = try await sources.run(id, work)
                steps.append(TestStep(name: name, passed: true, detail: "\(describe(value)) · \(Date().timeIntervalSince(started).formatted(.number.precision(.fractionLength(1)))) s"))
                return value
            } catch {
                steps.append(TestStep(name: name, passed: false, detail: error.localizedDescription))
                return nil
            }
        }
        let text = query
        guard let items = await attempt("Search", { "\($0.count) results" }, { try await $0.search(text) }) else { return }
        guard let item = items.first else {
            steps.append(TestStep(name: "Search", passed: false, detail: "No results for that title."))
            return
        }
        _ = await attempt("Details", { $0.item.title.isEmpty ? item.title : $0.item.title }) { try await $0.details(item.ref) }
        guard let episodes = await attempt("Episodes", { "\($0.count) episodes" }, { try await $0.episodes(item.ref) }), let first = episodes.first else { return }
        guard let stream = await attempt("Stream", { $0.options.map { $0.label ?? $0.container.rawValue }.joined(separator: ", ") },
                                         { try await $0.stream(first.ref, audio: first.hasSub ? .sub : .dub) }), let option = stream.options.first else { return }
        var request = URLRequest(url: option.url, timeoutInterval: 15)
        option.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("bytes=0-1023", forHTTPHeaderField: "Range")
        do {
            let (_, response) = try await URLSession.shared.bytes(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            steps.append(TestStep(name: "Video server", passed: (200..<300).contains(status), detail: "HTTP \(status) from \(option.url.host ?? "server")"))
        } catch { steps.append(TestStep(name: "Video server", passed: false, detail: error.localizedDescription)) }
    }
}

/// A source's own shelves or live channels.
struct SourceBrowseView: View {
    let id: String
    @State private var sections: [SourceSection] = []
    @State private var isLoading = true
    @State private var problem: String?
    @Environment(SourceManager.self) private var sources
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let problem { InlineProblem(message: problem) { Task { await load() } }.padding(.horizontal, Theme.gutter) }
                if isLoading { ShelfSkeleton(); ShelfSkeleton() }
                if sources[id]?.manifest.supportsLive == true {
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 12) {
                            Text(section.title).font(.sectionTitle)
                            LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), spacing: 12)], spacing: 12) { ForEach(section.items) { channel($0) } }
                        }
                        .padding(.horizontal, Theme.gutter)
                    }
                } else { ForEach(sections) { PosterShelf(name: $0.title, titles: $0.items.map { Title($0) }) } }
                if !isLoading, sections.isEmpty, problem == nil { Notice(symbol: "tray", title: "Nothing to browse", message: "This source has no shelves right now. Search still works.") }
            }
            .padding(.vertical, 12)
        }
        .page().navigationTitle(sources[id]?.name ?? "Source").refreshable { await load() }.task { if sections.isEmpty { await load() } }
    }

    private func channel(_ item: SourceItem) -> some View {
        Button { play(item) } label: {
            VStack(alignment: .leading, spacing: 10) {
                Artwork(address: item.image, symbol: "tv").frame(height: 88).clipShape(RoundedRectangle(cornerRadius: 10))
                HStack(spacing: 6) { Circle().fill(Theme.danger).frame(width: 7, height: 7); Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(1) }.foregroundStyle(Theme.text)
            }
            .padding(12).background(Theme.raised, in: RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(PressStyle()).accessibilityLabel("Watch \(item.title) live")
    }

    private func play(_ item: SourceItem) {
        Task {
            do {
                let episodes = try await sources.episodes(item.ref, in: id)
                guard let first = episodes.first else { throw ModuleError.script("This channel isn't available right now.") }
                var channel = Title(item)
                channel.format = "LIVE"
                model.play(channel, first, module: id, itemRef: item.ref, audio: .sub)
            } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    private func load() async {
        isLoading = true
        do {
            sections = try await sources.run(id) { try await $0.home() }
            problem = nil
        } catch is CancellationError {} catch { problem = error.localizedDescription }
        isLoading = false
    }
}
