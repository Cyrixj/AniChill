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
                .preferredColorScheme(.dark).tint(Theme.accent)
                .task { await model.start() }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    static var orientations: UIInterfaceOrientationMask = AppDelegate.standard

    func application(_ application: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        // Page titles use the same wide lettering as the rest of the app.
        UINavigationBar.appearance().largeTitleTextAttributes = [.font: UIFont.systemFont(ofSize: 31, weight: .heavy, width: .expanded)]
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

    var body: some View {
        @Bindable var model = model
        @Bindable var player = player
        TabView(selection: $model.tab) {
            tab(.home, "Home", "house.fill") { HomeView() }
            tab(.discover, "Discover", "sparkles.rectangle.stack.fill") { DiscoverView() }
            tab(.search, "Search", "magnifyingglass") { SearchView() }
            tab(.library, "Library", "books.vertical.fill") { LibraryView() }
            tab(.settings, "Settings", "gearshape.fill") { SettingsView() }
        }
        .environment(\.ground, settings.oledBlack ? .black : Theme.ground)
        .fullScreenCover(isPresented: $player.isPresented) {
            PlayerScreen()
                .environment(model).environment(settings).environment(model.sources).environment(player).environment(model.downloads)
                .preferredColorScheme(.dark).tint(Theme.accent)
        }
        .sheet(isPresented: Binding { model.isReady && !settings.finishedWelcome } set: { if !$0 { settings.finishedWelcome = true } }) {
            WelcomeView().interactiveDismissDisabled()
        }
    }

    private func tab(_ tab: AppTab, _ name: String, _ symbol: String, @ViewBuilder content: () -> some View) -> some View {
        NavigationStack(path: model.path(for: tab)) {
            content().navigationDestination(for: Route.self) { RouteView(route: $0) }
        }
        .tabItem { Label(name, systemImage: symbol) }
        .tag(tab)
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
