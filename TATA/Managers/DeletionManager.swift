import Foundation
import Photos
import Combine
import UIKit

@MainActor
final class DeletionManager: ObservableObject {
    static let deletedMediaCountKey = "deletedMediaCount"
    private static let deletedMediaBytesKey = "deletedMediaBytes"
    private var isDeleting = false

    @Published private(set) var deletedMediaBytes: Int64
    private static let pendingAssetsKey = "pendingDeletionAssets"

    enum Source: String, Codable {
        case swipe
        case date
        case category
    }

    @Published
    private(set) var pendingAssets: [PHAsset] = []

    @Published
    private(set) var deletedMediaCount: Int

    // Keep successful deletions excluded from snapshots fetched before completion.
    @Published private(set) var confirmedDeletedIdentifiers: Set<String> = []
    private let restoredAssets = PassthroughSubject<[PHAsset], Never>()
    var restoredPendingAssets: AnyPublisher<[PHAsset], Never> {
        restoredAssets.eraseToAnyPublisher()
    }

    private var sourceByAssetIdentifier: [String: Source] = [:]

    private struct PendingEntry: Codable {
        let identifier: String
        let source: Source
    }

    init() {
        deletedMediaCount = UserDefaults.standard.integer(
            forKey: Self.deletedMediaCountKey
        )
        deletedMediaBytes = (UserDefaults.standard.object(forKey: Self.deletedMediaBytesKey) as? NSNumber)?.int64Value ?? 0
        restorePendingAssets()
    }

    private func restorePendingAssets() {
        let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        guard status == .authorized || status == .limited,
              let data = UserDefaults.standard.data(forKey: Self.pendingAssetsKey),
              let entries = try? JSONDecoder().decode([PendingEntry].self, from: data),
              !entries.isEmpty else { return }

        let result = PHAsset.fetchAssets(withLocalIdentifiers: entries.map(\.identifier), options: nil)
        var available: [String: PHAsset] = [:]
        result.enumerateObjects { asset, _, _ in
            available[asset.localIdentifier] = asset
        }
        // Photos fetch results need not follow the saved order.
        for entry in entries {
            guard let asset = available.removeValue(forKey: entry.identifier) else { continue }
            sourceByAssetIdentifier[entry.identifier] = entry.source
            pendingAssets.append(asset)
        }
        savePendingAssets()
    }

    private func savePendingAssets() {
        let entries = pendingAssets.compactMap { asset -> PendingEntry? in
            guard let source = sourceByAssetIdentifier[asset.localIdentifier] else { return nil }
            return PendingEntry(identifier: asset.localIdentifier, source: source)
        }
        guard let data = try? JSONEncoder().encode(entries) else { return }
        UserDefaults.standard.set(data, forKey: Self.pendingAssetsKey)
    }

    func add(_ asset: PHAsset, source: Source) {
        add([asset], source: source)
    }

    func add(_ assets: [PHAsset], source: Source) {
        var identifiers = Set(pendingAssets.map(\.localIdentifier))
        let additions = assets.filter { identifiers.insert($0.localIdentifier).inserted }
        guard !additions.isEmpty else { return }
        for asset in additions {
            sourceByAssetIdentifier[asset.localIdentifier] = source
        }
        // Publish once for the entire selection instead of rebuilding UI per item.
        pendingAssets.append(contentsOf: additions)
        savePendingAssets()
        ActionFeedback.light()
    }

    func undoSwipeDeletion(of identifier: String) -> PHAsset? {
        guard sourceByAssetIdentifier[identifier] == .swipe else { return nil }
        return removePendingAssets([identifier]).first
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
        pendingAssets.removeAll { identifiers.contains($0.localIdentifier) }
        for asset in removed {
            sourceByAssetIdentifier[asset.localIdentifier] = nil
        }
        savePendingAssets()
        ActionFeedback.light()
        return removed
    }

    func clearPendingAssets() {
        pendingAssets.removeAll()
        sourceByAssetIdentifier.removeAll()
        savePendingAssets()
    }

    func deleteAll(
        completion: @escaping (PhotoDeletionResult) -> Void
    ) {
        guard !isDeleting else {
            completion(.cancelled)
            return
        }
        guard !pendingAssets.isEmpty else {
            completion(.success)
            return
        }

        let assetsToDelete = pendingAssets
        let deletedIdentifiers = Set(assetsToDelete.map(\.localIdentifier))
        isDeleting = true
        // Snapshot known sizes before deletion without waiting for resource downloads.
        let deletedBytes = assetsToDelete.reduce(Int64(0)) {
            $0 + (PhotoService.shared.cachedMediaFileSize(asset: $1) ?? 0)
        }
        PhotoService.shared.delete(assets: assetsToDelete) { result in
            Task { @MainActor in
                self.isDeleting = false
                if case .success = result {
                    self.confirmedDeletedIdentifiers.formUnion(deletedIdentifiers)
                    self.deletedMediaCount += assetsToDelete.count
                    self.deletedMediaBytes += deletedBytes
                    UserDefaults.standard.set(
                        self.deletedMediaCount,
                        forKey: Self.deletedMediaCountKey
                    )
                    UserDefaults.standard.set(
                        self.deletedMediaBytes,
                        forKey: Self.deletedMediaBytesKey
                    )
                    self.pendingAssets.removeAll { deletedIdentifiers.contains($0.localIdentifier) }
                    for identifier in deletedIdentifiers {
                        self.sourceByAssetIdentifier[identifier] = nil
                    }
                    self.savePendingAssets()
                    ActionFeedback.success()
                }
                completion(result)
            }
        }
    }
}
