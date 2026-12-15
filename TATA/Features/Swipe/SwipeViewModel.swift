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
        undoableAsset = nil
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
    @Published private(set) var undoableAsset: PHAsset?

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
        if canReturnToLatest { undoableAsset = nil }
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
                self.undoableAsset = nil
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
                if let id = self?.undoableAsset?.localIdentifier, ids.contains(id) {
                    self?.undoableAsset = nil
                }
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
        assets.reset((Array(assets) + additions).sorted {
            ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast)
        })
        let restoredIndex = assets.firstIndex { $0.localIdentifier == anchor }
        load(index: restoredIndex ?? (wasEmpty ? 0 : assets.count))
    }

    func reset(with assets: [PHAsset]) {
        if !isScoped { librarySnapshot = assets }
        guard !isPaused else { return }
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
        defer {
            if current?.localIdentifier != anchor { undoableAsset = nil }
        }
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
        guard index < assets.count else {
            return
        }

        undoableAsset = nil
        if remembersKeptMedia, let current {
            kept.keep(current.localIdentifier)
        }
        load(index: index + 1)
    }

    func movePrevious() {
        guard index > 0 else {
            return
        }

        undoableAsset = nil
        let previousIdentifier = assets[index - 1].localIdentifier
        kept.forget(previousIdentifier)
        load(index: index - 1)
    }

    func undoLastDeletion(of identifier: String) {
        guard undoableAsset?.localIdentifier == identifier,
              let asset = deletionManager.undoSwipeDeletion(of: identifier) else { return }

        assets.restoreCurrent(asset)
        load(index: index)
    }

    func markCurrentForDeletion() {
        guard let current else {
            return
        }

        kept.forget(current.localIdentifier)
        deletionManager.add(current, source: .swipe)
        undoableAsset = current
    }
}
