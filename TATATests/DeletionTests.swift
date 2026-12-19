import Foundation
import Photos
import Testing
@testable import TATA

private final class TestAsset: PHAsset, @unchecked Sendable {
    let id: Int
    init(_ id: Int) {
        self.id = id
        super.init()
    }
    override var localIdentifier: String { String(id) }
    override var creationDate: Date? { Date(timeIntervalSince1970: Double(-id)) }
}

@MainActor
private final class TestMediaService: ReviewMediaService {
    var requests: [[String]] = []
    var result: PhotoDeletionResult = .success
    var duringDeletion: (() -> Void)?

    func delete(assets: [PHAsset], completion: @escaping (PhotoDeletionResult) -> Void) {
        requests.append(assets.map(\.localIdentifier))
        duringDeletion?()
        completion(result)
    }

    func cachedMediaFileSize(asset: PHAsset) -> Int64? {
        asset.localIdentifier == "1" ? 1024 : nil
    }

    func preload(assets: [PHAsset]) {}
}

@MainActor
struct DeletionTests {
    private let suite = UUID().uuidString
    private let service = TestMediaService()
    private let assets = (1...4).map(TestAsset.init)
    private let defaults: UserDefaults
    private let store: ReviewStore
    private let manager: DeletionManager
    private let model: SwipeViewModel

    init() throws {
        defaults = try #require(UserDefaults(suiteName: suite))
        let url = URL.temporaryDirectory.appending(path: suite).appending(path: "review.sqlite")
        store = try ReviewStore(url: url, defaults: defaults)
        manager = DeletionManager(store: store, service: service, defaults: defaults)
        let kept = KeptMediaFilter(store: store, identifiers: [])
        model = SwipeViewModel(deletionManager: manager, kept: kept, snapshot: assets)
    }

    private func cleanup() {
        service.duringDeletion = nil
        try? store.flush()
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: URL.temporaryDirectory.appending(path: suite))
    }

    private func deleteAll() async -> PhotoDeletionResult {
        await withCheckedContinuation { continuation in
            manager.deleteAll { continuation.resume(returning: $0) }
        }
    }

    private var pending: [String] { manager.pendingAssets.map(\.localIdentifier) }

    @Test func consecutiveDeletionsUndoInReverseAndIgnoreStaleActions() throws {
        defer { cleanup() }
        model.markCurrentForDeletion()
        let first = try #require(model.history.last)
        model.markCurrentForDeletion()
        let second = try #require(model.history.last)
        model.undo(through: second.id)
        model.undo(through: second.id)
        #expect(model.current?.localIdentifier == "2")
        #expect(model.next?.localIdentifier == "3")
        #expect(pending == ["1"])
        model.undo(through: first.id)
        #expect(model.current?.localIdentifier == "1")
        #expect(model.next?.localIdentifier == "2")
        #expect(model.history.isEmpty)
        #expect(try store.snapshot().pending.isEmpty)
    }

    @Test func undoMixedDecisionsPersistsBothChanges() throws {
        defer { cleanup() }
        defaults.set(true, forKey: SwipeViewModel.rememberKeptMediaKey)
        model.moveNext()
        model.markCurrentForDeletion()
        let target = try #require(model.history.last)
        model.moveNext()
        model.markCurrentForDeletion()
        model.undo(through: target.id)
        #expect(model.current?.localIdentifier == "2")
        #expect(model.next?.localIdentifier == "3")
        #expect(model.history.count == 1)
        let saved = try store.snapshot()
        #expect(saved.kept == ["1"])
        #expect(saved.pending.isEmpty)
        let first = try #require(model.history.first)
        model.undo(through: first.id)
        #expect(model.current?.localIdentifier == "1")
        #expect(try store.snapshot().kept.isEmpty)
    }

    @Test func manualRestoreRebasesRemainingUndoPositions() throws {
        defer { cleanup() }
        model.markCurrentForDeletion()
        model.markCurrentForDeletion()
        model.moveNext()
        model.markCurrentForDeletion()
        manager.restorePendingAssets(with: ["1"])
        #expect(model.history.count == 3)
        let first = try #require(model.history.first)
        model.undo(through: first.id)
        #expect(model.previous?.localIdentifier == "1")
        #expect(model.current?.localIdentifier == "2")
        #expect(model.next?.localIdentifier == "3")
        #expect(pending.isEmpty)
    }

    @Test func historyLimitDoesNotDropPendingItems() throws {
        defer { cleanup() }
        model.reset(with: (1...55).map(TestAsset.init))
        for _ in 1...55 { model.markCurrentForDeletion() }
        #expect(model.history.count == 50)
        let oldest = try #require(model.history.first)
        model.undo(through: oldest.id)
        #expect(pending == ["1", "2", "3", "4", "5"])
        #expect(model.current?.localIdentifier == "6")
        #expect(model.history.isEmpty)
    }

    @Test func committedDeletesCannotBeUndone() async throws {
        defer { cleanup() }
        model.markCurrentForDeletion()
        model.markCurrentForDeletion()
        let first = try #require(model.history.first)
        _ = await deleteAll()
        model.undo(through: first.id)
        #expect(model.history.isEmpty)
        #expect(model.current?.localIdentifier == "3")
        #expect(model.previous == nil)
    }

    @Test func lastItemCanBeUndone() throws {
        defer { cleanup() }
        manager.add(Array(assets.prefix(3)), source: .date)
        model.markCurrentForDeletion()
        #expect(model.current == nil)
        model.undo(through: try #require(model.history.last).id)
        #expect(model.current?.localIdentifier == "4")
        #expect(model.next == nil)
        #expect(model.previous == nil)
    }

    @Test func bulkRestorePreservesCursorOrderAndSource() throws {
        defer { cleanup() }
        model.markCurrentForDeletion()
        manager.add([assets[1], assets[3], assets[1]], source: .category)
        manager.add(assets[1], source: .swipe)
        #expect(model.history.isEmpty)
        #expect(!manager.undoSwipeDeletions(["2"]))
        #expect(pending == ["1", "2", "4"])
        #expect(manager.restorePendingAssets(with: ["4", "1", "missing"]))
        #expect(!manager.restorePendingAssets(with: ["4", "1"]))
        #expect(model.previous?.localIdentifier == "1")
        #expect(model.current?.localIdentifier == "3")
        #expect(model.next?.localIdentifier == "4")
        #expect(pending == ["2"])
        #expect(try store.snapshot().pending == [.init(identifier: "2", source: "category")])
    }

    @Test func cancellationAndFailurePreserveQueueAndUndo() async throws {
        defer { cleanup() }
        model.markCurrentForDeletion()
        for outcome in [PhotoDeletionResult.cancelled, .failure] {
            service.result = outcome
            let result = await deleteAll()
            #expect(result == outcome)
            #expect(manager.deletedMediaCount == 0)
            #expect(manager.deletedMediaBytes == 0)
            #expect(manager.confirmedDeletedIdentifiers.isEmpty)
            #expect(pending == ["1"])
            #expect(try store.snapshot().pending.map(\.identifier) == pending)
        }
        model.undo(through: try #require(model.history.last).id)
        #expect(model.current?.localIdentifier == "1")
        #expect(pending.isEmpty)
    }

    @Test func successfulDeletionOnlyCommitsSubmittedItems() async throws {
        defer { cleanup() }
        manager.add(Array(assets.prefix(2)), source: .date)
        service.duringDeletion = { [manager, assets] in
            #expect(!manager.restorePendingAssets(with: ["1"]))
            manager.deleteAll { result in #expect(result == .cancelled) }
            manager.add(assets[2], source: .category)
        }
        let result = await deleteAll()
        #expect(result == .success)
        #expect(service.requests == [["1", "2"]])
        #expect(manager.confirmedDeletedIdentifiers == ["1", "2"])
        #expect(manager.deletedMediaCount == 2)
        #expect(manager.deletedMediaBytes == 1024)
        let reopened = DeletionManager(service: service, defaults: defaults)
        #expect(reopened.deletedMediaCount == 2)
        #expect(reopened.deletedMediaBytes == 1024)
        manager.add(assets[0], source: .swipe)
        model.reset(with: assets)
        model.returnToLatest()
        #expect(model.current?.localIdentifier == "4")
        #expect(pending == ["3"])
        #expect(try store.snapshot().pending.map(\.identifier) == pending)
    }

    @Test func undoKeepPreservesEarlierDeletionAndRestoringAllRepopulatesEmptyDeck() throws {
        defer { cleanup() }
        model.markCurrentForDeletion()
        model.moveNext()
        model.undo(through: try #require(model.history.last).id)
        #expect(pending == ["1"])
        manager.add(assets, source: .date)
        #expect(model.current == nil)
        #expect(manager.restorePendingAssets(with: Set(pending)))
        #expect(model.current?.localIdentifier == "1")
        #expect(model.next?.localIdentifier == "2")
        #expect(try store.snapshot().pending.isEmpty)
    }

    @Test func keptMediaStaysHiddenAfterRestoringFromTimeline() throws {
        defer { cleanup() }
        defaults.set(true, forKey: SwipeViewModel.rememberKeptMediaKey)
        model.moveNext()
        manager.add(assets[0], source: .date)
        #expect(manager.restorePendingAssets(with: ["1"]))
        model.reset(with: assets)
        #expect(model.previous == nil)
        #expect(model.current?.localIdentifier == "2")
        #expect(try store.snapshot().kept == ["1"])
    }

    @Test func scopedNavigationAndUndoPreserveLibraryPosition() throws {
        defer { cleanup() }
        model.moveNext()
        let scoped = model.startScope([assets[0], assets[3]])
        #expect(scoped.current?.localIdentifier == "1")
        scoped.moveNext()
        #expect(scoped.current?.localIdentifier == "4")
        scoped.markCurrentForDeletion()
        #expect(scoped.current == nil)
        scoped.undo(through: try #require(scoped.history.last).id)
        #expect(scoped.current?.localIdentifier == "4")
        scoped.moveNext()
        scoped.reset(with: assets)
        #expect(scoped.current == nil)
        model.finishScope()
        #expect(model.current?.localIdentifier == "2")
        #expect(model.next?.localIdentifier == "3")
        #expect(pending.isEmpty)
    }

    @Test func scopedRestoreAndRefreshNeverIncludeOutsideItems() {
        defer { cleanup() }
        manager.add([assets[1], assets[2]], source: .category)
        let scoped = model.startScope([assets[1], assets[3]])
        #expect(scoped.current?.localIdentifier == "4")
        manager.restorePendingAssets(with: ["2", "3"])
        #expect(scoped.previous?.localIdentifier == "2")
        scoped.reset(with: assets)
        #expect(scoped.previous?.localIdentifier == "2")
        #expect(scoped.next == nil)
        scoped.markCurrentForDeletion()
        model.finishScope()
        #expect(pending == ["4"])
        #expect(model.current?.localIdentifier == "1")
        #expect(model.next?.localIdentifier == "2")
    }

    @Test func scopedDecisionsCarryOverWhenLibraryAnchorDisappears() throws {
        defer { cleanup() }
        defaults.set(true, forKey: SwipeViewModel.rememberKeptMediaKey)
        let scoped = model.startScope([assets[0], assets[1]])
        scoped.moveNext()
        scoped.markCurrentForDeletion()
        #expect(scoped.current == nil)
        model.finishScope()
        #expect(model.current?.localIdentifier == "3")
        #expect(try store.snapshot().kept == ["1"])
        #expect(pending == ["2"])
    }

    @Test func emptyQueueSkipsSystemDeletion() async {
        defer { cleanup() }
        let result = await deleteAll()
        #expect(result == .success)
        #expect(service.requests.isEmpty)
    }
}
