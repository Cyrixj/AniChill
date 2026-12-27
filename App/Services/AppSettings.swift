import Foundation
import MediaCore
import Observation
import SourceEngine

/// User preferences, saved as they change.
@MainActor @Observable
final class AppSettings {
    @ObservationIgnored private let defaults: UserDefaults

    var oledBlack: Bool { didSet { defaults.set(oledBlack, forKey: "oledBlack") } }
    var preferredAudio: AudioTrack { didSet { defaults.set(preferredAudio.rawValue, forKey: "preferredAudio") } }
    var streamQuality: QualityPreference { didSet { save(streamQuality, "streamQuality") } }
    var downloadQuality: QualityPreference { didSet { save(downloadQuality, "downloadQuality") } }
    var downloadsOnWiFiOnly: Bool { didSet { defaults.set(downloadsOnWiFiOnly, forKey: "downloadsOnWiFiOnly") } }
    var autoplayNext: Bool { didSet { defaults.set(autoplayNext, forKey: "autoplayNext") } }
    var autoSkipIntro: Bool { didSet { defaults.set(autoSkipIntro, forKey: "autoSkipIntro") } }
    var tryOtherSources: Bool { didSet { defaults.set(tryOtherSources, forKey: "tryOtherSources") } }
    var seekStep: Int { didSet { defaults.set(seekStep, forKey: "seekStep") } }
    var playbackSpeed: Double { didSet { defaults.set(playbackSpeed, forKey: "playbackSpeed") } }
    var subtitlesOn: Bool { didSet { defaults.set(subtitlesOn, forKey: "subtitlesOn") } }
    var subtitleLanguage: String { didSet { defaults.set(subtitleLanguage, forKey: "subtitleLanguage"); if subtitleLanguage != oldValue { subtitleName = nil } } }
    /// The exact track picked last, for sources with several in one language.
    var subtitleName: String? { didSet { defaults.set(subtitleName, forKey: "subtitleName") } }
    var subtitleScale: Double { didSet { defaults.set(subtitleScale, forKey: "subtitleScale") } }
    /// Language of the last audio track the viewer picked by hand.
    var audioLanguage: String? { didSet { defaults.set(audioLanguage, forKey: "audioLanguage") } }
    var landscapePlayer: Bool { didSet { defaults.set(landscapePlayer, forKey: "landscapePlayer") } }
    /// "map", "list", or nil to let the length of the show decide.
    var episodeLayout: String? { didSet { defaults.set(episodeLayout, forKey: "episodeLayout") } }
    var enhanceLevel: EnhanceLevel { didSet { defaults.set(enhanceLevel.rawValue, forKey: "enhanceLevel") } }
    /// The app's whole look, shared with every view through `Theme`.
    var look: Look { didSet { defaults.set(look.rawValue, forKey: "look"); Looks.shared.current = look; Theme.styleBars() } }
    var playsIntro: Bool { didSet { defaults.set(playsIntro, forKey: "playsIntro") } }
    var playsIntroSound: Bool { didSet { defaults.set(playsIntroSound, forKey: "playsIntroSound") } }
    var finishedWelcome: Bool { didSet { defaults.set(finishedWelcome, forKey: "finishedWelcome") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        func flag(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) as? Bool ?? fallback }
        func stored<T: Decodable>(_ key: String, _ fallback: T) -> T {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        oledBlack = flag("oledBlack", false)
        preferredAudio = defaults.string(forKey: "preferredAudio").flatMap(AudioTrack.init) ?? .sub
        streamQuality = stored("streamQuality", .auto)
        downloadQuality = stored("downloadQuality", .height(1080))
        downloadsOnWiFiOnly = flag("downloadsOnWiFiOnly", true)
        autoplayNext = flag("autoplayNext", true)
        autoSkipIntro = flag("autoSkipIntro", false)
        tryOtherSources = flag("tryOtherSources", true)
        seekStep = defaults.object(forKey: "seekStep") as? Int ?? 10
        playbackSpeed = defaults.object(forKey: "playbackSpeed") as? Double ?? 1
        subtitlesOn = flag("subtitlesOn", true)
        subtitleLanguage = defaults.string(forKey: "subtitleLanguage") ?? "en"
        subtitleName = defaults.string(forKey: "subtitleName")
        subtitleScale = defaults.object(forKey: "subtitleScale") as? Double ?? 1
        audioLanguage = defaults.string(forKey: "audioLanguage")
        landscapePlayer = flag("landscapePlayer", true)
        episodeLayout = defaults.string(forKey: "episodeLayout")
        // Until 1.7 this was a switch.
        enhanceLevel = defaults.string(forKey: "enhanceLevel").flatMap(EnhanceLevel.init) ?? (flag("enhancePicture", false) ? .strong : .off)
        playsIntro = flag("playsIntro", true)
        playsIntroSound = flag("playsIntroSound", true)
        // Version 2.0 opens in its new look once; after that the viewer's choice stands.
        if defaults.bool(forKey: "metPremiere") { look = defaults.string(forKey: "look").flatMap(Look.init) ?? .premiere } else {
            look = .premiere
            defaults.set(true, forKey: "metPremiere")
            defaults.set(Look.premiere.rawValue, forKey: "look")
        }
        finishedWelcome = flag("finishedWelcome", false)
        if defaults === UserDefaults.standard {
            Looks.shared.current = look
            Theme.styleBars()
        }
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        defaults.set(try? JSONEncoder().encode(value), forKey: key)
    }
}
