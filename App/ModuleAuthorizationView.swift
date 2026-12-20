import SwiftUI
import AniChillCore

@MainActor
struct ModuleAuthorizationView: View {
    let item: InstalledModule
    var initialCard: ModuleCard? = nil
    @EnvironmentObject private var packages: InstalledModuleStore
    @State private var key = ""
    @State private var envelope = ""
    @State private var grant: VerifiedModuleGrant?
    @State private var failure: String?
    @State private var consent = false
    @State private var saved = false

    var body: some View {
        List {
            Section("Local review") {
                NavigationLink { LocalModuleReviewView(item: item, initialCard: initialCard) } label: { Label("Quick Review or detailed review", systemImage: "checkmark.shield") }
                Text("Review one consolidated permission summary or inspect code and edit individual endpoints. Publisher identity is not independently verified.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Publisher authorization") {
                Text("Use an independently trusted publisher key and an AniChill v1 signed authorization for this exact package. A repository hash alone does not establish publisher trust.")
                TextField("Base64 P-256 public key", text: $key, axis: .vertical)
                    .textInputAutocapitalization(.never).autocorrectionDisabled()
                    .onChange(of: key) { _, _ in reset() }
                TextEditor(text: $envelope).frame(minHeight: 100)
                    .font(.caption.monospaced()).accessibilityLabel("Signed authorization JSON")
                    .onChange(of: envelope) { _, _ in reset() }
                Button("Verify authorization", action: verify)
                    .disabled(key.isEmpty || envelope.isEmpty)
                if item.sha256 == NetworkDemo.packageDigest || item.sha256 == NetworkDemo.discoveryDigest {
                    Button("Load AniChill test authorization", action: sample)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
            }
            if let grant {
                Section("Verified publisher key fingerprint") {
                    Text(grant.publisherFingerprint).font(.caption.monospaced()).textSelection(.enabled)
                }
                Section("Allowed metadata requests (GET)") {
                    ForEach(grant.payload.metadataURLs, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                }
                Section("Allowed direct MP4 media") {
                    ForEach(grant.payload.mediaURLs, id: \.self) { Text($0).font(.caption).textSelection(.enabled) }
                }
                Section {
                    Toggle("I trust this publisher and permit these requests", isOn: $consent)
                    NavigationLink("Open approved source") { NetworkDemoView(installed: item, grant: grant, initialCard: initialCard) }
                        .disabled(!consent)
                    Button("Enable in combined search for this app session") {
                        do { try packages.activate(item, grant: grant) }
                        catch { failure = error.localizedDescription }
                    }.disabled(!consent || packages.sessionGrants[item.id] == grant)
                    Button(saved ? "Revoke saved approval" : "Remember approval for this package") {
                        if saved { packages.revokeApproval(item); saved = false; consent = false }
                        else {
                            do { try packages.saveApproval(item, key: key, envelope: envelope); saved = true }
                            catch { failure = error.localizedDescription }
                        }
                    }.disabled(!consent && !saved)
                    Text("Saved permissions apply only to these exact package bytes. Only exact public GitHub raw file URLs are supported.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }.navigationTitle(item.manifest.name)
            .task {
                if let approval = packages.savedApproval(item) {
                    key = approval.0; envelope = approval.1; saved = true
                }
            }
    }

    private func reset() { grant = nil; consent = false; failure = nil; saved = packages.savedApproval(item) != nil }

    private func verify() {
        reset()
        do {
            guard let publicKey = Data(base64Encoded: key.trimmingCharacters(in: .whitespacesAndNewlines)) else { throw ModuleGrantError.invalid }
            let package = try packages.load(item)
            grant = try VerifiedModuleGrant.verify(Data(envelope.utf8), trustedKey: publicKey, manifest: package.manifest, digest: package.digest)
        } catch { failure = error.localizedDescription }
    }

    private func sample() {
        let prefix = item.sha256 == NetworkDemo.discoveryDigest ? "anichill-discovery" : "anichill-demo"
        guard let keyURL = Bundle.main.url(forResource: prefix + "-publisher", withExtension: "txt"),
              let grantURL = Bundle.main.url(forResource: prefix + "-grant", withExtension: "json"),
              let textKey = try? String(contentsOf: keyURL, encoding: .utf8),
              let textGrant = try? String(contentsOf: grantURL, encoding: .utf8) else {
            failure = "Test authorization is missing."; return
        }
        key = textKey; envelope = textGrant
    }
}
