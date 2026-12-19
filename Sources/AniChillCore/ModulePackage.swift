import Foundation
import ZIPFoundation

public enum ModulePackageError: LocalizedError {
    case tooLarge, invalidArchive, unsafePath, unexpectedEntry, invalidManifest, invalidScript, invalidIdentity, missingDigest, invalidDownload
    public var errorDescription: String? {
        switch self {
        case .tooLarge: return "Module package exceeds its size limit."
        case .invalidArchive: return "The module ZIP is invalid or damaged."
        case .unsafePath: return "The module contains an unsafe archive path."
        case .unexpectedEntry: return "The module contains an unsupported archive entry."
        case .invalidManifest: return "The module needs exactly one module.json at the ZIP root or in a single top-level folder."
        case .invalidScript: return "The declared JavaScript entry is missing or invalid."
        case .invalidIdentity: return "The package identity or version does not match its repository entry."
        case .missingDigest: return "This repository entry has no SHA-256 digest."
        case .invalidDownload: return "The package download did not return a valid HTTPS response."
        }
    }
}

public struct InspectedModulePackage: Sendable {
    public let manifest: ModuleManifest
    public let digest: String
    public let script: String
    public let files: [String]
}

/// Reads only JSON and JS files into bounded memory. No archive entry is written to disk.
public enum ModulePackageInspector {
    public static let maxArchiveBytes = 12 * 1024 * 1024
    public static let maxReviewBytes = 512 * 1024
    private static let maxExpandedBytes = 16 * 1024 * 1024
    private static let maxEntryBytes = 4 * 1024 * 1024
    private static let maxEntries = 64

    public static func inspect(_ data: Data, expected: ModuleInfo? = nil) throws -> InspectedModulePackage {
        guard data.count <= maxArchiveBytes else { throw ModulePackageError.tooLarge }
        if let expected {
            guard let hash = expected.sha256 else { throw ModulePackageError.missingDigest }
            try PackageIntegrity.verifyHash(data, expected: hash)
        }
        guard let archive = try? Archive(data: data, accessMode: .read) else { throw ModulePackageError.invalidArchive }
        var files: [String: Data] = [:]
        var seen = Set<String>()
        var roots = Set<String>()
        var count = 0
        var declaredTotal: UInt64 = 0
        var expandedTotal = 0
        for entry in archive {
            count += 1
            guard count <= maxEntries else { throw ModulePackageError.tooLarge }
            let path = entry.path
            let components = try safeComponents(path, directory: entry.type == .directory)
            guard let first = components.first else { throw ModulePackageError.unsafePath }
            roots.insert(first)
            let normalized = components.joined(separator: "/")
            guard seen.insert(normalized.lowercased()).inserted else { throw ModulePackageError.unsafePath }
            if entry.type == .directory { continue }
            guard entry.type == .file else { throw ModulePackageError.unexpectedEntry }
            guard normalized.hasSuffix(".json") || normalized.hasSuffix(".js") else { throw ModulePackageError.unexpectedEntry }
            let declared = UInt64(entry.uncompressedSize)
            guard declared <= UInt64(maxEntryBytes), declaredTotal <= UInt64(maxExpandedBytes) - declared else { throw ModulePackageError.tooLarge }
            declaredTotal += declared
            var bytes = Data()
            let crc = try archive.extract(entry, consumer: { chunk in
                guard bytes.count <= maxEntryBytes - chunk.count, expandedTotal <= maxExpandedBytes - chunk.count else { throw ModulePackageError.tooLarge }
                bytes.append(chunk)
                expandedTotal += chunk.count
            })
            guard crc == entry.checksum, UInt64(bytes.count) == declared else { throw ModulePackageError.invalidArchive }
            files[normalized] = bytes
        }
        guard !roots.isEmpty else { throw ModulePackageError.invalidArchive }
        let manifests = files.keys.filter { $0.hasSuffix(".json") }
        guard manifests.count == 1, let manifestPath = manifests.first,
              let manifestData = files[manifestPath] else { throw ModulePackageError.invalidManifest }
        // Both layouts are supported: module.json at ZIP root, or one enclosing directory.
        // The latter must still have exactly one root; mixed/wrapped layouts are rejected.
        let prefix: String
        if manifestPath == "module.json" {
            prefix = ""
        } else {
            let components = manifestPath.split(separator: "/")
            guard components.count == 2, roots.count == 1, let root = roots.first else { throw ModulePackageError.invalidManifest }
            prefix = root + "/"
        }
        let manifest = try ModuleManifest.decode(manifestData)
        if let expected {
            if let moduleId = expected.moduleId ?? expected.legacyId, moduleId != manifest.id { throw ModulePackageError.invalidIdentity }
            if let version = expected.version, version != manifest.moduleVersion { throw ModulePackageError.invalidIdentity }
            if let family = expected.moduleFamilyId, family != manifest.moduleFamilyId { throw ModulePackageError.invalidIdentity }
            if let identity = expected.moduleIdentity, identity != manifest.moduleIdentity { throw ModulePackageError.invalidIdentity }
            if let number = expected.moduleIdentityNumber, number != manifest.moduleIdentityNumber { throw ModulePackageError.invalidIdentity }
        }
        let entryPath = prefix + (try safeComponents(manifest.config.runtime.entry, directory: false)).joined(separator: "/")
        guard let scriptData = files[entryPath], let script = String(data: scriptData, encoding: .utf8),
              !script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw ModulePackageError.invalidScript }
        return InspectedModulePackage(manifest: manifest, digest: PackageIntegrity.sha256(data), script: script, files: files.keys.sorted())
    }

    private static func safeComponents(_ path: String, directory: Bool) throws -> [String] {
        guard !path.isEmpty, path.utf8.count <= 512, !path.hasPrefix("/"), !path.contains("\\"), !path.contains(":"), !path.contains("\0") else { throw ModulePackageError.unsafePath }
        let name = directory && path.hasSuffix("/") ? String(path.dropLast()) : path
        let parts = name.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else { throw ModulePackageError.unsafePath }
        return parts
    }
}

public enum ModulePackageDownload {
    public static func fetch(_ module: ModuleInfo) async throws -> Data {
        guard let digest = module.sha256 else { throw ModulePackageError.missingDigest }
        guard let link = module.packageUrl, let url = RepositoryParser.httpsURL(link) else { throw ModulePackageError.invalidDownload }
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 90
        let delegate = HTTPSRedirectDelegate()
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let (bytes, response) = try await session.bytes(from: url)
        guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode),
              let final = response.url, RepositoryParser.httpsURL(final.absoluteString) != nil else { throw ModulePackageError.invalidDownload }
        guard response.expectedContentLength <= Int64(ModulePackageInspector.maxArchiveBytes) else { throw ModulePackageError.tooLarge }
        var data = Data()
        for try await byte in bytes {
            guard data.count < ModulePackageInspector.maxArchiveBytes else { throw ModulePackageError.tooLarge }
            data.append(byte)
        }
        try PackageIntegrity.verifyHash(data, expected: digest)
        return data
    }
}

private final class HTTPSRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, RepositoryParser.httpsURL(url.absoluteString) != nil else {
            completionHandler(nil); return
        }
        completionHandler(request)
    }
}
