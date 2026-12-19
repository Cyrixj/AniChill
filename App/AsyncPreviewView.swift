import SwiftUI
import AniChillCore

@MainActor
struct AsyncPreviewView: View {
    @EnvironmentObject private var state: AppState
    @State private var result = ""
    @State private var busy = false
    @State private var ready = false
    @State private var failure: String?
    private let digest = "952708d90145a0f07bfd314842f35e362d6e8caa6eb2d3a39f625f73ceb99afe"

    var body: some View {
        List {
            Section("Asynchronous module preview") {
                Text("Runs an original, bundled ZIP module through a separate WebKit content process without a media-source network bridge.")
                Button { Task { await test() } } label: {
                    HStack { if busy { ProgressView() }; Text("Run module test") }
                }.disabled(busy)
                if !result.isEmpty { Text(result).foregroundStyle(.cyan) }
                if let failure { Text(failure).foregroundStyle(.red) }
                if ready {
                    Button("Play bundled preview") {
                        if let clip = Bundle.main.url(forResource: "anichill-demo", withExtension: "mp4") {
                            state.active = MediaItem(title: "Motion preview", url: clip)
                        }
                    }
                }
            }
        }.navigationTitle("Runtime preview")
    }

    private func test() async {
        busy = true; ready = false; failure = nil; result = ""
        defer { busy = false }
        do {
            guard let url = Bundle.main.url(forResource: "anichill-async-preview", withExtension: "zip") else { throw ModuleRuntimeError.unavailable }
            let module = try ModulePackageInspector.inspect(Data(contentsOf: url))
            let runtime = try IsolatedModulePreview(reviewedFixture: module, pinnedDigest: digest)
            try await runtime.prepare()
            let cards = try await runtime.search("async")
            guard let card = cards.first else { throw ModuleRuntimeError.invalidResult }
            let details = try await runtime.details(card.href)
            let episodes = try await runtime.episodes(card.href)
            guard let episode = episodes.first else { throw ModuleRuntimeError.invalidResult }
            let stream = try await runtime.stream(episode.href, language: "sub")
            guard stream.validatedURL?.absoluteString == BundledDemoRuntime.mediaReference else { throw ModuleRuntimeError.invalidResult }
            result = "\(details.title) · \(episodes.count) episode · media resolved"
            ready = true
        } catch { failure = error.localizedDescription }
    }
}
