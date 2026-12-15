import Foundation
import Testing
@testable import TATA

struct TATATests {
    @Test func swipeDeckMaintainsOrderAcrossDeletionAndUndo() {
        var deck = SwipeDeck<Int>()
        deck.reset(Array(0..<100_000))
        deck.move(to: 20_000)
        for _ in 0..<1_000 { deck.removeCurrent() }
        #expect(deck[deck.position] == 21_000)
        deck.restoreCurrent(20_999)
        #expect(deck[deck.position] == 20_999)
        deck.move(to: 19_999)
        #expect(deck[deck.position] == 19_999)
        deck.removeAll { $0 == 0 || $0 == 19_999 || $0 == 21_000 }
        #expect(deck.position == 19_998)
        #expect(deck[deck.position] == 20_999)
        deck.move(to: deck.count)
        #expect(deck.last == 99_999)
        deck.restoreCurrent(100_000)
        #expect(deck[deck.position] == 100_000)
        deck.move(to: 0)
        #expect(deck.first == 1)
    }

    @Test func reviewHistorySurvivesReopening() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let folder = URL.temporaryDirectory.appending(path: suite)
        let url = folder.appending(path: "test.sqlite")
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let ids = (0..<20_000).map { "photo-\($0)" }
        let entries = (0..<1_000).map { ReviewStore.Entry(identifier: "id-\($0)", source: "date") }
        defaults.set(ids, forKey: "keptMediaIdentifiers")
        defaults.set(try JSONEncoder().encode(entries), forKey: "pendingDeletionAssets")
        do {
            let store = try ReviewStore(url: url, defaults: defaults)
            let initial = try store.snapshot()
            #expect(initial.kept == Set(ids))
            #expect(initial.pending == entries)
            #expect(defaults.object(forKey: "keptMediaIdentifiers") == nil)
            #expect(defaults.object(forKey: "pendingDeletionAssets") == nil)
            store.submit(.forget(ids[0]))
            store.submit(.keep("new"))
            store.submit(.remove(["id-0", "id-2"]))
            store.submit(.enqueue([entries[1], .init(identifier: "id-0", source: "swipe")]))
            try store.flush()
        }
        defaults.set(ids, forKey: "keptMediaIdentifiers")
        let reopened = try ReviewStore(url: url, defaults: defaults)
        let result = try reopened.snapshot()
        #expect(result.kept == Set(ids.dropFirst()).union(["new"]))
        #expect(result.pending.count == 999)
        #expect(result.pending.first == entries[1])
        #expect(result.pending.last == .init(identifier: "id-0", source: "swipe"))
        reopened.submit(.clearKept)
        #expect(try reopened.snapshot().kept.isEmpty)
    }
}
