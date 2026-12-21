import AVFoundation
import LibraryCore
import MediaCore
import Observation
import UIKit

/// Saves episodes for offline viewing. HLS goes through Apple's asset
/// downloader and plain files through a background session, so both continue
/// while the app is closed.
@MainActor @Observable
final class DownloadManager {
    private(set) var queue = DownloadQueue()
    private(set) var usedBytes: Int64 = 0

    @ObservationIgnored var resolve: (@MainActor (DownloadRecord, _ refresh: Bool) async throws -> ResolvedEpisode)?
    @ObservationIgnored private let store: LibraryStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let folder: URL
    @ObservationIgnored private var relay: TransferRelay!
    @ObservationIgnored private var assetSession: AVAssetDownloadURLSession!
    @ObservationIgnored private var fileSession: URLSession!
    @ObservationIgnored private var tasks: [String: URLSessionTask] = [:]
    @ObservationIgnored private var preparing: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var retries: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var assetLocations: [String: URL] = [:]
    @ObservationIgnored private var progressTimer: Task<Void, Never>?
    @ObservationIgnored private var isRestored = false
    @ObservationIgnored var backgroundCompletions: [String: () -> Void] = [:]

    init(store: LibraryStore, settings: AppSettings, folder: URL, identifier: String) {
        self.store = store
        self.settings = settings
        self.folder = folder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var target = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? target.setResourceValues(values)

        relay = TransferRelay(folder: folder)
        relay.owner = self
        let assets = URLSessionConfiguration.background(withIdentifier: identifier + ".hls")
        assets.sessionSendsLaunchEvents = true
        assetSession = AVAssetDownloadURLSession(configuration: assets, assetDownloadDelegate: relay, delegateQueue: .main)
        let files = URLSessionConfiguration.background(withIdentifier: identifier + ".files")
        files.sessionSendsLaunchEvents = true
        files.isDiscretionary = false
        fileSession = URLSession(configuration: files, delegate: relay, delegateQueue: .main)
    }

    var records: [DownloadRecord] { queue.records }
    var finished: [DownloadRecord] { records.filter { $0.state == .finished } }
    var active: [DownloadRecord] { records.filter { $0.state != .finished } }

    func record(titleKey: String, episode: Double, audio: String? = nil) -> DownloadRecord? {
        records.first { $0.titleKey == titleKey && $0.episodeNumber == episode && (audio == nil || $0.audio == audio) }
    }

    /// Reattaches to transfers that kept running while the app was closed.
    func restore() async {
        let saved = (try? await store.all("download", as: DownloadRecord.self)) ?? []
        queue = DownloadQueue(records: saved.sorted { $0.createdAt < $1.createdAt })
        for task in await assetSession.allTasks + fileSession.allTasks {
            guard let id = task.taskDescription, let record = queue[id], record.state != .finished, task.state != .completed else {
                task.cancel()
                continue
            }
            tasks[id] = task
        }
        queue.reconcile(liveTransfers: Set(tasks.keys))
        isRestored = true
        refreshUsage()
        pump()
        watchProgress()
    }

    // MARK: Commands

    func add(_ records: [DownloadRecord]) {
        for record in records where queue.add(record) { save(record.id) }
        pump()
    }

    func pause(_ id: String) {
        guard let record = queue[id], record.state.isPending else { return }
        retries.removeValue(forKey: id)?.cancel()
        preparing.removeValue(forKey: id)?.cancel()
        tasks[id]?.suspend()
        update(id) { $0.state = .paused }
        pump()
    }

    func resume(_ id: String) {
        guard let record = queue[id], record.state == .paused || record.state == .failed else { return }
        update(id) {
            $0.error = nil
            $0.attempts = 0
            $0.state = .queued
        }
        if let task = tasks[id], task.state == .suspended, record.state == .paused {
            update(id) { $0.state = .downloading }
            task.resume()
            watchProgress()
        } else {
            tasks.removeValue(forKey: id)?.cancel()
        }
        pump()
    }

    /// Fills in an episode's name and picture once the catalogue has them.
    func describe(_ id: String, name: String?, image: String?) {
        guard let record = queue[id] else { return }
        update(id) {
            if EpisodeInfo.realName(record.episodeName) == nil, let name { $0.episodeName = name }
            if record.episodeImage == nil, let image { $0.episodeImage = image }
        }
    }

    /// Done and waiting downloads together, by size where it is known.
    var overallProgress: Double? {
        let pending = active.filter { $0.state.isPending || $0.state == .paused }
        guard !pending.isEmpty else { return nil }
        return pending.reduce(0) { $0 + $1.progress } / Double(pending.count)
    }

    func pauseAll() { records.filter { $0.state.isPending }.forEach { pause($0.id) } }
    func resumeAll() { records.filter { $0.state == .paused || $0.state == .failed }.forEach { resume($0.id) } }

    /// Cancels an unfinished download or deletes a finished one.
    func remove(_ id: String) {
        guard let record = queue[id] else { return }
        retries.removeValue(forKey: id)?.cancel()
        preparing.removeValue(forKey: id)?.cancel()
        tasks.removeValue(forKey: id)?.cancel()
        let paths = [record.mediaPath].compactMap { $0 } + record.subtitles.map(\.path)
        let partial = assetLocations.removeValue(forKey: id)
        queue.remove(id)
        Task {
            try? await store.delete("download", id: id)
            await Task.detached {
                for path in paths { try? FileManager.default.removeItem(at: Self.absolute(path)) }
                if let partial { try? FileManager.default.removeItem(at: partial) }
                try? FileManager.default.removeItem(at: Self.resumeFile(id, in: self.folder))
            }.value
            refreshUsage()
        }
        pump()
    }

    func removeAll(titleKey: String? = nil) {
        records.filter { titleKey == nil || $0.titleKey == titleKey }.forEach { remove($0.id) }
    }

    /// The saved media for a finished download, if the file is still there.
    func localEpisode(_ record: DownloadRecord) -> ResolvedEpisode? {
        guard record.state == .finished, let path = record.mediaPath else { return nil }
        let url = Self.absolute(path)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let candidate = StreamCandidate(url: url, isHLS: record.isHLS, label: "Downloaded", sourceName: "Downloads")
        let subtitles = record.subtitles.map { ExternalSubtitle(url: Self.absolute($0.path), label: $0.label, language: $0.language) }
            .filter { FileManager.default.fileExists(atPath: $0.url.path) }
        return ResolvedEpisode(candidates: [candidate], subtitles: subtitles, isOffline: true)
    }

    // MARK: Running

    private func pump() {
        guard isRestored else { return }
        for record in queue.ready where retries[record.id] == nil {
            update(record.id) { $0.state = .preparing; $0.error = nil }
            preparing[record.id] = Task { await start(record.id) }
        }
    }

    private func start(_ id: String) async {
        defer { preparing[id] = nil }
        guard let record = queue[id], let resolve else { return }
        do {
            let resumeFile = Self.resumeFile(id, in: folder)
            if let data = try? Data(contentsOf: resumeFile) {
                try? FileManager.default.removeItem(at: resumeFile)
                if record.attempts < 2 {
                    begin(fileSession.downloadTask(withResumeData: data), id)
                    return
                }
            }
            let episode = try await resolve(record, record.attempts > 0)
            try Task.checkCancellation()
            if episode.isLive { throw DownloadProblem.live }
            let ordered = StreamPlanner.order(episode.candidates, preference: record.quality)
            guard !ordered.isEmpty else { throw DownloadProblem.noStream }
            // Later attempts move on to the next stream.
            var candidate = ordered[record.attempts % ordered.count]
            if !candidate.isHLS { candidate.isHLS = await Self.isPlaylist(candidate) }
            let subtitles = await Self.save(episode.subtitles, for: id, in: folder)
            try Task.checkCancellation()
            update(id) {
                $0.isHLS = candidate.isHLS
                $0.subtitles = subtitles
            }
            if candidate.isHLS { begin(try await assetTask(candidate, record), id) } else {
                var request = URLRequest(url: candidate.url)
                candidate.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
                request.allowsCellularAccess = !settings.downloadsOnWiFiOnly
                begin(fileSession.downloadTask(with: request), id)
            }
        } catch {
            if error is CancellationError || Task.isCancelled { return }
            fail(id, error)
        }
    }

    private func assetTask(_ candidate: StreamCandidate, _ record: DownloadRecord) async throws -> URLSessionTask {
        var options: [String: Any] = [AVURLAssetAllowsCellularAccessKey: !settings.downloadsOnWiFiOnly]
        if !candidate.headers.isEmpty { options["AVURLAssetHTTPHeaderFieldsKey"] = candidate.headers }
        let asset = AVURLAsset(url: candidate.url, options: options)
        let (hasProtection, selection) = try await asset.load(.hasProtectedContent, .preferredMediaSelection)
        if hasProtection { throw DownloadProblem.protected }

        let configuration = AVAssetDownloadConfiguration(asset: asset, title: "\(record.titleName) – \(record.episodeName ?? "Episode \(record.episodeNumber)")")
        if let height = record.quality.maxHeight {
            configuration.primaryContentConfiguration.variantQualifiers = [
                AVAssetVariantQualifier(predicate: AVAssetVariantQualifier.predicate(forPresentationHeight: Double(height) + 2, operatorType: .lessThanOrEqualTo))
            ]
        }
        // Keep the preferred audio and every subtitle language.
        var selections: [AVMediaSelection] = []
        let base = selection.mutableCopy() as! AVMutableMediaSelection
        if let audio = try? await asset.loadMediaSelectionGroup(for: .audible), let wanted = settings.audioLanguage?.prefix(2).lowercased(),
           let option = audio.options.first(where: { $0.extendedLanguageTag?.lowercased().hasPrefix(wanted) == true }) {
            base.select(option, in: audio)
        }
        if let text = try? await asset.loadMediaSelectionGroup(for: .legible) {
            for option in text.options.prefix(12) {
                let copy = base.mutableCopy() as! AVMutableMediaSelection
                copy.select(option, in: text)
                selections.append(copy)
            }
        }
        configuration.primaryContentConfiguration.mediaSelections = selections.isEmpty ? [base] : selections
        return assetSession.makeAssetDownloadTask(downloadConfiguration: configuration)
    }

    private func begin(_ task: URLSessionTask, _ id: String) {
        guard queue[id]?.state == .preparing else {
            task.cancel()
            return
        }
        task.taskDescription = id
        tasks[id] = task
        update(id) { $0.state = .downloading }
        task.resume()
        watchProgress()
    }

    private func watchProgress() {
        guard progressTimer == nil else { return }
        progressTimer = Task {
            while !Task.isCancelled, records.contains(where: { $0.state == .downloading }) {
                for (id, task) in tasks where queue[id]?.state == .downloading {
                    let fraction = task.progress.fractionCompleted, received = task.countOfBytesReceived, expected = task.countOfBytesExpectedToReceive
                    queue.update(id) {
                        if fraction.isFinite { $0.progress = min(1, max($0.progress, fraction)) }
                        $0.receivedBytes = max($0.receivedBytes, received)
                        if expected > 0 { $0.expectedBytes = expected }
                        else if fraction > 0.03, received > 0 { $0.expectedBytes = Int64(Double(received) / fraction) }
                    }
                }
                try? await Task.sleep(nanoseconds: 700_000_000)
            }
            progressTimer = nil
        }
    }

    private func update(_ id: String, _ change: (inout DownloadRecord) -> Void) {
        queue.update(id, change)
        save(id)
    }

    private func save(_ id: String) {
        guard let record = queue[id] else { return }
        Task { try? await store.put("download", id: id, record) }
    }

    private func fail(_ id: String, _ error: Error) {
        tasks[id] = nil
        #if DEBUG
        print("DL: \(id) \(error as NSError)")
        #endif
        let problem = error as? DownloadProblem
        let message = problem?.errorDescription ?? PlaybackProblem.message(for: error)
        let delay = queue.fail(id, message: message, retryable: problem?.isFinal != true)
        save(id)
        if let delay {
            retries[id] = Task {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                retries[id] = nil
                pump()
            }
        }
        pump()
    }

    // MARK: Results from the system

    fileprivate func fileSaved(_ id: String, at url: URL) { complete(id, url) }
    fileprivate func assetWillSave(_ id: String, at url: URL) { assetLocations[id] = url }

    fileprivate func finished(_ id: String, _ error: Error?, resumeData: Data?) {
        guard let record = queue[id] else { return }
        if let error {
            if record.state == .finished || (error as? URLError)?.code == .cancelled && record.state != .downloading { return }
            if let resumeData { try? resumeData.write(to: Self.resumeFile(id, in: folder)) }
            // A partial HLS package can't be continued by a new task.
            if let partial = assetLocations.removeValue(forKey: id) { try? FileManager.default.removeItem(at: partial) }
            fail(id, error)
        } else if record.isHLS, let url = assetLocations.removeValue(forKey: id) {
            complete(id, url)
        }
    }

    fileprivate func rejected(_ id: String, _ message: DownloadProblem) { fail(id, message) }

    private func complete(_ id: String, _ url: URL) {
        tasks[id] = nil
        let size = Self.size(of: url)
        update(id) {
            $0.state = .finished
            $0.progress = 1
            $0.mediaPath = Self.relative(url)
            $0.receivedBytes = size
            $0.expectedBytes = size
            $0.error = nil
            $0.finishedAt = Date()
        }
        refreshUsage()
        pump()
    }

    fileprivate func sessionDrained(_ identifier: String?) {
        guard let identifier else { return }
        backgroundCompletions.removeValue(forKey: identifier)?()
    }

    // MARK: Files

    private func refreshUsage() { usedBytes = finished.reduce(0) { $0 + $1.receivedBytes } }

    static var freeBytes: Int64 {
        let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    nonisolated static func relative(_ url: URL) -> String {
        let home = URL(fileURLWithPath: NSHomeDirectory()).resolvingSymlinksInPath().path
        let path = url.resolvingSymlinksInPath().path
        return path.hasPrefix(home) ? String(path.dropFirst(home.count + 1)) : path
    }

    nonisolated static func absolute(_ path: String) -> URL {
        path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(path)
    }

    nonisolated static func fileName(_ id: String) -> String {
        String(id.map { $0.isLetter || $0.isNumber || $0 == "-" ? $0 : "_" }.suffix(80)) + "-" + String(id.utf8.reduce(UInt64(5381)) { $0 &* 33 ^ UInt64($1) }, radix: 36)
    }

    nonisolated private static func resumeFile(_ id: String, in folder: URL) -> URL { folder.appendingPathComponent(fileName(id) + ".resume") }

    nonisolated static func size(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isDirectoryKey]
        if (try? url.resourceValues(forKeys: keys))?.isDirectory != true { return Int64((try? url.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0) }
        var total: Int64 = 0
        let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys))
        while let file = files?.nextObject() as? URL { total += Int64((try? file.resourceValues(forKeys: keys))?.totalFileAllocatedSize ?? 0) }
        return total
    }

    /// Some addresses don't say what they are; a playlist starts with #EXTM3U.
    private static func isPlaylist(_ candidate: StreamCandidate) async -> Bool {
        guard !["mp4", "m4v", "mov"].contains(candidate.url.pathExtension.lowercased()) else { return false }
        var request = URLRequest(url: candidate.url, timeoutInterval: 15)
        candidate.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        guard let (bytes, _) = try? await URLSession.shared.bytes(for: request) else { return false }
        defer { bytes.task.cancel() }
        var start: [UInt8] = []
        do {
            for try await byte in bytes {
                start.append(byte)
                if start.count == 16 { break }
            }
        } catch { return false }
        return String(decoding: start, as: UTF8.self).contains("#EXTM3U")
    }

    private static func save(_ subtitles: [ExternalSubtitle], for id: String, in folder: URL) async -> [DownloadRecord.SavedSubtitle] {
        var saved: [DownloadRecord.SavedSubtitle] = []
        for (index, subtitle) in subtitles.prefix(12).enumerated() {
            var request = URLRequest(url: subtitle.url, timeoutInterval: 15)
            subtitle.headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
            guard let (data, _) = try? await URLSession.shared.data(for: request), SubtitleTrack(data: data) != nil else { continue }
            let file = folder.appendingPathComponent("\(fileName(id))-\(index).sub")
            if (try? data.write(to: file)) != nil { saved.append(.init(path: relative(file), label: subtitle.label, language: subtitle.language)) }
        }
        return saved
    }
}

enum DownloadProblem: LocalizedError {
    case live, protected, noStream, notVideo, http(Int)

    var errorDescription: String? {
        switch self {
        case .live: return "Live channels can't be downloaded."
        case .protected: return "This stream is copy-protected and can't be saved."
        case .noStream: return "The source has no stream to download."
        case .notVideo: return "The server sent something that isn't a video."
        case .http(let code): return "The video server answered with HTTP \(code)."
        }
    }

    var isFinal: Bool {
        switch self {
        case .live, .protected: return true
        default: return false
        }
    }
}

/// Receives session callbacks (always on the main queue) for the manager.
private final class TransferRelay: NSObject, AVAssetDownloadDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    weak var owner: DownloadManager?
    let folder: URL
    init(folder: URL) { self.folder = folder }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = downloadTask.taskDescription else { return }
        let response = downloadTask.response as? HTTPURLResponse
        let status = response?.statusCode ?? 200
        let type = response?.mimeType?.lowercased() ?? ""
        MainActor.assumeIsolated {
            guard (200..<300).contains(status) else { owner?.rejected(id, .http(status)); return }
            let size = DownloadManager.size(of: location)
            guard !type.hasPrefix("text/"), !type.contains("json"), size > 10_000 else { owner?.rejected(id, .notVideo); return }
            let known = ["mp4", "m4v", "mov"]
            let suffix = downloadTask.originalRequest?.url?.pathExtension.lowercased() ?? ""
            let target = folder.appendingPathComponent(DownloadManager.fileName(id) + "." + (known.contains(suffix) ? suffix : "mp4"))
            try? FileManager.default.removeItem(at: target)
            do {
                try FileManager.default.moveItem(at: location, to: target)
                owner?.fileSaved(id, at: target)
            } catch { owner?.rejected(id, .notVideo) }
        }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = assetDownloadTask.taskDescription else { return }
        MainActor.assumeIsolated { owner?.assetWillSave(id, at: location) }
    }

    func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, willDownloadTo location: URL) {
        guard let id = assetDownloadTask.taskDescription else { return }
        MainActor.assumeIsolated { owner?.assetWillSave(id, at: location) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription else { return }
        let resume = (error as NSError?)?.userInfo[NSURLSessionDownloadTaskResumeData] as? Data
        MainActor.assumeIsolated { owner?.finished(id, error, resumeData: resume) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let identifier = session.configuration.identifier
        MainActor.assumeIsolated { owner?.sessionDrained(identifier) }
    }
}
