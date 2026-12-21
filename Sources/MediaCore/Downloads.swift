import Foundation

public struct DownloadRecord: Codable, Hashable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case queued, preparing, downloading, paused, failed, finished
        public var isActive: Bool { self == .preparing || self == .downloading }
        public var isPending: Bool { self == .queued || isActive }
    }

    public var id: String
    public var titleKey: String
    public var titleName: String
    public var poster: String?
    public var episodeNumber: Double
    public var episodeName: String?
    /// Missing in records saved before 1.3.0.
    public var episodeImage: String?
    public var moduleId: String
    public var sourceName: String
    public var itemRef: String
    public var episodeRef: String
    public var audio: String
    public var quality: QualityPreference
    public var state: State
    public var progress: Double
    public var receivedBytes: Int64
    public var expectedBytes: Int64?
    /// Relative to the app's home folder, because that folder moves on updates.
    public var mediaPath: String?
    public var isHLS: Bool
    public var subtitles: [SavedSubtitle]
    public var attempts: Int
    public var error: String?
    public var createdAt: Date
    public var finishedAt: Date?

    public struct SavedSubtitle: Codable, Hashable, Sendable {
        public var path: String
        public var label: String
        public var language: String?
        public init(path: String, label: String, language: String?) {
            self.path = path
            self.label = label
            self.language = language
        }
    }

    public init(titleKey: String, titleName: String, poster: String?, episodeNumber: Double, episodeName: String?, moduleId: String,
                sourceName: String, itemRef: String, episodeRef: String, audio: String, quality: QualityPreference, episodeImage: String? = nil, createdAt: Date = Date()) {
        id = Self.identifier(titleKey: titleKey, episode: episodeNumber, audio: audio)
        self.titleKey = titleKey
        self.titleName = titleName
        self.poster = poster
        self.episodeNumber = episodeNumber
        self.episodeName = episodeName
        self.episodeImage = episodeImage
        self.moduleId = moduleId
        self.sourceName = sourceName
        self.itemRef = itemRef
        self.episodeRef = episodeRef
        self.audio = audio
        self.quality = quality
        state = .queued
        progress = 0
        receivedBytes = 0
        isHLS = false
        subtitles = []
        attempts = 0
        self.createdAt = createdAt
    }

    public static func identifier(titleKey: String, episode: Double, audio: String) -> String {
        "\(titleKey)#\(episode)#\(audio)"
    }
}

/// The queue's rules, separate from the transfer code so they can be tested.
public struct DownloadQueue: Equatable, Sendable {
    public private(set) var records: [DownloadRecord]
    public var limit: Int
    public static let maxAttempts = 4

    public init(records: [DownloadRecord] = [], limit: Int = 2) {
        self.records = records
        self.limit = limit
    }

    public subscript(_ id: String) -> DownloadRecord? { records.first { $0.id == id } }

    /// Adds a record unless that episode is already queued or saved.
    @discardableResult
    public mutating func add(_ record: DownloadRecord) -> Bool {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            guard records[index].state == .failed else { return false }
            records[index] = record
            return true
        }
        records.append(record)
        return true
    }

    public mutating func update(_ id: String, _ change: (inout DownloadRecord) -> Void) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        change(&records[index])
    }

    public mutating func remove(_ id: String) { records.removeAll { $0.id == id } }

    /// Records that may start now, oldest first.
    public var ready: [DownloadRecord] {
        let free = limit - records.filter(\.state.isActive).count
        guard free > 0 else { return [] }
        return Array(records.filter { $0.state == .queued }.prefix(free))
    }

    /// Applies a failure. Returns the delay before an automatic retry, or nil
    /// when the user has to decide.
    public mutating func fail(_ id: String, message: String, retryable: Bool) -> TimeInterval? {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        records[index].attempts += 1
        records[index].error = message
        guard retryable, records[index].attempts < Self.maxAttempts else {
            records[index].state = .failed
            return nil
        }
        records[index].state = .queued
        return pow(3, Double(records[index].attempts))
    }

    /// After a launch, work with no surviving system transfer goes back in line.
    public mutating func reconcile(liveTransfers: Set<String>) {
        for index in records.indices where records[index].state.isActive && !liveTransfers.contains(records[index].id) {
            records[index].state = .queued
        }
    }

    public var remainingBytes: Int64? {
        let active = records.filter { $0.state.isPending || $0.state == .paused }
        let known = active.compactMap { record in record.expectedBytes.map { max(0, $0 - record.receivedBytes) } }
        return known.isEmpty ? nil : known.reduce(0, +)
    }
}
