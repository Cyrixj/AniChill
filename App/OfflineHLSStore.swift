import Foundation
import AVFoundation
import SwiftUI
import UIKit

struct HLSRecord: Codable {
    var relativePath: String?
    var finished = false
    var failure: String?
    var taskID: Int?
}

/// AVFoundation manages the asset and its location. Never move the downloaded package.
@MainActor
final class OfflineHLSStore: NSObject, ObservableObject, AVAssetDownloadDelegate {
    static let shared = OfflineHLSStore()
    static let sessionID = "com.anichill.player.hls-downloads"
    @Published private(set) var records: [UUID: HLSRecord] = [:]
    @Published private(set) var fractions: [UUID: Double] = [:]
    private var tasks: [UUID: AVAssetDownloadTask] = [:]
    private var completions: [() -> Void] = []
    private let defaults = UserDefaults.standard
    private lazy var session: AVAssetDownloadURLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        return AVAssetDownloadURLSession(configuration: config, assetDownloadDelegate: self, delegateQueue: .main)
    }()

    override private init() {
        super.init()
        if let data = defaults.data(forKey: "offlineHLSRecords"), let value = try? JSONDecoder().decode([UUID:HLSRecord].self, from: data) { records = value }
    }
    func restore() async {
        let all = await session.allTasks
        for case let task as AVAssetDownloadTask in all {
            if let id = task.taskDescription.flatMap(UUID.init(uuidString:)) {
                tasks[id] = task
                fractions[id] = max(0, task.progress.fractionCompleted)
                if records[id] == nil { records[id] = HLSRecord(taskID: task.taskIdentifier) }
            }
        }
        for id in Array(records.keys) where tasks[id] == nil {
            guard var record = records[id] else { continue }
            if record.finished && offlineURL(id) == nil {
                record.finished = false
                record.failure = "Offline copy is missing. Download again."
                records[id] = record
            } else if !record.finished, record.failure == nil {
                record.failure = "Download interrupted. Retry from Library."; records[id] = record
            }
        }
        persist()
    }
    private func persist() {
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: "offlineHLSRecords") }
    }
    private func relative(_ url: URL) -> String? {
        let home = URL(fileURLWithPath: NSHomeDirectory()).standardizedFileURL.path + "/"
        let path = url.standardizedFileURL.path
        guard url.isFileURL, path.hasPrefix(home) else { return nil }
        return String(path.dropFirst(home.count))
    }
    private func file(_ path: String?) -> URL? {
        guard let path, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(path)
    }
    func offlineURL(_ id: UUID) -> URL? {
        guard let entry = records[id], entry.finished, entry.failure == nil,
              let url = file(entry.relativePath), FileManager.default.fileExists(atPath: url.path) else { return nil }
        return url
    }
    func isDownloading(_ id: UUID) -> Bool { tasks[id] != nil || (records[id].map { !$0.finished && $0.failure == nil } ?? false) }
    func start(_ item: MediaItem) {
        guard !isDownloading(item.id), offlineURL(item.id) == nil else { return }
        guard item.url.scheme == "https", item.url.pathExtension.lowercased() == "m3u8" else { return }
        let asset = AVURLAsset(url: item.url)
        guard let task = session.makeAssetDownloadTask(asset: asset, assetTitle: item.title, assetArtworkData: nil, options: nil) else {
            records[item.id] = HLSRecord(failure: "Could not create offline HLS download."); persist(); return
        }
        task.taskDescription = item.id.uuidString
        records[item.id] = HLSRecord(taskID: task.taskIdentifier)
        tasks[item.id] = task; fractions[item.id] = 0; persist()
        task.resume()
    }
    func cancelOrDelete(_ id: UUID) {
        tasks.removeValue(forKey: id)?.cancel()
        if let url = file(records[id]?.relativePath), FileManager.default.fileExists(atPath: url.path) { try? FileManager.default.removeItem(at: url) }
        records.removeValue(forKey: id); fractions.removeValue(forKey: id); persist()
    }
    func backgroundCompletion(_ handler: @escaping () -> Void) { completions.append(handler); _ = session }
    private func saveLocation(_ id: UUID, _ location: URL, taskID: Int) {
        guard var record = records[id], record.taskID == taskID, let relativePath = relative(location) else { return }
        record.relativePath = relativePath
        records[id] = record; persist()
    }

    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didFinishDownloadingTo location: URL) {
        guard let id = assetDownloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        let taskID = assetDownloadTask.taskIdentifier
        DispatchQueue.main.async { self.saveLocation(id, location, taskID: taskID) }
    }
    nonisolated func urlSession(_ session: URLSession, assetDownloadTask: AVAssetDownloadTask, didLoad timeRange: CMTimeRange, totalTimeRangesLoaded loadedTimeRanges: [NSValue], timeRangeExpectedToLoad: CMTimeRange) {
        guard let id = assetDownloadTask.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        let expected = timeRangeExpectedToLoad.duration.seconds
        let loaded = loadedTimeRanges.reduce(0.0) { $0 + $1.timeRangeValue.duration.seconds }
        guard expected.isFinite, expected > 0, loaded.isFinite else { return }
        let taskID = assetDownloadTask.taskIdentifier
        DispatchQueue.main.async { if self.records[id]?.taskID == taskID { self.fractions[id] = min(1,max(0,loaded/expected)) } }
    }
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        let failure = error.map { "HLS download failed (\(($0 as NSError).code)). Retry from Library." }
        let taskID = task.taskIdentifier
        DispatchQueue.main.async {
            guard self.records[id]?.taskID == taskID else { return }
            self.tasks.removeValue(forKey: id)
            self.fractions.removeValue(forKey: id)
            guard var record = self.records[id] else { return }
            record.finished = failure == nil && record.relativePath != nil && self.file(record.relativePath).map { FileManager.default.fileExists(atPath: $0.path) } == true
            record.failure = failure ?? (record.finished ? nil : "Download location unavailable.")
            self.records[id] = record; self.persist()
        }
    }
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        DispatchQueue.main.async {
            let handlers = self.completions
            self.completions.removeAll()
            handlers.forEach { $0() }
        }
    }
}

final class AniChillDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        if identifier == OfflineHLSStore.sessionID { OfflineHLSStore.shared.backgroundCompletion(completionHandler) }
        else { completionHandler() }
    }
}
