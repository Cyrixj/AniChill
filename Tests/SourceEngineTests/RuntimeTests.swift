import XCTest
@testable import SourceEngine

final class RuntimeTests: XCTestCase {
    func testFullContract() async throws {
        let transport = StubTransport.json(#"{"list":[{"id":7,"t":"Star Drifters"}]}"#)
        let client = try Fixture.client("""
        async function searchResults(q) {
          const r = await fetchv2('https://site.example.com/api?q=' + encodeURIComponent(q), {'X-Test': '1'}, 'GET', null, {timeoutMs: 5000});
          if (!r.ok) throw new Error('HTTP ' + r.status);
          return (await r.json()).list.map(x => ({id: String(x.id), href: '/t/' + x.id, title: x.t, image: 'https://i.example.com/a.jpg'}));
        }
        const extractDetails = async ref => JSON.stringify([{title: 'Star Drifters', description: 'Ref ' + ref, genres: ['Sci-Fi'], year: '2024-04-01'}]);
        module.exports = {
          extractEpisodes: ref => [{number: 2, href: ref + '/2', title: 'B', subAvailable: true, dubAvailable: true}, {number: 1, href: ref + '/1', title: 'A'}],
          extractStreamUrl: async (ref, lang) => ({
            url: 'https://cdn.example.com/' + lang + '/master.m3u8', streamType: 'hls', headers: {Referer: 'https://site.example.com/', Cookie: 'secret'},
            streams: ['1080p', 'https://cdn.example.com/1080.m3u8', '720p', 'https://cdn.example.com/720.m3u8'],
            subtitles: [{url: 'https://cdn.example.com/en.vtt', label: 'English', lang: 'en', kind: 'subtitles'}, {url: 'https://cdn.example.com/thumbs.vtt', kind: 'metadata'}],
            intro: {start: 60, end: 150}
          })
        };
        """, transport: transport)

        let results = try await client.search("star & drift")
        XCTAssertEqual(results.map(\.ref), ["/t/7"])
        XCTAssertEqual(transport.requests.first?.url.absoluteString, "https://site.example.com/api?q=star%20%26%20drift")
        XCTAssertEqual(transport.requests.first?.headers["x-test"], "1")

        let details = try await client.details("/t/7")
        XCTAssertEqual(details.item.summary, "Ref /t/7")
        XCTAssertEqual(details.item.year, 2024)

        let episodes = try await client.episodes("/t/7")
        XCTAssertEqual(episodes.map(\.number), [1, 2])
        XCTAssertEqual(episodes.map(\.hasDub), [false, true])

        let stream = try await client.stream("/t/7/2", audio: .dub)
        XCTAssertEqual(stream.options.map(\.url.lastPathComponent), ["master.m3u8", "1080.m3u8", "720.m3u8"])
        XCTAssertEqual(stream.options.map(\.height), [nil, 1080, 720])
        XCTAssertTrue(stream.options[0].url.path.contains("/dub/"))
        XCTAssertEqual(stream.options[0].headers, ["Referer": "https://site.example.com/"], "sign-in headers must not reach the player")
        XCTAssertEqual(stream.subtitles.map(\.label), ["English"])
        XCTAssertEqual(stream.intro, TimeSpan(start: 60, end: 150))
    }

    func testStreamShapes() throws {
        func read(_ json: String) throws -> SourceStream? { ResponseReader.stream(try JSONValue.parse(json)) }
        XCTAssertEqual(try read(#""https://a.example.com/x.mp4""#)?.options.first?.container, .file)
        XCTAssertEqual(try read(#"["480p","https://a.example.com/4.mp4","4K","https://a.example.com/8.mp4"]"#)?.options.map(\.height), [480, 2160])
        XCTAssertEqual(try read(#"{"qualities":{"720p":"https://a.example.com/7.m3u8"}}"#)?.options.first?.height, 720)
        XCTAssertEqual(try read(#"{"servers":[{"server":"One","quality":"1080p","url":"//a.example.com/s","type":"hls","headers":{"Origin":"https://o"}}]}"#)?.options.first,
                       .init(url: URL(string: "https://a.example.com/s")!, label: "1080p · One", container: .hls, headers: ["Origin": "https://o"]))
        XCTAssertEqual(try read(#"{"url":"https://a.example.com/x","subtitles":"https://a.example.com/x.srt"}"#)?.subtitles.count, 1)
        XCTAssertNil(try read(#"{"url":""}"#))
        XCTAssertNil(try read(#"{"url":"https://192.168.0.4/x.mp4"}"#), "home network addresses are refused")
        XCTAssertNil(try read("null"))
    }

    func testFailuresAreContained() async throws {
        let client = try Fixture.client("""
        async function searchResults(q) { if (q === 'wait') { await new Promise(() => {}); } throw new Error('Catalogue is empty'); }
        function extractEpisodes() { while (true) {} }
        """)
        do { _ = try await client.search("x"); XCTFail() } catch { XCTAssertEqual(error as? ModuleError, .script("Catalogue is empty")) }
        do { _ = try await client.details("x"); XCTFail() } catch { XCTAssertEqual(error as? ModuleError, .missingHandler("extractDetails")) }
        do { _ = try await client.runtime.call("searchResults", [.string("wait")], timeout: 0.3); XCTFail() } catch { XCTAssertEqual(error as? ModuleError, .timedOut) }
        // A script stuck in a loop still returns control to the app.
        do { _ = try await client.runtime.call("extractEpisodes", [], timeout: 0.3); XCTFail() } catch { XCTAssertEqual(error as? ModuleError, .timedOut) }
        XCTAssertThrowsError(try Fixture.client("syntax error here"))
    }

    func testCancellation() async throws {
        let client = try Fixture.client("async function searchResults() { await new Promise(() => {}); }")
        let task = Task { try await client.search("x") }
        try await Task.sleep(nanoseconds: 100_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testRequestRules() async throws {
        let transport = StubTransport { request in
            try await Task.sleep(nanoseconds: 60_000_000)
            return ModuleHTTPResponse(status: 200, body: Data("ok".utf8), finalURL: request.url)
        }
        let client = try Fixture.client("""
        async function searchResults() {
          const all = await Promise.all([1,2,3,4,5,6].map(n => fetchv2('http://site.example.com/' + n)));
          const blocked = await fetchv2('https://192.168.1.1/admin');
          let threw = false; try { await fetch('https://localhost/'); } catch (_) { threw = true; }
          return [{href: 'x', title: [all.every(r => r.ok), blocked.status, threw, typeof __nativeFetch, new URL('../b', 'https://a.example.com/x/y').href].join('|')}];
        }
        """, manifest: Fixture.manifest(config: #","caps":{"maxConcurrentRequests":2}"#), transport: transport)
        let title = try await client.search("").first?.title
        XCTAssertEqual(title, "true|0|true|undefined|https://a.example.com/b")
        XCTAssertEqual(transport.peak, 2)
        XCTAssertTrue(transport.requests.allSatisfy { $0.url.scheme == "https" }, "plain http is upgraded")
        XCTAssertTrue(client.runtime.traffic.contains { $0.host == "192.168.1.1" && $0.error != nil })
    }

    func testTimersAndDiscovery() async throws {
        let client = try Fixture.client("""
        globalThis.discoveryHome = async () => { await new Promise(r => setTimeout(r, 20)); return {sections: [{id: 'new', title: 'New', items: [{href: 'a', title: 'A'}]}, {title: 'Empty', items: []}]}; };
        globalThis.discoveryFeed = async (id, page) => ({items: [{href: id + page, title: 'P' + page}], page, hasMore: page < 2});
        """, manifest: Fixture.manifest(config: #","capabilities":{"discovery_v1":true}"#))
        let home = try await client.home()
        XCTAssertEqual(home.map(\.title), ["New"])
        let feed = try await client.feed("new", page: 1)
        XCTAssertEqual(feed.items.first?.ref, "new1")
        XCTAssertTrue(feed.hasMore)
    }

    func testUnapprovedPackageCannotRun() throws {
        let package = try Fixture.package("")
        let approval = ModuleApproval(moduleId: "test-module", sha256: "other", permissions: ModulePermissions(package: package))
        XCTAssertThrowsError(try SourceClient(package: package, approval: approval, transport: StubTransport.json("{}")))
    }
}
