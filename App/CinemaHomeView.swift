import SwiftUI
import UniformTypeIdentifiers
import AniChillCore

@MainActor
struct CinemaHomeView: View {
    @EnvironmentObject private var state: AppState
    @EnvironmentObject private var packages: InstalledModuleStore
    @State private var showingFiles = false
    @State private var showingLink = false
    @State private var address = ""
    @State private var title = ""
    @State private var pendingLink: String?
    @State private var pendingTitle = ""

    private var continuing: [MediaItem] {
        state.media.filter { ($0.watchedFraction ?? 0) > 0.01 && ($0.watchedFraction ?? 1) < 0.95 }
    }
    private var activeCount: Int { packages.sessionGrants.count }

    var body: some View {
        NavigationStack {
            ZStack {
                CinemaBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 26) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("AniChill").font(.system(size: 36, weight: .heavy, design: .rounded))
                                Text(activeCount == 0 ? "Your media, your sources" : "\(activeCount) sources enabled")
                                    .font(.subheadline).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Menu {
                                Button("Open video link", systemImage: "link") { showingLink = true }
                                Button("Open local video", systemImage: "folder") { showingFiles = true }
                            } label: {
                                Image(systemName: "plus").font(.title2.weight(.medium)).frame(width: 46,height: 46)
                                    .background(.ultraThinMaterial, in: Circle())
                                    .overlay(Circle().strokeBorder(.white.opacity(0.18)))
                            }.accessibilityLabel("Add media")
                        }
                        if let recent = continuing.first {
                            Button { state.open(recent) } label: { hero(recent) }.buttonStyle(.plain)
                        } else {
                            NavigationLink { DiscoverSourcesView() } label: { discoverHero }.buttonStyle(.plain)
                        }
                        HStack(spacing: 12) {
                            NavigationLink { DiscoverSourcesView() } label: { shortcut("Discover", icon: "sparkle.magnifyingglass", color: .cyan) }
                            NavigationLink { LocalWatchlistView() } label: { shortcut("Watchlist", icon: "bookmark", color: .purple) }
                            NavigationLink { DownloadsView() } label: { shortcut("Downloads", icon: "arrow.down.circle", color: .mint) }
                        }.buttonStyle(.plain)
                        if activeCount == 0 && !packages.rememberedIDs.isEmpty {
                            Button { packages.enableRemembered() } label: {
                                Label("Enable remembered sources", systemImage: "bolt.fill").frame(maxWidth: .infinity)
                            }.buttonStyle(.borderedProminent)
                        }
                        if activeCount == 0 {
                            GlassPanel {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("Try AniChill").font(.title3.bold())
                                    Text("Install the original motion catalogue to test search, episodes, playback and downloads.").font(.subheadline).foregroundStyle(.secondary)
                                    Button { Task { await packages.enableOriginalDemo() } } label: {
                                        Label("Enable original source", systemImage: "play.rectangle").frame(maxWidth: .infinity)
                                    }.buttonStyle(.borderedProminent).disabled(packages.busy)
                                }
                            }
                        }
                        if continuing.count > 1 {
                            Text("Continue watching").font(.title2.bold())
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(continuing.dropFirst().prefix(15)) { media in
                                        Button { state.open(media) } label: { mediaCard(media) }.buttonStyle(.plain)
                                    }
                                }
                            }
                        }
                        if !state.watchlist.isEmpty {
                            HStack {
                                Text("My watchlist").font(.title2.bold()); Spacer()
                                NavigationLink("See all") { LocalWatchlistView() }.font(.subheadline)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 12) {
                                    ForEach(state.watchlist.prefix(15)) { title in
                                        VStack(alignment: .leading, spacing: 9) {
                                            CinemaTitleTile(title: title.title, subtitle: title.sourceName, symbol: "film")
                                            LocalSeriesNavigation(title: title).font(.caption)
                                        }.frame(width: 156)
                                    }
                                }
                            }
                        }
                        if !state.media.isEmpty {
                            Text("Recently opened").font(.title2.bold())
                            ForEach(state.media.prefix(6)) { item in
                                Button { state.open(item) } label: {
                                    HStack(spacing: 14) {
                                        Image(systemName: state.offlineURL(for: item) == nil ? "play.rectangle.fill" : "arrow.down.circle.fill")
                                            .font(.title2).foregroundStyle(.cyan)
                                            .frame(width: 52,height: 52).background(.cyan.opacity(0.10), in: RoundedRectangle(cornerRadius: 14))
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(item.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                                            Text(state.offlineURL(for: item) == nil ? "Streaming" : "Offline").font(.caption).foregroundStyle(.secondary)
                                        }
                                        Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                                    }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                                }.buttonStyle(.plain)
                            }
                        }
                        DisclosureGroup("Media tools") {
                            VStack(alignment: .leading, spacing: 12) {
                                Button("Open video link", systemImage: "link") { showingLink = true }
                                Button("Open local file", systemImage: "folder") { showingFiles = true }
                                NavigationLink("Original motion demo") { DemoModuleView() }
                                Button("Original HLS demo") { state.addMedia(HLSFixture.previewURL, title: "HLS motion preview") }
                            }.padding(.vertical,12)
                        }.font(.subheadline).padding(.bottom, 12)
                    }.padding(20).frame(maxWidth: 820)
                }
            }.toolbar(.hidden, for: .navigationBar)
            .fileImporter(isPresented: $showingFiles, allowedContentTypes: [.movie]) { result in
                switch result { case .success(let url): state.importLocal(url); case .failure(let error): state.error = error.localizedDescription }
            }
            .sheet(isPresented: $showingLink, onDismiss: {
                if let link = pendingLink { pendingLink = nil; state.addMedia(link, title: pendingTitle) }
            }) {
                NavigationStack {
                    Form {
                        TextField("Title (optional)", text: $title)
                        TextField("https://…", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                        Button("Play video") {
                            let url = address.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard RepositoryParser.httpsURL(url) != nil else { return }
                            pendingLink = url; pendingTitle = title; showingLink = false
                        }.disabled(RepositoryParser.httpsURL(address.trimmingCharacters(in: .whitespacesAndNewlines)) == nil)
                    }.navigationTitle("Open media").toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { showingLink = false } } }
                }.presentationDetents([.medium])
            }
        }
    }

    private func hero(_ item: MediaItem) -> some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 30).fill(LinearGradient(colors: [.indigo.opacity(0.85), .blue.opacity(0.22), .black.opacity(0.85)], startPoint: .topTrailing, endPoint: .bottomLeading))
            Image(systemName: "play.circle.fill").font(.system(size: 118, weight: .ultraLight)).foregroundStyle(.white.opacity(0.09)).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(20)
            VStack(alignment: .leading, spacing: 12) {
                Text("Continue watching").font(.subheadline.weight(.medium)).foregroundStyle(.cyan)
                Text(item.title).font(.system(size: 29, weight: .bold, design: .rounded)).lineLimit(3)
                ProgressView(value: item.watchedFraction ?? 0).tint(.cyan)
                Label("Resume", systemImage: "play.fill").font(.headline).padding(.horizontal,18).padding(.vertical,10).background(.white, in: Capsule()).foregroundStyle(.black)
            }.padding(24)
        }.frame(minHeight: 250).clipShape(RoundedRectangle(cornerRadius: 30)).overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.15)))
    }
    private var discoverHero: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 30).fill(LinearGradient(colors: [Color.indigo.opacity(0.9), Color(red:0.07,green:0.12,blue:0.23), .black], startPoint: .topTrailing, endPoint: .bottomLeading))
            Image(systemName: "sparkle.magnifyingglass").font(.system(size: 116, weight: .ultraLight)).foregroundStyle(.cyan.opacity(0.16)).frame(maxWidth: .infinity,maxHeight: .infinity,alignment: .topTrailing).padding(22)
            VStack(alignment: .leading, spacing: 12) {
                Text("Find your next watch").font(.system(size: 32, weight: .heavy, design: .rounded))
                Text("Browse your enabled anime, movie and series sources.").font(.subheadline).foregroundStyle(.secondary)
                Label("Explore sources", systemImage: "arrow.right").font(.headline).foregroundStyle(.black).padding(.horizontal,18).padding(.vertical,10).background(.cyan, in: Capsule())
            }.padding(24)
        }.frame(minHeight: 245).clipShape(RoundedRectangle(cornerRadius: 30)).overlay(RoundedRectangle(cornerRadius: 30).strokeBorder(.white.opacity(0.15)))
    }
    private func shortcut(_ name: String, icon: String, color: Color) -> some View {
        VStack(spacing: 9) {
            Image(systemName: icon).font(.system(size: 25, weight: .medium)).foregroundStyle(color)
            Text(name).font(.caption.weight(.semibold)).foregroundStyle(.primary)
        }.frame(maxWidth: .infinity).padding(.vertical,18).background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20)).overlay(RoundedRectangle(cornerRadius:20).strokeBorder(.white.opacity(0.12)))
    }
    private func mediaCard(_ item: MediaItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            CinemaTitleTile(title: item.title, subtitle: item.episode?.key.language.uppercased() ?? "Media", symbol: "play.rectangle")
            ProgressView(value: item.watchedFraction ?? 0).tint(.cyan)
        }.frame(width: 164)
    }
}

struct CinemaTitleTile: View {
    let title: String
    let subtitle: String
    let symbol: String
    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RoundedRectangle(cornerRadius: 18).fill(LinearGradient(colors: [.indigo.opacity(0.65), .black.opacity(0.8)], startPoint: .topTrailing, endPoint: .bottomLeading))
            Image(systemName: symbol).font(.system(size: 46, weight: .ultraLight)).foregroundStyle(.white.opacity(0.20)).frame(maxWidth: .infinity,maxHeight: .infinity, alignment: .topTrailing).padding(14)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.subheadline.weight(.bold)).lineLimit(3)
                Text(subtitle).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
            }.padding(12)
        }.frame(height: 132).overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.white.opacity(0.13)))
    }
}
