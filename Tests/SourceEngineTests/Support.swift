import Foundation
import ZIPFoundation
@testable import SourceEngine

/// Answers module requests from memory.
final class StubTransport: ModuleTransport, @unchecked Sendable {
    typealias Handler = @Sendable (ModuleHTTPRequest) async throws -> ModuleHTTPResponse
    private let handler: Handler
    private let lock = NSLock()
    private var log: [ModuleHTTPRequest] = []
    private var active = 0
    private(set) var peak = 0
    var requests: [ModuleHTTPRequest] { lock.withLock { log } }

    init(_ handler: @escaping Handler) { self.handler = handler }

    static func json(_ text: String) -> StubTransport {
        StubTransport { ModuleHTTPResponse(status: 200, headers: ["content-type": "application/json"], body: Data(text.utf8), finalURL: $0.url) }
    }

    func send(_ request: ModuleHTTPRequest) async throws -> ModuleHTTPResponse {
        try request.policy.check(request.url)
        lock.withLock { log.append(request); active += 1; peak = max(peak, active) }
        defer { lock.withLock { active -= 1 } }
        return try await handler(request)
    }
}

enum Fixture {
    static func manifest(id: String = "test-module", version: String = "1.0.0", extra: String = "", config: String = "") -> String {
        """
        {"id":"\(id)","name":"Test","contentType":"video","contractVersion":4,"moduleVersion":"\(version)"\(extra),
         "config":{"baseUrl":"https://site.example.com","runtime":{"mode":"local","entry":"index.js"}\(config)}}
        """
    }

    static func zip(_ files: [String: String]) throws -> Data {
        let archive = try Archive(accessMode: .create)
        for (path, text) in files.sorted(by: { $0.key < $1.key }) {
            let data = Data(text.utf8)
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count)) { position, size in
                data.subdata(in: Int(position)..<Int(position) + size)
            }
        }
        return archive.data!
    }

    static func package(_ script: String, manifest: String = Fixture.manifest()) throws -> ModulePackage {
        try ModulePackage(data: zip(["module/module.json": manifest, "module/index.js": script]))
    }

    static func client(_ script: String, manifest: String = Fixture.manifest(), transport: ModuleTransport = StubTransport.json("{}")) throws -> SourceClient {
        let package = try package(script, manifest: manifest)
        return try SourceClient(package: package, approval: ModuleApproval(moduleId: package.manifest.id, sha256: package.sha256, permissions: ModulePermissions(package: package)), transport: transport)
    }
}
