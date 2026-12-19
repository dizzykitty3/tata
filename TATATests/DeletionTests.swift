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
    override var isFavorite: Bool { id == 2 || id == 3 }
    override var mediaType: PHAssetMediaType { id > 2 ? .video : .image }
    override var mediaSubtypes: PHAssetMediaSubtype {
        switch id {
        case 1: .photoScreenshot
        case 2: .photoLive
        case 3: .videoScreenRecording
        default: []
        }
    }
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

    var preloaded: [String] = []
    func preload(assets: [PHAsset], size: CGSize) {
        preloaded = assets.map(\.localIdentifier)
    }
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

    @Test func reviewProgressTracksMixedUndoAndBacktracking() throws {
        defer { cleanup() }
        #expect(model.reviewTotal == 4)
        #expect(model.reviewedCount == 0)
        model.moveNext()
        model.movePrevious()
        #expect(model.reviewedCount == 0)
        model.moveNext()
        model.markCurrentForDeletion()
        let target = try #require(model.history.last)
        model.moveNext()
        model.markCurrentForDeletion()
        #expect(model.isComplete)
        #expect(model.reviewTotal == 4)
        #expect(model.keptCount == 2)
        #expect(model.pendingReviewAssets.map(\.localIdentifier) == ["2", "4"])
        model.undo(through: target.id)
        #expect(!model.isComplete)
        #expect(model.reviewedCount == 1)
        #expect(model.reviewTotal == 4)
        #expect(model.pendingReviewAssets.isEmpty)
    }

    @Test func scopeSummaryExcludesPreviousMarksAndSurvivesUndoLimit() {
        defer { cleanup() }
        manager.add(assets[0], source: .category)
        let scoped = model.startScope((1...60).map(TestAsset.init))
        #expect(scoped.reviewTotal == 59)
        for _ in 0..<58 { scoped.moveNext() }
        scoped.markCurrentForDeletion()
        #expect(scoped.isComplete)
        #expect(scoped.reviewedCount == 59)
        #expect(scoped.keptCount == 58)
        #expect(scoped.pendingReviewAssets.map(\.localIdentifier) == ["60"])
        manager.restorePendingAssets(with: ["60"])
        #expect(!scoped.isComplete)
        #expect(scoped.reviewedCount == 58)
        #expect(scoped.reviewTotal == 59)
        model.finishScope()
        #expect(model.reviewedCount == 0)
    }

    @Test func restoringEarlyMarkAfterCompletionDoesNotDoubleCountKeeps() {
        defer { cleanup() }
        model.markCurrentForDeletion()
        model.moveNext()
        model.moveNext()
        model.markCurrentForDeletion()
        #expect(model.isComplete)
        manager.restorePendingAssets(with: ["1"])
        #expect(model.reviewTotal == 4)
        #expect(model.reviewedCount == 3)
        model.moveNext()
        model.moveNext()
        manager.restorePendingAssets(with: ["4"])
        #expect(model.reviewTotal == 4)
        #expect(model.reviewedCount == 3)
        #expect(model.history.count == 3)
    }

    @Test func timelineCountsHiddenKeptAndPendingOnlyOnce() {
        defer { cleanup() }
        manager.add([assets[0], assets[1]], source: .category)
        for hide in [true, false] {
            let period = TimelineMediaPeriod(date: .now, items: assets, kept: ["1", "3"], hideKept: hide)
            #expect(period.total == 4)
            #expect(period.reviewedCount(using: manager) == 3)
            #expect(period.assets.count == (hide ? 2 : 4))
        }
        let complete = TimelineMediaPeriod(date: .now, items: assets, kept: ["1", "2", "3", "4"], hideKept: true)
        #expect(complete.assets.isEmpty)
        #expect(complete.reviewedCount(using: manager) == 4)
        let off = TimelineMediaPeriod(date: .now, items: assets, kept: nil, hideKept: false)
        #expect(off.reviewedCount(using: manager) == nil)
    }

    @Test func preloadingFollowsBrowsingDirectionAndStopsAtTheEdges() {
        defer { cleanup() }
        model.reset(with: (1...12).map(TestAsset.init))
        #expect(service.preloaded.first == "2")
        model.moveNext()
        model.moveNext()
        #expect(service.preloaded.first == "4")
        #expect(!service.preloaded.contains("3"))
        model.movePrevious()
        #expect(service.preloaded.first == "1")
        model.markCurrentForDeletion()
        #expect(service.preloaded.first == "4")
        #expect(!service.preloaded.contains("2"))
        manager.add((1...12).map(TestAsset.init), source: .category)
        #expect(service.preloaded.isEmpty)
    }

    @Test func pendingMediaFiltersCombineWithFavorites() {
        defer { cleanup() }
        var options = PendingOptions()
        let expected: [PendingOptions.Filter: [String]] = [
            .all: ["1", "2", "3", "4"], .photos: ["1", "2"], .live: ["2"],
            .videos: ["3", "4"], .screenshots: ["1"], .recordings: ["3"]
        ]
        for (filter, ids) in expected {
            options.filter = filter
            #expect(assets.filter { options.matches($0) }.map(\.localIdentifier) == ids)
        }
        options.filter = .videos
        options.favoritesOnly = true
        #expect(assets.filter { options.matches($0) }.map(\.localIdentifier) == ["3"])
        #expect(assets.filter { options.matches($0, favorites: ["4"]) }.map(\.localIdentifier) == ["4"])
    }

    @Test func pendingOrderingKeepsUnknownSizesLastAndPreservesQueue() {
        defer { cleanup() }
        manager.add([assets[1], assets[0], assets[3], assets[2]], source: .date)
        let expected: [PendingOptions.Order: [String]] = [
            .added: ["2", "1", "4", "3"], .recent: ["3", "4", "1", "2"],
            .newest: ["1", "2", "3", "4"], .oldest: ["4", "3", "2", "1"],
            .largest: ["4", "2", "1", "3"], .smallest: ["2", "1", "4", "3"]
        ]
        for (order, ids) in expected {
            let items = PendingOptions(order: order).sorted(manager.pendingAssets, sizes: ["1": 10, "2": 10, "4": 20])
            #expect(items.map(\.localIdentifier) == ids)
        }
        #expect(pending == ["2", "1", "4", "3"])
    }

    @Test func filteredDeletionLeavesHiddenItemsAndTheirHistoryIntact() async throws {
        defer { cleanup() }
        model.markCurrentForDeletion()
        manager.add(assets, source: .category)
        let visible = manager.pendingAssets.filter { PendingOptions(filter: .videos).matches($0) }
        let ids = Set(visible.map(\.localIdentifier))
        for outcome in [PhotoDeletionResult.cancelled, .failure, .success] {
            service.result = outcome
            let result = await withCheckedContinuation { continuation in
                manager.deletePending(with: ids) { continuation.resume(returning: $0) }
            }
            #expect(result == outcome)
            #expect(service.requests.last == ["3", "4"])
            if outcome != .success { #expect(pending == ["1", "2", "3", "4"]) }
        }
        #expect(pending == ["1", "2"])
        #expect(manager.deletedMediaCount == 2)
        #expect(manager.deletedMediaBytes == 0)
        #expect(manager.confirmedDeletedIdentifiers == ids)
        #expect(try store.snapshot().pending.map(\.identifier) == pending)
        #expect(manager.undoSwipeDeletions(["1"]))
    }

    @Test func skipIsOptInAndReorderable() {
        defer { cleanup() }
        let order = "skip,delete"
        #expect(!MediaAction.visibleActions(order: order, hidden: "").contains(.skip))
        #expect(MediaAction.visibleActions(order: order, hidden: "", showSkip: true).first == .skip)
    }

    @Test func skippingDoesNotPersistAReviewAndSupportsBackAndUndo() throws {
        defer { cleanup() }
        defaults.set(true, forKey: SwipeViewModel.rememberKeptMediaKey)
        model.skip()
        #expect(model.current?.localIdentifier == "2")
        #expect(model.skippedCount == 1)
        #expect(model.reviewedCount == 0)
        #expect(model.reviewTotal == 4)
        #expect(try store.snapshot().kept.isEmpty)
        #expect(pending.isEmpty)
        model.movePrevious()
        #expect(model.skippedCount == 0)
        #expect(model.history.isEmpty)
        model.skip()
        let first = try #require(model.history.first)
        model.moveNext()
        model.markCurrentForDeletion()
        model.undo(through: first.id)
        #expect(model.current?.localIdentifier == "1")
        #expect(model.skippedCount == 0)
        #expect(model.reviewedCount == 0)
        #expect(try store.snapshot().kept.isEmpty)
        #expect(pending.isEmpty)
    }

    @Test func reviewSkippedOnlyRevisitsSkippedItemsInOrder() {
        defer { cleanup() }
        model.moveNext()
        model.skip()
        model.markCurrentForDeletion()
        model.skip()
        #expect(model.isComplete)
        #expect(model.skippedCount == 2)
        #expect(model.reviewedCount == 2)
        model.reviewSkipped()
        #expect(model.current?.localIdentifier == "2")
        #expect(model.next?.localIdentifier == "4")
        #expect(model.reviewTotal == 4)
        model.moveNext()
        model.markCurrentForDeletion()
        #expect(model.isComplete)
        #expect(model.skippedCount == 0)
        #expect(model.reviewedCount == 4)
        #expect(pending == ["3", "4"])
        model.returnToLatest()
        #expect(model.current?.localIdentifier == "1")
    }

    @Test func skippingEntireScopeDoesNotChangeLibraryPosition() {
        defer { cleanup() }
        model.moveNext()
        let scope = model.startScope([assets[0], assets[3]])
        scope.skip()
        scope.skip()
        #expect(scope.isComplete)
        #expect(scope.reviewedCount == 0)
        scope.reviewSkipped()
        scope.reset(with: assets)
        #expect(scope.current?.localIdentifier == "1")
        #expect(scope.next?.localIdentifier == "4")
        model.finishScope()
        #expect(model.current?.localIdentifier == "2")
        #expect(model.skippedCount == 0)
    }

    @Test func emptyQueueSkipsSystemDeletion() async {
        defer { cleanup() }
        let result = await deleteAll()
        #expect(result == .success)
        #expect(service.requests.isEmpty)
    }
}
