import LibraryCore
import MediaCore
import SourceEngine
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    @Environment(DownloadManager.self) private var downloads
    @State private var cacheBytes = 0

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if let problem = model.storageProblem { InlineProblem(message: "Your library couldn't be opened, so changes won't be kept this time. \(problem)") }
                HStack(spacing: 12) {
                    NavigationLink(value: Route.sources) { tile("Sources", sources.updates.isEmpty ? "\(sources.enabled.count) active" : "\(sources.updates.count) to update", "square.stack.3d.up.fill") }
                    NavigationLink(value: Route.downloads) { tile("Downloads", downloads.usedBytes.formatted(.byteCount(style: .file)), "arrow.down.circle.fill") }
                }
                .buttonStyle(PressStyle())
                panel("Playback") {
                    choice("Preferred audio", selection: $settings.preferredAudio, options: AudioTrack.allCases) { $0 == .sub ? "Subtitled" : "Dubbed" }
                    choice("Streaming quality", selection: $settings.streamQuality, options: QualityPreference.choices, label: \.label)
                    toggle("Play the next episode automatically", $settings.autoplayNext)
                    toggle("Skip openings automatically", $settings.autoSkipIntro)
                    toggle("Try other sources when one fails", $settings.tryOtherSources)
                    if UIDevice.current.userInterfaceIdiom == .phone { toggle("Turn to landscape when playing", $settings.landscapePlayer) }
                    choice("Skip buttons", selection: $settings.seekStep, options: [5, 10, 15, 30]) { "\($0) seconds" }
                }
                panel("Subtitles") {
                    toggle("Show subtitles", $settings.subtitlesOn)
                    choice("Language", selection: $settings.subtitleLanguage, options: ["en", "es", "pt", "fr", "de", "it", "ar", "ru", "pl", "tr", "id", "ja", "hr", "sr", "sl"]) {
                        Locale.current.localizedString(forLanguageCode: $0)?.localizedCapitalized ?? $0
                    }
                    choice("Size", selection: $settings.subtitleScale, options: [0.8, 1, 1.25, 1.5]) { [0.8: "Small", 1: "Medium", 1.25: "Large", 1.5: "Very large"][$0] ?? "" }
                }
                panel("Downloads") {
                    choice("Quality", selection: $settings.downloadQuality, options: [.height(1080), .height(720), .height(480), .height(360), .height(2160)], label: \.label)
                    toggle("Download on Wi-Fi only", $settings.downloadsOnWiFiOnly)
                }
                panel("Appearance") { toggle("True black background", $settings.oledBlack) }
                panel("AniList") { NavigationLink { AniListView() } label: { row("Sync watched episodes") { value(model.account.viewer?.name ?? "Off") } } }
                panel("Storage") {
                    Button { clearCache() } label: { row("Clear artwork and info cache") { value(Int64(cacheBytes).formatted(.byteCount(style: .file))) } }
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text("AniChill \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "")").font(.footnote.weight(.semibold))
                    Text("Titles and artwork from AniList. Opening and ending times from AniSkip. AniChill hosts no video; sources are chosen by you.").font(.caption).foregroundStyle(Theme.faint)
                }
            }
            .frame(maxWidth: 760).padding(Theme.gutter).frame(maxWidth: .infinity)
        }
        .page().navigationTitle("Settings").onAppear { cacheBytes = ImageLoader.diskUsage }
    }

    private func clearCache() {
        Task {
            await ImageLoader.shared.clear()
            try? await model.store.clearCache()
            cacheBytes = ImageLoader.diskUsage
        }
    }

    private func tile(_ name: String, _ detail: String, _ symbol: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol).font(.title2).foregroundStyle(Theme.accent)
            VStack(alignment: .leading, spacing: 2) { Text(name).font(.headline).foregroundStyle(Theme.text); Text(detail).font(.caption).foregroundStyle(Theme.muted) }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Theme.raised, in: RoundedRectangle(cornerRadius: 18))
    }

    private func panel(_ name: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.sectionTitle).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) { content() }.padding(.horizontal, 16).padding(.vertical, 4).background(Theme.raised, in: RoundedRectangle(cornerRadius: 18))
        }
    }

    private func row(_ name: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack { Text(name).foregroundStyle(Theme.text).multilineTextAlignment(.leading); Spacer(minLength: 16); trailing() }.frame(minHeight: 50).contentShape(Rectangle())
    }

    private func value(_ text: String) -> some View { Text(text).foregroundStyle(Theme.muted) }

    private func toggle(_ name: String, _ value: Binding<Bool>) -> some View { Toggle(name, isOn: value).tint(Theme.accent).frame(minHeight: 50) }

    private func choice<T: Hashable>(_ name: String, selection: Binding<T>, options: [T], label: @escaping (T) -> String) -> some View {
        row(name) {
            Menu {
                Picker(name, selection: selection) { ForEach(options, id: \.self) { Text(label($0)).tag($0) } }
            } label: {
                HStack(spacing: 5) { Text(label(selection.wrappedValue)); Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.bold)) }.foregroundStyle(Theme.muted).frame(minHeight: 44)
            }
            .accessibilityLabel("\(name), \(label(selection.wrappedValue))")
        }
    }
}

struct AniListView: View {
    @Environment(AniListAccount.self) private var account
    @Environment(AppSettings.self) private var settings
    @Environment(AppModel.self) private var model
    @State private var imported: String?

    var body: some View {
        @Bindable var account = account
        @Bindable var settings = settings
        List {
            if let viewer = account.viewer {
                Section {
                    HStack(spacing: 14) {
                        Artwork(address: viewer.avatar, symbol: "person").frame(width: 48, height: 48).clipShape(Circle())
                        Text(viewer.name).font(.headline)
                    }
                    Toggle("Sync episodes as I finish them", isOn: $settings.syncAniList).tint(Theme.accent)
                    Button("Import my AniList watchlist") { Task { await importList() } }.disabled(account.isWorking)
                    if let imported { Text(imported).font(.subheadline).foregroundStyle(Theme.muted) }
                } footer: { Text("AniChill only raises your progress. Scores, notes and rewatches are left alone.") }
                .listRowBackground(Theme.raised)
                Section { Button("Disconnect", role: .destructive) { account.disconnect() } }.listRowBackground(Theme.raised)
            } else {
                Section {
                    Text("1. Open your AniList developer page and create a client.\n2. Set its redirect URL to \(AniListAccount.callback)\n3. Enter the client ID it shows.").font(.subheadline)
                    Link("Open AniList developer page", destination: URL(string: "https://anilist.co/settings/developer")!)
                    TextField("Client ID", text: $account.clientId).keyboardType(.numberPad)
                    Button("Connect") { account.connect() }.fontWeight(.bold).disabled(account.clientId.isEmpty || account.isWorking)
                } footer: { Text("You sign in on AniList's own page. AniChill never sees your password.") }
                .listRowBackground(Theme.raised)
            }
            if let message = account.message { Section { InlineProblem(message: message) }.listRowBackground(Color.clear) }
        }
        .page().navigationTitle("AniList")
    }

    private func importList() async {
        let titles = await account.importWatchlist()
        for title in titles { try? await model.store.set(.watchlist, title, included: true) }
        model.libraryChanged()
        if !titles.isEmpty { imported = "Added \(titles.count) titles to your watchlist." }
    }
}

struct WelcomeView: View {
    @Environment(AppSettings.self) private var settings
    @Environment(SourceManager.self) private var sources
    @Environment(AppModel.self) private var model
    @State private var isAdding = false

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Spacer()
            Text("Welcome to\nAniChill").font(.display(36))
            Text("Discover anime here, and watch through sources you add yourself.").font(.title3).foregroundStyle(Theme.muted)
            Spacer()
            VStack(spacing: 12) {
                Button { finish { model.open(.sources, in: .settings) } } label: { Text("Add a module repository").frame(maxWidth: .infinity) }.buttonStyle(MainButtonStyle(tint: Theme.accent))
                Button {
                    isAdding = true
                    Task {
                        try? await sources.installBuiltIn("open-cinema")
                        finish { model.open(.source("anichill-open-cinema"), in: .discover) }
                    }
                } label: { HStack { if isAdding { ProgressView() }; Text("Start with free open films") }.frame(maxWidth: .infinity) }.buttonStyle(QuietButtonStyle()).accessibilityIdentifier("welcome-open")
                Button("Just look around") { finish {} }.font(.subheadline.weight(.semibold)).foregroundStyle(Theme.muted).frame(minHeight: 44)
            }
        }
        .padding(28).frame(maxWidth: 520).frame(maxWidth: .infinity, maxHeight: .infinity).page()
    }

    private func finish(_ next: () -> Void) {
        settings.finishedWelcome = true
        next()
    }
}
