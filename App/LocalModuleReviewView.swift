import SwiftUI
import AniChillCore

@MainActor
struct LocalModuleReviewView: View {
    let item: InstalledModule
    var initialCard: ModuleCard? = nil
    @EnvironmentObject private var packages: InstalledModuleStore
    @State private var package: InspectedModulePackage?
    @State private var metadata = ""
    @State private var media = ""
    @State private var routes = ""
    @State private var post = ""
    @State private var consent = false
    @State private var grant: VerifiedModuleGrant?
    @State private var failure: String?

    var body: some View {
        List {
            Section("Package review") {
                Text("Publisher not verified. Only approve code you trust and media you have permission to access. This approval expires when you leave this flow unless you explicitly enable it for combined search until the app closes.")
                Text(item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                if let package {
                    if package.script.utf8.count <= 100_000 {
                        DisclosureGroup("View complete JavaScript entry") {
                            ScrollView { Text(package.script).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                                .frame(maxHeight: 350)
                        }
                    } else { Text("Entry too large for in-app review.").foregroundStyle(.red) }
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
            Section {
                Toggle("I reviewed the code and approve these requests", isOn: $consent)
                    .onChange(of: consent) { _, value in if !value { grant = nil } }
                Button("Approve for this session") { approve() }
                    .disabled(!consent || package == nil || (package?.script.utf8.count ?? 0) > 100_000)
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
                    if let saved = packages.rememberedScope(item) {
                        metadata = saved.metadataURLs.joined(separator: "\n")
                        media = saved.mediaURLs.joined(separator: "\n")
                        routes = (saved.metadataRoutes ?? []).joined(separator: "\n")
                        post = (saved.jsonPostURLs ?? []).joined(separator: "\n")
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
        guard let package, consent, package.script.utf8.count <= 100_000 else { return }
        do { grant = try VerifiedModuleGrant.locallyReviewed(package: package, metadataURLs: urls(metadata), mediaURLs: urls(media), metadataRoutes: urls(routes), jsonPostURLs: urls(post)); failure = nil }
        catch { grant = nil; failure = error.localizedDescription }
    }
}
