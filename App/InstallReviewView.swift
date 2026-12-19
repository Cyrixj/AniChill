import SwiftUI

struct InstallReviewView: View {
    let item: InstalledModule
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
                    if let headers = item.manifest.config.streamHeaders, !headers.isEmpty { Text("Declares custom playback headers. These are not supported by AniChill’s current player contract.").font(.caption).foregroundStyle(.orange) }
                    Text(item.sha256).font(.caption.monospaced()).textSelection(.enabled)
                }
                Section {
                    Text("Saving this ZIP will not run its JavaScript. To run it, explicitly review the code and exact request permissions, or verify a signed AniChill publisher authorization.")
                    if packages.modules.contains(where: { $0.id == item.id }) {
                        Text("This replaces the saved package for the same module ID; changed bytes require a new approval.").foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Review module")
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
