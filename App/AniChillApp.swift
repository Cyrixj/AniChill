import SwiftUI
import UIKit

@main
struct AniChillApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model = AppModel.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model).environment(model.settings).environment(model.sources)
                .environment(model.player).environment(model.downloads)
                .preferredColorScheme(.dark).tint(Theme.mark)
                .task { await model.start() }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientations: UIInterfaceOrientationMask = AppDelegate.standard

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        Theme.styleBars()
        return true
    }
    static var standard: UIInterfaceOrientationMask { UIDevice.current.userInterfaceIdiom == .pad ? .all : .allButUpsideDown }

    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask { Self.orientations }

    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        AppModel.shared.downloads.backgroundCompletions[identifier] = completionHandler
    }

    /// Turns the phone's interface for the player and back afterwards.
    static func rotate(landscape: Bool) {
        guard UIDevice.current.userInterfaceIdiom == .phone else { return }
        orientations = landscape ? .landscape : standard
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            var controller = scene.keyWindow?.rootViewController
            while let current = controller {
                current.setNeedsUpdateOfSupportedInterfaceOrientations()
                controller = current.presentedViewController
            }
            scene.requestGeometryUpdate(.iOS(interfaceOrientations: landscape ? .landscapeRight : .portrait)) { _ in }
        }
    }
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings
    @Environment(PlayerController.self) private var player
    @State private var isTyping = false

    var body: some View {
        @Bindable var player = player
        Group {
            if settings.look == .cinema {
                VStack(spacing: 0) {
                    tabs
                    if !isTyping { CinemaTabBar() }
                }
                .background(Color.black.ignoresSafeArea())
            } else { tabs }
        }
        // Bars drawn by iOS only pick up a new look when they are made again.
        .id(settings.look)
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in isTyping = true }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in isTyping = false }
        .environment(\.ground, settings.oledBlack ? .black : Theme.ground)
        .fullScreenCover(isPresented: $player.isPresented) {
            PlayerScreen()
                .environment(model).environment(settings).environment(model.sources).environment(player).environment(model.downloads)
                .preferredColorScheme(.dark).tint(Theme.mark)
        }
        .sheet(isPresented: Binding { model.isReady && !settings.finishedWelcome } set: { if !$0 { settings.finishedWelcome = true } }) {
            WelcomeView().interactiveDismissDisabled()
        }
    }

    private var tabs: some View {
        @Bindable var model = model
        return TabView(selection: $model.tab) {
            tab(.home, "Home", "house.fill") { HomeView() }
            tab(.discover, "Discover", "sparkles.rectangle.stack.fill") { DiscoverView() }
            tab(.search, "Search", "magnifyingglass") { SearchView() }
            tab(.library, "Library", "books.vertical.fill") { LibraryView() }
            tab(.settings, "Settings", "gearshape.fill") { SettingsView() }
        }
    }

    private func tab(_ tab: AppTab, _ name: String, _ symbol: String, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack(path: model.path(for: tab)) {
            content().navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .toolbar(settings.look == .cinema ? .hidden : .automatic, for: .tabBar)
        .tabItem { Label(name, systemImage: symbol) }
        .tag(tab)
    }
}

/// A floating plate with a picture and a name for every tab. The open tab sits
/// on solid red, which slides along when another one is chosen.
private struct CinemaTabBar: View {
    @Environment(AppModel.self) private var model
    @Namespace private var marker
    private let tabs: [(tab: AppTab, name: String, symbol: String, open: String)] = [
        (.home, "Home", "house", "house.fill"), (.discover, "Discover", "safari", "safari.fill"), (.search, "Search", "magnifyingglass", "magnifyingglass"),
        (.library, "Library", "books.vertical", "books.vertical.fill"), (.settings, "Settings", "gearshape", "gearshape.fill")
    ]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.tab) { item in
                let isOn = model.tab == item.tab
                Button {
                    // A second tap goes back to the start of the tab, as in any app.
                    if isOn { model.paths[item.tab] = NavigationPath() } else { model.tab = item.tab }
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: isOn ? item.open : item.symbol).font(.system(size: 19, weight: isOn ? .bold : .medium)).frame(height: 23)
                        Text(item.name).font(.system(size: 11, weight: isOn ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(isOn ? Theme.onTint : Theme.muted).frame(maxWidth: .infinity).frame(height: 54)
                    .background { if isOn { RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Theme.accent).matchedGeometryEffect(id: "open", in: marker) } }
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle()).accessibilityLabel(item.name).accessibilityIdentifier("tab-\(item.name)").accessibilityAddTraits(isOn ? [.isSelected] : [])
            }
        }
        .padding(5)
        .background { RoundedRectangle(cornerRadius: 19, style: .continuous).fill(Theme.raised) }
        .overlay { RoundedRectangle(cornerRadius: 19, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 1).allowsHitTesting(false) }
        .animation(.spring(duration: 0.32, bounce: 0.15), value: model.tab)
        .sensoryFeedback(.selection, trigger: model.tab)
        .frame(maxWidth: 560).padding(.horizontal, 14).padding(.top, 4).frame(maxWidth: .infinity)
        .background(Color.black.ignoresSafeArea())
        // The page fades out above the plate instead of being cut off.
        .overlay(alignment: .top) { LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 30).offset(y: -30).allowsHitTesting(false) }
        .padding(.bottom, -12)
        .accessibilityElement(children: .contain).accessibilityLabel("Tab bar")
    }
}

struct RouteView: View {
    let route: Route
    var body: some View {
        switch route {
        case .title(let title): TitleView(title: title)
        case .browse(let name, let filter): BrowseView(name: name, filter: filter)
        case .shelf(let name, let titles): ShelfPage(name: name, titles: titles)
        case .downloads: DownloadsView()
        case .sources: SourcesView()
        case .repository(let id): RepositoryView(id: id)
        case .source(let id): SourceBrowseView(id: id)
        case .sourceSettings(let id): SourceSettingsView(id: id)
        case .schedule: ScheduleView()
        }
    }
}
