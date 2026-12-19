import Foundation
import Photos
import Combine
import UIKit

@MainActor
protocol ReviewMediaService {
    func delete(assets: [PHAsset], completion: @escaping (PhotoDeletionResult) -> Void)
    func cachedMediaFileSize(asset: PHAsset) -> Int64?
    func preload(assets: [PHAsset], size: CGSize)
}

extension PhotoService: ReviewMediaService {}

@MainActor
final class DeletionManager: ObservableObject {
    static let deletedMediaCountKey = "deletedMediaCount"
    private static let deletedMediaBytesKey = "deletedMediaBytes"
    let service: any ReviewMediaService
    let defaults: UserDefaults
    private var isDeleting = false

    @Published private(set) var deletedMediaBytes: Int64
    private let store: ReviewStore?
    let added = PassthroughSubject<[PHAsset], Never>()
    let removed = PassthroughSubject<Set<String>, Never>()

    enum Source: String, Codable {
        case swipe
        case date
        case category
    }

    private(set) var pendingAssets: [PHAsset] = []

    func isPending(_ asset: PHAsset) -> Bool {
        sourceByAssetIdentifier[asset.localIdentifier] != nil
    }

    @Published
    private(set) var deletedMediaCount: Int

    // Keep successful deletions excluded from snapshots fetched before completion.
    @Published private(set) var confirmedDeletedIdentifiers: Set<String> = []
    private let restoredAssets = PassthroughSubject<[PHAsset], Never>()
    var restoredPendingAssets: AnyPublisher<[PHAsset], Never> {
        restoredAssets.eraseToAnyPublisher()
    }

    private var sourceByAssetIdentifier: [String: Source] = [:]

    init(
        store: ReviewStore? = nil,
        pending: [(PHAsset, Source)] = [],
        service: (any ReviewMediaService)? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.service = service ?? PhotoService.shared
        self.defaults = defaults
        self.store = store
        deletedMediaCount = defaults.integer(forKey: Self.deletedMediaCountKey)
        deletedMediaBytes = (defaults.object(forKey: Self.deletedMediaBytesKey) as? NSNumber)?.int64Value ?? 0
        pendingAssets = pending.map { $0.0 }
        for (asset, source) in pending {
            sourceByAssetIdentifier[asset.localIdentifier] = source
        }
    }

    func add(_ asset: PHAsset, source: Source) {
        add([asset], source: source)
    }

    func add(_ assets: [PHAsset], source: Source, feedback: Bool = true) {
        let additions = assets.filter { asset in
            let id = asset.localIdentifier
            guard sourceByAssetIdentifier[id] == nil, !confirmedDeletedIdentifiers.contains(id) else { return false }
            sourceByAssetIdentifier[id] = source
            return true
        }
        guard !additions.isEmpty else { return }
        objectWillChange.send()
        pendingAssets.append(contentsOf: additions)
        store?.submit(.enqueue(additions.map { .init(identifier: $0.localIdentifier, source: source.rawValue) }))
        added.send(additions)
        if feedback { ActionFeedback.light() }
    }

    func undoSwipeDeletions(_ identifiers: Set<String>) -> Bool {
        guard !identifiers.isEmpty,
              identifiers.allSatisfy({ sourceByAssetIdentifier[$0] == .swipe }) else { return false }
        return !removePendingAssets(identifiers).isEmpty
    }

    @discardableResult
    func restorePendingAssets(with identifiers: Set<String>) -> Bool {
        let removed = removePendingAssets(identifiers)
        guard !removed.isEmpty else { return false }
        restoredAssets.send(removed)
        return true
    }

    private func removePendingAssets(_ identifiers: Set<String>) -> [PHAsset] {
        guard !isDeleting else { return [] }
        let removed = pendingAssets.filter { identifiers.contains($0.localIdentifier) }
        guard !removed.isEmpty else { return [] }
        objectWillChange.send()
        pendingAssets.removeAll { identifiers.contains($0.localIdentifier) }
        for asset in removed {
            sourceByAssetIdentifier[asset.localIdentifier] = nil
        }
        store?.submit(.remove(removed.map(\.localIdentifier)))
        self.removed.send(identifiers)
        ActionFeedback.light()
        return removed
    }

    func deleteAll(completion: @escaping (PhotoDeletionResult) -> Void) {
        deletePending(with: Set(pendingAssets.map(\.localIdentifier)), completion: completion)
    }

    func deletePending(
        with identifiers: Set<String>,
        completion: @escaping (PhotoDeletionResult) -> Void
    ) {
        guard !isDeleting else {
            completion(.cancelled)
            return
        }
        let assetsToDelete = pendingAssets.filter { identifiers.contains($0.localIdentifier) }
        guard !assetsToDelete.isEmpty else {
            completion(.success)
            return
        }

        let deletedIdentifiers = Set(assetsToDelete.map(\.localIdentifier))
        isDeleting = true
        // Snapshot known sizes before deletion without waiting for resource downloads.
        let deletedBytes = assetsToDelete.reduce(Int64(0)) {
            $0 + (service.cachedMediaFileSize(asset: $1) ?? 0)
        }
        service.delete(assets: assetsToDelete) { result in
            Task { @MainActor in
                self.isDeleting = false
                if case .success = result {
                    self.confirmedDeletedIdentifiers.formUnion(deletedIdentifiers)
                    self.deletedMediaCount += assetsToDelete.count
                    self.deletedMediaBytes += deletedBytes
                    self.defaults.set(
                        self.deletedMediaCount,
                        forKey: Self.deletedMediaCountKey
                    )
                    self.defaults.set(
                        self.deletedMediaBytes,
                        forKey: Self.deletedMediaBytesKey
                    )
                    self.objectWillChange.send()
                    self.pendingAssets.removeAll { deletedIdentifiers.contains($0.localIdentifier) }
                    for identifier in deletedIdentifiers {
                        self.sourceByAssetIdentifier[identifier] = nil
                    }
                    self.store?.submit(.remove(Array(deletedIdentifiers)))
                    self.removed.send(deletedIdentifiers)
                    ActionFeedback.success()
                }
                completion(result)
            }
        }
    }
}
