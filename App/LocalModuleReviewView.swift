import SwiftUI
import AniChillCore

@MainActor
struct LocalModuleReviewView: View {
    let item: InstalledModule
    var initialCard: ModuleCard? = nil
    var initialScope: ModuleGrantPayload? = nil
    var suggestedRoute: String? = nil
    @EnvironmentObject private var packages: InstalledModuleStore
    @State private var package: InspectedModulePackage?
    @State private var metadata = ""
    @State private var media = ""
    @State private var mediaRoutes = ""
    @State private var routes = ""
    @State private var post = ""
    @State private var consent = false
    @State private var useDeclaredHeaders = false
    @State private var grant: VerifiedModuleGrant?
    @State private var failure: String?
    @State private var codePage = 0
    @State private var showingQuickReview = false
    @State private var quickProposal: VerifiedModuleGrant?

    var body: some View {
        List {
            Section {
                Button {
                    do {
                        guard let package else { return }
                        let existing = initialScope ?? packages.sessionGrants[item.id]?.payload ?? packages.rememberedScope(item)
                        quickProposal = try QuickReview.proposal(for: package, existing: existing, suggestedRoute: suggestedRoute)
                        showingQuickReview = true
                    } catch { failure = "Quick Review cannot approve this declaration. Use detailed review below. " + error.localizedDescription }
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "checkmark.shield.fill").font(.title2)
                        VStack(alignment: .leading) {
                            Text("Quick Review").font(.headline)
                            Text("Review one permission summary, then approve and remember.").font(.caption)
                        }
                        Spacer()
                        Image(systemName: "chevron.right")
                    }
                    .padding(.vertical, 6)
                }.buttonStyle(.borderedProminent).tint(.teal).disabled(package == nil)
                if packages.sessionGrants[item.id] != nil {
                    NavigationLink("Open enabled source") {
                        if let active = packages.sessionGrants[item.id] {
                            NetworkDemoView(installed: item, grant: active, initialCard: initialCard)
                        }
                    }
                }
                if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
            }
            Section("Detailed package review") {
                Text("Publisher not verified. Only approve code you trust and media you have permission to access. Approving enables the source for this app session. You can remember the reviewed permissions separately.")
                Text(item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                if let package {
                    if package.script.utf8.count <= ModulePackageInspector.maxReviewBytes {
                        DisclosureGroup("Review JavaScript entry") {
                            let pages = max(1,(package.script.count + 15999) / 16000)
                            HStack {
                                Button("Previous") { codePage = max(0, codePage - 1) }.disabled(codePage == 0)
                                Spacer()
                                Text("Page \(codePage + 1) of \(pages)").font(.caption)
                                Spacer()
                                Button("Next") { codePage = min(pages - 1, codePage + 1) }.disabled(codePage >= pages - 1)
                            }.buttonStyle(.borderless)
                            ScrollView { Text(String(package.script.dropFirst(codePage * 16000).prefix(16000))).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                                .frame(maxHeight: 350)
                        }
                    } else { Text("Entry exceeds the 512 KiB review limit.").foregroundStyle(.red) }
                    if let base = package.manifest.config.baseUrl, ReviewedNetworkScope.supportsMetadata(base) {
                        HStack {
                            Text(base).font(.caption).textSelection(.enabled)
                            Spacer()
                            Button("Add exact URL") { if !urls(metadata).contains(base) { metadata = [metadata,base].filter { !$0.isEmpty }.joined(separator: "\n"); reset() } }.font(.caption)
                        }
                    }
                    if let declared = package.manifest.config.requestedPermissions {
                        Button("Load declared permissions for review") {
                            metadata = (declared.metadataURLs ?? []).joined(separator: "\n")
                            routes = (declared.metadataRoutes ?? []).joined(separator: "\n")
                            post = (declared.jsonPostURLs ?? []).joined(separator: "\n")
                            media = (declared.mediaURLs ?? []).joined(separator: "\n")
                            mediaRoutes = (declared.mediaRoutes ?? []).joined(separator: "\n")
                            reset()
                        }
                    }
                    ForEach(SourceCompatibility.entryHints(package), id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                    if package.digest == NetworkDemo.dynamicDigest {
                        Button("Load original dynamic test permissions") {
                            metadata = ""; routes = NetworkDemo.catalog
                            media = [NetworkDemo.video, NetworkDemo.dynamicLow].joined(separator: "\n")
                            post = ""; reset()
                        }
                    }
                    if package.digest == HLSFixture.moduleDigest {
                        Button("Load original HLS test permissions") {
                            metadata = HLSFixture.moduleMetadata
                            media = HLSFixture.moduleMedia.joined(separator: "\n")
                            reset()
                        }
                    }
                }
            }
            Section("Metadata URLs · GET / HEAD") {
                Text("One exact public HTTPS URL per line. No credentials or redirects.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $metadata).font(.caption.monospaced()).frame(minHeight: 90)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: metadata) { _, _ in reset() }
            }
            Section("Dynamic metadata endpoints (optional)") {
                if let suggestedRoute, ReviewedNetworkScope.supportsRoute(suggestedRoute) {
                    Text("A failed GET/HEAD request used this endpoint. Only add it if you recognize the public API. Query values are omitted.").font(.caption).foregroundStyle(.secondary)
                    Text(suggestedRoute).font(.caption.monospaced()).textSelection(.enabled)
                    Button("Add this endpoint for review") {
                        if !urls(routes).contains(suggestedRoute) {
                            routes = [routes, suggestedRoute].filter { !$0.isEmpty }.joined(separator: "\n")
                            reset()
                        }
                    }.disabled(urls(routes).contains(suggestedRoute))
                }
                Text("Approve specific HTTPS endpoints for varying search queries. A trailing slash permits paths beneath that directory. Only use trusted public source APIs.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $routes).font(.caption.monospaced()).frame(minHeight: 75)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: routes) { _, _ in reset() }
            }
            Section("JSON POST endpoints (optional)") {
                Text("Explicit exact HTTPS endpoints only. A module may send JSON data to these URLs. Leave empty unless your source requires it.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $post).font(.caption.monospaced()).frame(minHeight: 75)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: post) { _, _ in reset() }
            }
            Section("Media URLs") {
                Text("One exact URL per line. Public HTTPS MP4/MOV/M4V (no URL query) or immutable GitHub unencrypted HLS VOD including all child playlists and segments.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $media).font(.caption.monospaced()).frame(minHeight: 110)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: media) { _, _ in reset() }
            }
            Section("Dynamic direct video routes (optional)") {
                Text("Explicit public HTTPS file path or directory for MP4/MOV/M4V with changing query parameters. No whole-host permissions, headers or HLS routes.").font(.caption).foregroundStyle(.secondary)
                TextEditor(text: $mediaRoutes).font(.caption.monospaced()).frame(minHeight: 75)
                    .textInputAutocapitalization(.never).autocorrectionDisabled().onChange(of: mediaRoutes) { _, _ in reset() }
            }
            if let headers = package?.manifest.config.streamHeaders, !headers.isEmpty {
                Section("Direct video request headers") {
                    if let normalized = MediaHeaderPolicy.normalized(headers) {
                        ForEach(normalized.keys.sorted(), id: \.self) { name in
                            LabeledContent(name, value: normalized[name] ?? "")
                        }
                        Text("Only exact approved direct video URLs. Header-equipped media is saved as a validated local file before playback.").font(.caption).foregroundStyle(.secondary)
                        Toggle("Approve these content-negotiation headers", isOn: $useDeclaredHeaders)
                            .onChange(of: useDeclaredHeaders) { _, _ in reset() }
                    } else {
                        Text("This module declares headers outside the supported content-negotiation policy. Those media requests cannot be approved.").foregroundStyle(.orange)
                    }
                }
            }
            Section {
                Toggle("I reviewed the code and approve these requests", isOn: $consent)
                    .onChange(of: consent) { _, value in if !value { grant = nil } }
                Button("Approve and enable source") { approve() }
                    .disabled(!consent || package == nil || (package?.script.utf8.count ?? 0) > ModulePackageInspector.maxReviewBytes)
                if let grant, consent {
                    NavigationLink("Open reviewed source") { NetworkDemoView(installed: item, grant: grant, initialCard: initialCard) }
                    Button("Enable in combined search for this app session") {
                        do { try packages.activate(item, grant: grant) }
                        catch { failure = error.localizedDescription }
                    }.disabled(packages.sessionGrants[item.id] == grant)
                    Button("Remember these permissions for future activation") {
                        do { try packages.rememberReviewed(item, grant: grant) }
                        catch { failure = error.localizedDescription }
                    }
                    if packages.rememberedScope(item) != nil {
                        Button("Forget remembered permissions", role: .destructive) { packages.forgetReviewed(item); reset() }
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
        }.navigationTitle("Review source")
            .sheet(isPresented: $showingQuickReview) {
                if let proposal = quickProposal {
                    NavigationStack {
                        List {
                            Section {
                                Label(item.manifest.name, systemImage: "checkmark.shield").font(.headline)
                                LabeledContent("Package version", value: item.manifest.moduleVersion)
                                LabeledContent("Integrity", value: item.catalogueHashMatched ? "Catalogue digest matched" : "Local digest checked")
                                LabeledContent("Publisher", value: "Not independently verified")
                                Text("Only the permissions below are approved. Unlisted requests remain blocked.").font(.footnote)
                                Text(item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                            }
                            Section("Requested permissions") {
                                let entries = QuickReview.entries(proposal.payload)
                                if entries.isEmpty { Text("No network permissions declared. The source may not work until you review its endpoints.") }
                                ForEach(entries, id: \.self) { entry in Text(entry).font(.caption.monospaced()).textSelection(.enabled) }
                                if let suggestedRoute { Text("Includes a previously blocked GET / HEAD endpoint: " + suggestedRoute).font(.caption).foregroundStyle(.orange) }
                                if package?.manifest.config.requestedPermissions == nil {
                                    Text("Legacy module: only its declared exact base URL (if any) is proposed. Additional requests need detailed review.").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            if let previous = initialScope ?? packages.sessionGrants[item.id]?.payload ?? packages.rememberedScope(item) ?? packages.previousReviewedScope(item) {
                                let delta = QuickReview.changes(from: previous, to: proposal.payload)
                                Section("Changes since last approval") {
                                    if previous.sha256 != proposal.payload.sha256 { Label("Package changed; fresh approval required.", systemImage: "exclamationmark.shield").foregroundStyle(.orange) }
                                    if delta.added.isEmpty && delta.removed.isEmpty { Text("No network permission changes.") }
                                    ForEach(delta.added, id: \.self) { Text("Added: " + $0).foregroundStyle(.orange).font(.caption) }
                                    ForEach(delta.removed, id: \.self) { Text("Removed: " + $0).font(.caption).foregroundStyle(.secondary) }
                                }
                            }
                            Section {
                                Text("I trust my selected source and accept responsibility for selecting it and using only media I am authorized to access.").font(.footnote)
                                Button("Approve, remember & enable") {
                                    do {
                                        try packages.approveAndRemember(item, grant: proposal)
                                        showingQuickReview = false
                                        failure = nil
                                    } catch { failure = error.localizedDescription }
                                }.buttonStyle(.borderedProminent).tint(.teal)
                                if let failure { Text(failure).font(.caption).foregroundStyle(.orange) }
                            }
                        }.navigationTitle("Quick Review")
                        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Detailed review") { showingQuickReview = false } } }
                    }
                }
            }
            .task {
                do {
                    package = try packages.load(item)
                    if let saved = initialScope ?? packages.sessionGrants[item.id]?.payload ?? packages.rememberedScope(item) {
                        metadata = saved.metadataURLs.joined(separator: "\n")
                        media = saved.mediaURLs.joined(separator: "\n")
                        routes = (saved.metadataRoutes ?? []).joined(separator: "\n")
                        post = (saved.jsonPostURLs ?? []).joined(separator: "\n")
                        mediaRoutes = (saved.mediaRoutes ?? []).joined(separator: "\n")
                        if let savedHeaders = saved.mediaHeaders, let declared = package?.manifest.config.streamHeaders {
                            useDeclaredHeaders = MediaHeaderPolicy.normalized(declared) == savedHeaders
                        }
                    }
                }
                catch { failure = error.localizedDescription }
            }
    }

    private func reset() { consent = false; grant = nil; failure = nil }
    private func urls(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }
    private func approve() {
        guard let package, consent, package.script.utf8.count <= ModulePackageInspector.maxReviewBytes else { return }
        do {
            let approved = try VerifiedModuleGrant.locallyReviewed(package: package, metadataURLs: urls(metadata), mediaURLs: urls(media), metadataRoutes: urls(routes), jsonPostURLs: urls(post), mediaRoutes: urls(mediaRoutes), mediaHeaders: useDeclaredHeaders ? (package.manifest.config.streamHeaders ?? [:]) : [:])
            try packages.activate(item, grant: approved)
            grant = approved; failure = nil
        }
        catch { grant = nil; failure = error.localizedDescription }
    }
}
