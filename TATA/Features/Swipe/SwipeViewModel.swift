import Foundation
import Photos
import Combine

@MainActor
final class SwipeViewModel: ObservableObject {
    private let deletionManager: DeletionManager
    private var subscriptions = Set<AnyCancellable>()
    private let preloadCount = 5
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
        scopeIDs?.contains(asset.localIdentifier) ?? true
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
        kept.clear()
        reset(with: snapshot)
        returnToLatest()
    }

    private var assets = SwipeDeck<PHAsset>()
    private var index: Int { assets.position }
    struct Decision: Identifiable {
        enum Kind { case keep, delete }
        let id = UUID()
        let asset: PHAsset
        let kind: Kind
        var position: Int
    }

    static let historyLimit = 50
    @Published private(set) var history: [Decision] = []
    private var markingDeletion = false

    private func record(_ decision: Decision) {
        if history.count == Self.historyLimit { history.removeFirst() }
        history.append(decision)
    }

    enum DeletionAction {
        case delete
        case undo
    }

    let scopeRequests = PassthroughSubject<(String, [PHAsset]), Never>()
    let deletionActions = PassthroughSubject<DeletionAction, Never>()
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

    var canReturnToLatest: Bool { !assets.isEmpty && index > 0 }

    func returnToLatest() {
        if canReturnToLatest { history.removeAll() }
        load(index: 0)
    }

    private func savePosition() {
        guard !isScoped, let anchor = current ?? assets.last else { return }
        let position = Position(identifier: anchor.localIdentifier, date: anchor.creationDate,
                                index: index, atEnd: current == nil)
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
                if !self.markingDeletion { self.history.removeAll() }
                if additions.count == 1, additions.first?.localIdentifier == self.current?.localIdentifier {
                    self.assets.removeCurrent()
                } else {
                    let ids = Set(additions.map(\.localIdentifier))
                    self.assets.removeAll { ids.contains($0.localIdentifier) }
                }
                self.load(index: self.index)
            }
            .store(in: &subscriptions)
        deletionManager.removed
            .sink { [weak self] ids in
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
        let wasEmpty = assets.isEmpty
        // Rebuild in snapshot order, including assets with identical capture times.
        let visible = existing.union(additions.map(\.localIdentifier))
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
        load(index: restoredIndex ?? (wasEmpty ? 0 : assets.count))
    }

    func reset(with assets: [PHAsset]) {
        librarySnapshot = assets
        guard !isPaused else { return }
        history.removeAll()
        let wasAtEnd = isScoped && current == nil && previous != nil
        let remember = remembersKeptMedia
        let deleted = deletionManager.confirmedDeletedIdentifiers
        if !isScoped && deletionManager.pendingAssets.isEmpty && deleted.isEmpty && (!remember || kept.identifiers.isEmpty) {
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

    private func load(index: Int) {
        guard index >= 0 else {
            return
        }

        assets.move(to: index)
        defer { savePosition() }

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

        let assetsToPreload = (1...preloadCount)
            .flatMap { distance in
                [index + distance, index - distance]
            }
            .filter { $0 >= 0 && $0 < assets.count }
            .prefix(preloadCount)
            .map { assets[$0] }

        if !assetsToPreload.isEmpty {
            deletionManager.service.preload(assets: Array(assetsToPreload))
        }
    }

    func moveNext() {
        guard let current else { return }
        record(Decision(asset: current, kind: .keep, position: index))
        if remembersKeptMedia { kept.keep(current.localIdentifier) }
        load(index: index + 1)
    }

    func movePrevious() {
        guard let previous else { return }
        history.removeAll { $0.kind == .keep && $0.asset.localIdentifier == previous.localIdentifier }
        kept.forget(previous.localIdentifier)
        load(index: index - 1)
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
            case .keep: kept.forget(step.asset.localIdentifier)
            case .delete: assets.restoreCurrent(step.asset)
            }
        }
        load(index: index)
    }

    func markCurrentForDeletion() {
        guard !isPaused, let current else { return }
        let decision = Decision(asset: current, kind: .delete, position: index)
        kept.forget(current.localIdentifier)
        markingDeletion = true
        deletionManager.add(current, source: .swipe)
        markingDeletion = false
        if deletionManager.isPending(current) { record(decision) }
    }
}
