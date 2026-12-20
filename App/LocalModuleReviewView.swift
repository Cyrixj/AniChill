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
    @State private var grant: VerifiedModuleGrant?
    @State private var failure: String?
    @State private var codePage = 0

    var body: some View {
        List {
            Section("Package review") {
                Text("Publisher not verified. Only approve code you trust and media you have permission to access. This approval expires when you leave this flow unless you explicitly enable it for combined search until the app closes.")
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
            Section {
                Toggle("I reviewed the code and approve these requests", isOn: $consent)
                    .onChange(of: consent) { _, value in if !value { grant = nil } }
                Button("Approve for this session") { approve() }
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
            .task {
                do {
                    package = try packages.load(item)
                    if let saved = initialScope ?? packages.sessionGrants[item.id]?.payload ?? packages.rememberedScope(item) {
                        metadata = saved.metadataURLs.joined(separator: "\n")
                        media = saved.mediaURLs.joined(separator: "\n")
                        routes = (saved.metadataRoutes ?? []).joined(separator: "\n")
                        post = (saved.jsonPostURLs ?? []).joined(separator: "\n")
                        mediaRoutes = (saved.mediaRoutes ?? []).joined(separator: "\n")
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
        do { grant = try VerifiedModuleGrant.locallyReviewed(package: package, metadataURLs: urls(metadata), mediaURLs: urls(media), metadataRoutes: urls(routes), jsonPostURLs: urls(post), mediaRoutes: urls(mediaRoutes)); failure = nil }
        catch { grant = nil; failure = error.localizedDescription }
    }
}
