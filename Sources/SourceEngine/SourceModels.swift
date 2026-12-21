import Foundation

public enum AudioTrack: String, Codable, CaseIterable, Sendable, Identifiable {
    case sub, dub
    public var id: String { rawValue }
    public var label: String { self == .sub ? "Sub" : "Dub" }
}

public struct SourceItem: Codable, Hashable, Sendable, Identifiable {
    public var moduleId: String
    /// The reference handed back to the module to open this title.
    public var ref: String
    public var title: String
    public var alternativeTitles: [String]
    public var image: String?
    public var summary: String?
    public var year: Int?
    public var format: String?
    public var genres: [String]
    public var hasSub: Bool?
    public var hasDub: Bool?
    public var anilistId: Int?

    public var id: String { moduleId + "|" + ref }

    public init(moduleId: String, ref: String, title: String, alternativeTitles: [String] = [], image: String? = nil,
                summary: String? = nil, year: Int? = nil, format: String? = nil, genres: [String] = [],
                hasSub: Bool? = nil, hasDub: Bool? = nil, anilistId: Int? = nil) {
        self.moduleId = moduleId
        self.ref = ref
        self.title = title
        self.alternativeTitles = alternativeTitles
        self.image = image
        self.summary = summary
        self.year = year
        self.format = format
        self.genres = genres
        self.hasSub = hasSub
        self.hasDub = hasDub
        self.anilistId = anilistId
    }
}

public struct SourceSection: Hashable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var items: [SourceItem]
}

public struct SourcePage: Hashable, Sendable {
    public var items: [SourceItem]
    public var page: Int
    public var hasMore: Bool
}

public struct SourceEpisode: Codable, Hashable, Sendable, Identifiable {
    public var ref: String
    public var number: Double
    public var season: Int?
    public var title: String?
    public var image: String?
    public var summary: String?
    public var hasSub: Bool
    public var hasDub: Bool

    public var id: String { ref }

    public init(ref: String, number: Double, season: Int? = nil, title: String? = nil, image: String? = nil,
                summary: String? = nil, hasSub: Bool = true, hasDub: Bool = false) {
        self.ref = ref
        self.number = number
        self.season = season
        self.title = title
        self.image = image
        self.summary = summary
        self.hasSub = hasSub
        self.hasDub = hasDub
    }

    public var label: String {
        number == number.rounded() ? String(Int(number)) : String(number)
    }

    public func offers(_ audio: AudioTrack) -> Bool { audio == .sub ? hasSub : hasDub }
}

public struct SourceSubtitle: Codable, Hashable, Sendable, Identifiable {
    public var url: URL
    public var label: String
    public var language: String?
    public var headers: [String: String]
    public var id: String { url.absoluteString }

    public init(url: URL, label: String, language: String? = nil, headers: [String: String] = [:]) {
        self.url = url
        self.label = label
        self.language = language
        self.headers = headers
    }
}

public struct TimeSpan: Codable, Hashable, Sendable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) {
        self.start = start
        self.end = end
    }
}

public struct SourceStream: Codable, Hashable, Sendable {
    public enum Container: String, Codable, Sendable { case hls, file, unknown }

    public struct Option: Codable, Hashable, Sendable, Identifiable {
        public var url: URL
        public var label: String?
        public var container: Container
        public var headers: [String: String]
        public var id: String { (label ?? "") + url.absoluteString }

        public init(url: URL, label: String? = nil, container: Container = .unknown, headers: [String: String] = [:]) {
            self.url = url
            self.label = label
            self.container = container
            self.headers = headers
        }

        /// Vertical resolution read from the label, e.g. "1080p" or "4K".
        public var height: Int? {
            guard let label = label?.lowercased() else { return nil }
            if label.contains("4k") || label.contains("uhd") { return 2160 }
            guard let range = label.range(of: #"\b\d{3,4}(?=p|\b)"#, options: .regularExpression) else { return nil }
            return Int(label[range]).flatMap { (144...4320).contains($0) ? $0 : nil }
        }
    }

    public var options: [Option]
    public var subtitles: [SourceSubtitle]
    public var isLive: Bool
    public var intro: TimeSpan?
    public var outro: TimeSpan?

    public init(options: [Option], subtitles: [SourceSubtitle] = [], isLive: Bool = false, intro: TimeSpan? = nil, outro: TimeSpan? = nil) {
        self.options = options
        self.subtitles = subtitles
        self.isLive = isLive
        self.intro = intro
        self.outro = outro
    }
}

/// Turns module responses into app models. Each reader accepts the documented
/// contract shape plus the small variations older contract versions allowed.
enum ResponseReader {
    static func items(_ value: JSONValue, module: String) -> [SourceItem] {
        let list = value.array ?? value.first("items", "results", "data", "list")?.array ?? []
        var seen = Set<String>()
        return list.compactMap { item($0, module: module) }.filter { seen.insert($0.ref).inserted }
    }

    static func item(_ json: JSONValue, module: String) -> SourceItem? {
        guard let ref = json.text("href", "url", "id", "link"), let title = title(json) else { return nil }
        return SourceItem(
            moduleId: module, ref: ref, title: title, alternativeTitles: aliases(json), image: image(json),
            summary: json.text("description", "overview", "synopsis"),
            year: year(json), format: json.text("format", "type", "kind"),
            genres: json.first("genres", "tags")?.array?.compactMap { $0.text ?? $0.text("name") } ?? [],
            hasSub: json.first("subAvailable", "hasSub")?.bool,
            hasDub: json.first("dubAvailable", "hasDub")?.bool,
            anilistId: json.first("anilistId", "aniListId", "anilist_id")?.number.map(Int.init)
        )
    }

    static func title(_ json: JSONValue) -> String? {
        if let title = json.text("title", "name") { return title }
        let nested = json["title"] ?? json["name"]
        return nested?.text("english", "userPreferred", "romaji", "native")
    }

    static func aliases(_ json: JSONValue) -> [String] {
        var all: [String] = []
        for key in ["altTitles", "alternativeTitles", "aliases", "synonyms", "otherNames"] {
            guard let value = json[key] else { continue }
            if let list = value.array { all += list.compactMap { $0.text ?? $0.text("title") } }
            else if let text = value.text { all += text.components(separatedBy: CharacterSet(charactersIn: ";|\n")) }
        }
        all += [json.text("englishTitle"), json.text("romajiTitle"), json.text("japaneseTitle"), json.text("nativeTitle")].compactMap { $0 }
        if let nested = json["title"]?.object { all += nested.values.compactMap(\.text) }
        return Array(Set(all.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })).sorted()
    }

    static func image(_ json: JSONValue) -> String? {
        for key in ["image", "imageUrl", "posterUrl", "poster", "cover", "coverImage", "coverUrl", "thumbnail", "thumbnailUrl", "img"] {
            guard let value = json[key] else { continue }
            if let text = value.text, text.hasPrefix("http") { return text }
            if let text = value.text("extraLarge", "large", "url", "medium") { return text }
        }
        return nil
    }

    static func year(_ json: JSONValue) -> Int? {
        for key in ["year", "releaseYear", "seasonYear", "airdate", "releaseDate", "released"] {
            guard let text = json[key]?.text, let range = text.range(of: #"\b(19|20)\d{2}\b"#, options: .regularExpression) else { continue }
            return Int(text[range])
        }
        return nil
    }

    static func sections(_ value: JSONValue, module: String) -> [SourceSection] {
        let list = value["sections"]?.array ?? value.array ?? []
        return list.enumerated().compactMap { index, entry in
            let items = items(entry, module: module)
            guard !items.isEmpty else { return nil }
            return SourceSection(id: entry.text("id") ?? "section-\(index)", title: entry.text("title", "name") ?? "Browse", items: items)
        }
    }

    static func episodes(_ value: JSONValue) -> [SourceEpisode] {
        let list = value.array ?? value.first("episodes", "items", "data", "results")?.array ?? []
        var seen = Set<String>()
        return list.enumerated().compactMap { index, json -> SourceEpisode? in
            guard let ref = json.text("href", "url", "id", "link"), seen.insert(ref).inserted else { return nil }
            return SourceEpisode(
                ref: ref,
                number: json.first("number", "episodeNumber", "episode", "ep")?.number ?? Double(index + 1),
                season: json.first("season", "seasonNumber")?.number.map(Int.init),
                title: json.text("title", "name"),
                image: image(json),
                summary: json.text("description", "overview"),
                hasSub: json.first("subAvailable", "hasSub")?.bool ?? true,
                hasDub: json.first("dubAvailable", "hasDub")?.bool ?? false
            )
        }.sorted { ($0.season ?? 1, $0.number) < ($1.season ?? 1, $1.number) }
    }

    // MARK: Streams

    static func stream(_ value: JSONValue) -> SourceStream? {
        if let text = value.text {
            guard let option = option(url: text, label: nil, type: nil, headers: [:]) else { return nil }
            return SourceStream(options: [option])
        }
        if value.array != nil {
            let options = self.options(value, headers: [:], type: nil)
            return options.isEmpty ? nil : SourceStream(options: options)
        }
        let headers = value["headers"]?.stringMap() ?? [:]
        let type = value.text("streamType", "type", "format")
        var options: [SourceStream.Option] = []
        for key in ["streams", "qualities", "sources", "servers", "alternatives"] {
            if let list = value[key] { options += self.options(list, headers: headers, type: type) }
        }
        if let main = value.text("url", "streamUrl", "stream", "file", "src"),
           let option = option(url: main, label: value.text("quality", "label"), type: type, headers: headers),
           !options.contains(where: { $0.url == option.url }) {
            options.insert(option, at: 0)
        }
        guard !options.isEmpty else { return nil }
        return SourceStream(
            options: options,
            subtitles: subtitles(value.first("subtitles", "captions", "subtitle", "tracks"), headers: headers),
            isLive: value["isLive"]?.bool ?? false,
            intro: span(value["intro"]),
            outro: span(value["outro"])
        )
    }

    private static func options(_ value: JSONValue, headers: [String: String], type: String?) -> [SourceStream.Option] {
        // {"720p": "https://…"}
        if let fields = value.object {
            return fields.sorted { $0.key < $1.key }.compactMap { option(url: $0.value.text, label: $0.key, type: type, headers: headers) }
        }
        guard let list = value.array else { return [] }
        var found: [SourceStream.Option] = []
        var label: String?
        for entry in list {
            if let text = entry.text {
                // The documented flat form alternates labels and addresses.
                if let option = option(url: text, label: label, type: type, headers: headers) {
                    found.append(option)
                    label = nil
                } else {
                    label = text
                }
            } else if let address = entry.text("url", "streamUrl", "file", "src") {
                let own = entry["headers"]?.stringMap() ?? [:]
                let name = [entry.text("quality", "label", "title", "name"), entry.text("server")].compactMap { $0 }.joined(separator: " · ")
                if let option = option(url: address, label: name.isEmpty ? nil : name, type: entry.text("streamType", "type", "format") ?? type,
                                       headers: headers.merging(own) { $1 }) {
                    found.append(option)
                }
            }
        }
        var seen = Set<URL>()
        return found.filter { seen.insert($0.url).inserted }
    }

    private static func option(url text: String?, label: String?, type: String?, headers: [String: String]) -> SourceStream.Option? {
        guard let url = mediaURL(text) else { return nil }
        return SourceStream.Option(url: url, label: label, container: container(url, type), headers: playbackHeaders(headers))
    }

    static func mediaURL(_ text: String?) -> URL? {
        guard var text else { return nil }
        if text.hasPrefix("//") { text = "https:" + text }
        guard let url = URL(string: text) ?? text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased(), !NetworkPolicy.isPrivateAddress(host), !NetworkPolicy.isPrivateName(host) else { return nil }
        return url
    }

    private static func container(_ url: URL, _ type: String?) -> SourceStream.Container {
        switch type?.lowercased() {
        case .some(let t) where t.contains("hls") || t.contains("m3u8") || t.contains("mpegurl"): return .hls
        case .some(let t) where t.contains("mp4") || t.contains("m4v") || t.contains("mov"): return .file
        default: break
        }
        switch url.pathExtension.lowercased() {
        case "m3u8": return .hls
        case "mp4", "m4v", "mov": return .file
        default: return url.absoluteString.lowercased().contains(".m3u8") ? .hls : .unknown
        }
    }

    /// Ordinary request headers a media server may need. Sign-in material is
    /// never forwarded to the player.
    static func playbackHeaders(_ headers: [String: String]) -> [String: String] {
        let blocked: Set<String> = ["authorization", "cookie", "proxy-authorization", "host", "content-length", "connection", "range"]
        return headers.filter { !blocked.contains($0.key.lowercased()) && !$0.value.contains("\n") && !$0.value.contains("\r") }
    }

    private static func subtitles(_ value: JSONValue?, headers: [String: String]) -> [SourceSubtitle] {
        guard let value else { return [] }
        let list = value.array ?? [value]
        var seen = Set<URL>()
        return list.compactMap { entry -> SourceSubtitle? in
            if let url = mediaURL(entry.text) { return SourceSubtitle(url: url, label: "Subtitles", headers: playbackHeaders(headers)) }
            guard let url = mediaURL(entry.text("url", "file", "src", "href")) else { return nil }
            if let kind = entry.text("kind")?.lowercased(), !["subtitles", "captions", "subtitle"].contains(kind) { return nil }
            let language = entry.text("lang", "language", "srclang")
            return SourceSubtitle(url: url, label: entry.text("label", "name", "title") ?? language ?? "Subtitles", language: language,
                                  headers: playbackHeaders(headers.merging(entry["headers"]?.stringMap() ?? [:]) { $1 }))
        }.filter { seen.insert($0.url).inserted }
    }

    private static func span(_ value: JSONValue?) -> TimeSpan? {
        guard let start = value?["start"]?.number, let end = value?["end"]?.number, end > start, start >= 0 else { return nil }
        return TimeSpan(start: start, end: end)
    }
}
