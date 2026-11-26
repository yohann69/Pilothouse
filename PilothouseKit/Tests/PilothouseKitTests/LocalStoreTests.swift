import Foundation
import Testing
@testable import PilothouseKit

@Suite("LocalStore")
struct LocalStoreTests {
    struct Item: Codable, Equatable { var name: String; var n: Int }

    @Test func cacheRoundTrip() throws {
        let s = try LocalStore(url: nil)
        let svc = UUID()
        #expect(s.load([Item].self, service: svc, key: "movies") == nil)
        s.save([Item(name: "a", n: 1), Item(name: "b", n: 2)], service: svc, key: "movies")
        let back = try #require(s.load([Item].self, service: svc, key: "movies"))
        #expect(back.value == [Item(name: "a", n: 1), Item(name: "b", n: 2)])
        #expect(s.cacheSize() > 0)
        s.purge(service: svc)
        #expect(s.load([Item].self, service: svc, key: "movies") == nil)
    }

    @Test func pendingQueue() throws {
        let s = try LocalStore(url: nil)
        let svc = UUID()
        s.enqueue(service: svc, kind: "markWatched", payload: Data("42".utf8))
        var list = s.pending()
        #expect(list.count == 1 && list[0].kind == "markWatched")
        s.failed(list[0].id)
        #expect(s.pending()[0].attempts == 1)
        s.complete(list[0].id)
        list = s.pending()
        #expect(list.isEmpty)
    }

    @Test func persistsOnDisk() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "pilothouse-test-\(UUID()).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let svc = UUID()
        do { let s = try LocalStore(url: url); s.save(Item(name: "x", n: 9), service: svc, key: "k"); s.setPreference(["fr", "en"], for: "lang") }
        let s2 = try LocalStore(url: url)
        #expect(s2.load(Item.self, service: svc, key: "k")?.value == Item(name: "x", n: 9))
        #expect(s2.preference([String].self, for: "lang") == ["fr", "en"])
    }
}
