import SwiftUI
import AniChillCore

struct InstallReviewView: View {
    let item: InstalledModule
    @State private var reviewing = false
    @EnvironmentObject private var packages: InstalledModuleStore

    var body: some View {
        NavigationStack {
            List {
                Section("Package") {
                    LabeledContent("Name", value: item.manifest.name)
                    LabeledContent("Version", value: item.manifest.moduleVersion)
                    LabeledContent("Origin", value: item.origin)
                    if let url = item.repositoryURL { Text(url).font(.caption).textSelection(.enabled) }
                    LabeledContent("Hash verification", value: item.catalogueHashMatched ? "Catalogue match" : "Local digest only")
                    LabeledContent("Publisher signature", value: "Not verified")
                    if let headers = item.manifest.config.streamHeaders, !headers.isEmpty {
                        Text(MediaHeaderPolicy.normalized(headers) != nil ? "Declares content-negotiation headers; review exact direct media permissions to enable." : "Declares playback headers outside the supported policy. Those requests cannot be played.").font(.caption).foregroundStyle(.orange)
                    }
                    Text(item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                }
                Section {
                    Button("Save and review permissions") { reviewing = packages.confirmPending(keepReviewOpen: true) }
                        .buttonStyle(.borderedProminent)
                    Text("Saving does not execute JavaScript. Review the package code and requested network permissions before enabling it.")
                    if packages.modules.contains(where: { $0.id == item.id }) {
                        Text("This replaces the saved package for the same module ID; changed bytes require a new approval.").foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Review module")
            .navigationDestination(isPresented: $reviewing) { LocalModuleReviewView(item: item) }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { packages.cancelPending() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save inactive") { packages.confirmPending() }
                }
            }
        }
    }
}
