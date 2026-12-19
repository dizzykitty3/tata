import Foundation
import Photos
import Combine

@MainActor
final class SwipeViewModel: ObservableObject {
    private let deletionManager: DeletionManager
    private var subscriptions = Set<AnyCancellable>()
    private var previewSize = PhotoService.browsingImageSize
    private var lastAdvance: ContinuousClock.Instant?
    private var preloadingBackward = false
    private(set) var isBrowsingRapidly = false

    func updatePreviewSize(_ size: CGSize) {
        previewSize = size
        preload()
    }

    private func preload() {
        let offsets = isBrowsingRapidly ? [1, 2, -1, 3, 4, 5] : [1, -1, 2, -2, 3]
        let nearby = offsets.compactMap { offset -> PHAsset? in
            let target = index + (preloadingBackward ? -offset : offset)
            return assets.indices.contains(target) ? assets[target] : nil
        }
        deletionManager.service.preload(assets: nearby, size: previewSize)
    }
    static let rememberKeptMediaKey = "rememberKeptMedia"
    private let kept: KeptMediaFilter
    private let scopeIDs: Set<String>?
    private var librarySnapshot: [PHAsset] = []
    private var isPaused = false

    var isScoped: Bool { scopeIDs != nil }

    var gridExclusions: Set<String> { kept.excludedIdentifiers }

    func startScope(_ selection: [PHAsset]) -> SwipeViewModel {
        isPaused = true
        history.removeAll()
        return SwipeViewModel(
            deletionManager: deletionManager, kept: kept, snapshot: selection,
            scopeIDs: Set(selection.map(\.localIdentifier))
        )
    }

    func finishScope() {
        guard isPaused else { return }
        isPaused = false
        reset(with: librarySnapshot)
    }

    private func includes(_ asset: PHAsset) -> Bool {
        (retryIDs ?? scopeIDs)?.contains(asset.localIdentifier) ?? true
    }

    private var remembersKeptMedia: Bool {
        deletionManager.defaults.bool(forKey: Self.rememberKeptMediaKey)
    }

    func clearKeptMediaAndReturnToLatest() async {
        let snapshot: [PHAsset] = await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: PhotoService.fetchAssetSnapshot())
            }
        }
        sessionSkipped.removeAll()
        retryIDs = nil
        sessionKept.removeAll()
        sessionPending.removeAll()
        kept.clear()
        reset(with: snapshot)
        returnToLatest()
    }

    private var assets = SwipeDeck<PHAsset>()
    private var index: Int { assets.position }
    struct Decision: Identifiable {
        enum Kind: String {
            case keep = "Kept"
            case delete = "Marked for Deletion"
            case skip = "Skipped"

            var undoLabel: String {
                switch self {
                case .keep: "Undo Keep"
                case .delete: "Undo Deletion"
                case .skip: "Undo Skip"
                }
            }
        }
        let id = UUID()
        let asset: PHAsset
        let kind: Kind
        var position: Int
    }

    // Session totals outlive the bounded undo history but never enter persistent storage.
    private var sessionSkipped = Set<String>()
    private var retryIDs: Set<String>?
    private var sessionKept = Set<String>()
    private var sessionPending = Set<String>()

    // Returning to a restored item can put already reviewed items ahead of the cursor.
    private var decisionsAhead = Set<String>()

    private func reconcileProgress() {
        decisionsAhead.removeAll(keepingCapacity: true)
        guard !sessionKept.isEmpty || !sessionSkipped.isEmpty else { return }
        for asset in assets.dropFirst(index) where sessionKept.contains(asset.localIdentifier) || sessionSkipped.contains(asset.localIdentifier) {
            decisionsAhead.insert(asset.localIdentifier)
        }
    }

    var skippedCount: Int { sessionSkipped.count }
    var keptCount: Int { sessionKept.count }
    var reviewedCount: Int { keptCount + sessionPending.count }
    var reviewTotal: Int { reviewedCount + skippedCount + assets.count - index - decisionsAhead.count }
    var isComplete: Bool { current == nil && (reviewedCount > 0 || skippedCount > 0) }
    var pendingReviewAssets: [PHAsset] {
        deletionManager.pendingAssets.filter { sessionPending.contains($0.localIdentifier) }
    }

    static let historyLimit = 50
    @Published private(set) var history: [Decision] = []
    private var markingDeletion = false

    private func record(_ decision: Decision) {
        if history.count == Self.historyLimit { history.removeFirst() }
        history.append(decision)
    }

    enum SwipeAction {
        case skip
        case delete
        case undo
    }

    let scopeRequests = PassthroughSubject<(String, [PHAsset]), Never>()
    let swipeActions = PassthroughSubject<SwipeAction, Never>()
    private struct Position: Codable {
        let identifier: String
        let date: Date?
        let index: Int
        let atEnd: Bool
    }
    private static let positionKey = "swipeBrowsingPosition"
    private var savedPosition: Position? {
        guard !isScoped, let data = deletionManager.defaults.data(forKey: Self.positionKey) else { return nil }
        return try? JSONDecoder().decode(Position.self, from: data)
    }

    var canReturnToLatest: Bool { retryIDs != nil || (!assets.isEmpty && index > 0) }

    func reviewSkipped() {
        guard isComplete, !sessionSkipped.isEmpty else { return }
        let skipped = assets.filter { sessionSkipped.contains($0.localIdentifier) }
        retryIDs = sessionSkipped
        sessionSkipped.removeAll()
        decisionsAhead.removeAll()
        history.removeAll()
        assets.reset(skipped)
        load(index: 0)
    }

    func returnToLatest() {
        if canReturnToLatest {
            history.removeAll()
            sessionSkipped.removeAll()
            sessionKept.removeAll()
            sessionPending.removeAll()
            decisionsAhead.removeAll()
        }
        if retryIDs != nil {
            retryIDs = nil
            reset(with: librarySnapshot)
        }
        load(index: 0)
    }

    private func savePosition() {
        guard !isScoped else { return }
        let resume = current == nil && !sessionSkipped.isEmpty
            ? assets.firstIndex { sessionSkipped.contains($0.localIdentifier) } : nil
        guard let anchor = current ?? resume.map({ assets[$0] }) ?? assets.last else { return }
        let position = Position(identifier: anchor.localIdentifier, date: anchor.creationDate,
                                index: resume ?? index, atEnd: current == nil && resume == nil)
        if let data = try? JSONEncoder().encode(position) {
            deletionManager.defaults.set(data, forKey: Self.positionKey)
        }
    }

    @Published
    var current: PHAsset?

    @Published
    var next: PHAsset?

    @Published
    var previous: PHAsset?

    init(
        deletionManager: DeletionManager, kept: KeptMediaFilter,
        snapshot: [PHAsset], scopeIDs: Set<String>? = nil
    ) {
        self.scopeIDs = scopeIDs
        self.deletionManager = deletionManager
        self.kept = kept
        reset(with: snapshot)
        deletionManager.added
            .sink { [weak self] additions in
                guard let self, !self.isPaused else { return }
                if self.markingDeletion {
                    self.sessionPending.formUnion(additions.map(\.localIdentifier))
                } else {
                    self.history.removeAll()
                    for asset in additions {
                        self.sessionSkipped.remove(asset.localIdentifier)
                        self.sessionKept.remove(asset.localIdentifier)
                        self.decisionsAhead.remove(asset.localIdentifier)
                    }
                }
                if additions.count == 1, additions.first?.localIdentifier == self.current?.localIdentifier {
                    self.assets.removeCurrent()
                } else {
                    let ids = Set(additions.map(\.localIdentifier))
                    self.assets.removeAll { ids.contains($0.localIdentifier) }
                }
                self.load(index: self.index, browsing: self.markingDeletion)
            }
            .store(in: &subscriptions)
        deletionManager.removed
            .sink { [weak self] ids in
                self?.sessionPending.subtract(ids)
                self?.history.removeAll { ids.contains($0.asset.localIdentifier) }
            }
            .store(in: &subscriptions)
        deletionManager.restoredPendingAssets
            .sink { [weak self] restored in
                self?.restoreToBrowsing(restored)
            }
            .store(in: &subscriptions)
    }

    private func restoreToBrowsing(_ restored: [PHAsset]) {
        guard !isPaused else { return }
        let existing = Set(assets.map(\.localIdentifier))
        let additions = restored.filter {
            includes($0) && !existing.contains($0.localIdentifier)
                && !deletionManager.confirmedDeletedIdentifiers.contains($0.localIdentifier)
                && (!remembersKeptMedia || !kept.identifiers.contains($0.localIdentifier))
        }
        guard !additions.isEmpty else { return }
        let anchor = current?.localIdentifier
        let restoredIDs = Set(additions.map(\.localIdentifier))
        // Rebuild in snapshot order, including assets with identical capture times.
        let visible = existing.union(restoredIDs)
        var revised = history
        let tracked = Dictionary(uniqueKeysWithValues: history.enumerated().map {
            ($0.element.asset.localIdentifier, $0.offset)
        })
        var precedingDeletions: [Int] = []
        var restored: [PHAsset] = []
        for asset in librarySnapshot {
            let id = asset.localIdentifier
            if let step = tracked[id] {
                // Newer deletions will already have been undone when this step runs.
                revised[step].position = restored.count + precedingDeletions.count { $0 > step }
                if revised[step].kind == .delete { precedingDeletions.append(step) }
            }
            if visible.contains(id) { restored.append(asset) }
        }
        assets.reset(restored)
        history = revised
        let restoredIndex = assets.firstIndex { $0.localIdentifier == anchor }
        load(index: restoredIndex ?? assets.firstIndex { restoredIDs.contains($0.localIdentifier) } ?? assets.count)
        reconcileProgress()
    }

    func reset(with assets: [PHAsset]) {
        librarySnapshot = assets
        guard !isPaused else { return }
        history.removeAll()
        if !sessionKept.isEmpty {
            sessionKept.formIntersection(assets.lazy.map(\.localIdentifier))
            sessionKept.subtract(deletionManager.pendingAssets.map(\.localIdentifier))
        }
        if !sessionSkipped.isEmpty {
            sessionSkipped.formIntersection(assets.lazy.map(\.localIdentifier))
            sessionSkipped.subtract(deletionManager.pendingAssets.map(\.localIdentifier))
            if remembersKeptMedia { sessionSkipped.subtract(kept.identifiers) }
        }
        defer { reconcileProgress() }
        let wasAtEnd = current == nil && previous != nil && (isScoped || !sessionSkipped.isEmpty)
        let remember = remembersKeptMedia
        let deleted = deletionManager.confirmedDeletedIdentifiers
        if !isScoped && retryIDs == nil && deletionManager.pendingAssets.isEmpty && deleted.isEmpty && (!remember || kept.identifiers.isEmpty) {
            self.assets.reset(assets)
        } else {
            self.assets.reset(assets.filter {
                includes($0) && !deletionManager.isPending($0)
                    && !deleted.contains($0.localIdentifier)
                    && (!remember || !kept.identifiers.contains($0.localIdentifier))
            })
        }
        let anchor = current?.localIdentifier
        if wasAtEnd {
            load(index: self.assets.count)
            return
        }
        if isScoped, let anchor, let restored = self.assets.firstIndex(where: { $0.localIdentifier == anchor }) {
            load(index: restored)
            return
        }
        guard !self.assets.isEmpty, let position = savedPosition else {
            load(index: 0)
            return
        }
        if position.atEnd {
            load(index: self.assets.count)
        } else if let restored = self.assets.firstIndex(where: { $0.localIdentifier == position.identifier }) {
            load(index: restored)
        } else if let date = position.date,
                  let nearby = self.assets.firstIndex(where: { ($0.creationDate ?? .distantFuture) <= date }) {
            load(index: nearby)
        } else {
            load(index: min(position.index, self.assets.count - 1))
        }
    }

    private func load(index: Int, browsing: Bool = false) {
        guard index >= 0 else {
            return
        }

        let now = ContinuousClock.now
        preloadingBackward = index < self.index
        isBrowsingRapidly = browsing && lastAdvance.map { $0.duration(to: now) < .milliseconds(350) } == true
        lastAdvance = browsing ? now : nil
        assets.move(to: index)
        defer {
            savePosition()
            preload()
        }

        if index >= assets.count {
            current = nil
            next = nil
            previous = assets.last
            return
        }

        current = assets[index]

        if index > 0 {
            previous = assets[index - 1]
        } else {
            previous = nil
        }

        if index + 1 < assets.count {
            next = assets[index + 1]
        } else {
            next = nil
        }
    }

    func moveNext() { advance(skipping: false) }

    func skip() { advance(skipping: true) }

    private func advance(skipping: Bool) {
        guard !isPaused, let current else { return }
        if decisionsAhead.remove(current.localIdentifier) != nil {
            history.removeAll { $0.asset.localIdentifier == current.localIdentifier }
        }
        if skipping {
            if sessionKept.remove(current.localIdentifier) != nil { kept.forget(current.localIdentifier) }
            sessionSkipped.insert(current.localIdentifier)
        } else {
            sessionSkipped.remove(current.localIdentifier)
            sessionKept.insert(current.localIdentifier)
            if remembersKeptMedia { kept.keep(current.localIdentifier) }
        }
        record(Decision(asset: current, kind: skipping ? .skip : .keep, position: index))
        load(index: index + 1, browsing: true)
    }

    func movePrevious() {
        guard let previous else { return }
        history.removeAll { $0.asset.localIdentifier == previous.localIdentifier }
        if sessionSkipped.remove(previous.localIdentifier) == nil {
            sessionKept.remove(previous.localIdentifier)
            kept.forget(previous.localIdentifier)
        }
        load(index: index - 1, browsing: true)
    }

    func undo(through id: Decision.ID) {
        guard !isPaused, let start = history.firstIndex(where: { $0.id == id }) else { return }
        let steps = Array(history[start...].reversed())
        let deletions = Set(steps.filter { $0.kind == .delete }.map { $0.asset.localIdentifier })
        // The manager publishes removals synchronously. Keep a copy of the steps.
        guard deletions.isEmpty || deletionManager.undoSwipeDeletions(deletions) else { return }
        history.removeSubrange(start...)
        for step in steps {
            assets.move(to: step.position)
            switch step.kind {
            case .skip: sessionSkipped.remove(step.asset.localIdentifier)
            case .keep:
                sessionKept.remove(step.asset.localIdentifier)
                kept.forget(step.asset.localIdentifier)
            case .delete: assets.restoreCurrent(step.asset)
            }
        }
        load(index: index)
        if !decisionsAhead.isEmpty { reconcileProgress() }
    }

    func markCurrentForDeletion(feedback: Bool = true) {
        guard !isPaused, let current else { return }
        let decision = Decision(asset: current, kind: .delete, position: index)
        if decisionsAhead.remove(current.localIdentifier) != nil {
            history.removeAll { $0.asset.localIdentifier == current.localIdentifier }
        }
        sessionSkipped.remove(current.localIdentifier)
        sessionKept.remove(current.localIdentifier)
        kept.forget(current.localIdentifier)
        markingDeletion = true
        deletionManager.add([current], source: .swipe, feedback: feedback)
        markingDeletion = false
        if deletionManager.isPending(current) { record(decision) }
    }
}
