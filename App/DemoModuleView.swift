import SwiftUI
import AniChillCore

/// Runs only the app-owned demo module. The source's example.com URL is a sentinel,
/// never requested over the network; the original video is a bundled resource.
@MainActor
struct DemoModuleView: View {
    @EnvironmentObject private var state: AppState
    @State private var query = "motion"
    @State private var cards: [ModuleCard] = []
    @State private var failure: String?

    var body: some View {
        List {
            Section {
                TextField("Search demo catalogue", text: $query)
                    .onSubmit(runSearch)
                Button("Search", action: runSearch)
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            Section("Results") {
                ForEach(cards) { card in
                    NavigationLink {
                        DemoDetailsView(reference: card.href)
                    } label: {
                        Label(card.title, systemImage: "film")
                    }
                }
                if cards.isEmpty { Text("No matching media").foregroundStyle(.secondary) }
            }
        }
        .navigationTitle("Demo source")
        .onAppear(perform: runSearch)
    }

    private func runSearch() {
        do {
            cards = try BundledDemoRuntime().search(query)
            failure = nil
        } catch {
            cards = []
            failure = error.localizedDescription
        }
    }
}

@MainActor
private struct DemoDetailsView: View {
    let reference: String
    @EnvironmentObject private var state: AppState
    @State private var details: ModuleDetails?
    @State private var episodes: [ModuleEpisode] = []
    @State private var failure: String?

    var body: some View {
        List {
            if let details {
                Section {
                    Text(details.description)
                } header: { Text(details.title) }
            }
            if let failure { Text(failure).foregroundStyle(.red) }
            Section("Episodes") {
                ForEach(episodes) { item in
                    Button {
                        play(item)
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(item.title)
                                Text("Original test video").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "play.circle.fill").font(.title2)
                        }
                    }
                }
            }
        }
        .navigationTitle(details?.title ?? "Details")
        .task { load() }
    }

    private func load() {
        do {
            let runtime = try BundledDemoRuntime()
            details = try runtime.details(reference)
            episodes = try runtime.episodes(reference)
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    private func play(_ episode: ModuleEpisode) {
        do {
            let result = try BundledDemoRuntime().stream(episode.href, language: "sub")
            guard result.validatedURL?.absoluteString == BundledDemoRuntime.mediaReference,
                  let video = Bundle.main.url(forResource: "anichill-demo", withExtension: "mp4") else {
                throw ModuleRuntimeError.invalidResult
            }
            state.active = MediaItem(title: episode.title, url: video)
        } catch { failure = error.localizedDescription }
    }
}
