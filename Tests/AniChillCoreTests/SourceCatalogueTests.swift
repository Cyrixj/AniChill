import XCTest
import Foundation
@testable import AniChillCore
final class SourceCatalogueTests: XCTestCase {
    func testCategoriesAndLanguageSearch() throws {
        let data = Data("""
        {"name":"Test","modules":[
          {"moduleId":"a","name":"Anime","contentType":"video","presentation":{"category":"Anime","recommended":true,"language":"German"}},
          {"moduleId":"b","name":"Cinema","contentType":"video","presentation":{"category":"Movies","recommended":false}},
          {"moduleId":"c","name":"Comics","contentType":"image","presentation":{"category":"Manga","recommended":true}}
        ]}
        """.utf8)
        let modules = try RepositoryParser.decode(data).modules
        XCTAssertEqual(SourceCatalogue.filter(modules, kind:.recommended, category:nil, query:"").map(\.id), ["a"])
        XCTAssertEqual(SourceCatalogue.filter(modules, kind:.videos, category:nil, query:"german").map(\.id), ["a"])
        XCTAssertEqual(SourceCatalogue.categories(modules, kind:.videos), ["Anime","Movies"])
        XCTAssertEqual(SourceCatalogue.filter(modules, kind:.all, category:"Manga", query:"").map(\.id), ["c"])
        XCTAssertEqual(try RepositoryParser.indexURL("https://github.com/kas021/Synthetiq-Modules").absoluteString, BuiltInRepositories.synthetiq)
    }
}
