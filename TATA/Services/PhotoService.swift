import Foundation
import Photos
import UIKit
import AVFoundation

enum PhotoDeletionResult {
    case success
    case cancelled
    case failure
}

final class PhotoService {
    static let shared = PhotoService()

    private let manager = PHCachingImageManager()
    private var cachedAssets: [PHAsset] = []
    private let imageCache = NSCache<NSString, UIImage>()
    private let videoCache = NSCache<NSString, AVAsset>()
    private let fileSizeCache = NSCache<NSString, NSNumber>()

    static let browsingImageSize = CGSize(width: 1600, height: 1600)

    private init() {
        imageCache.totalCostLimit = 96 * 1024 * 1024
    }

    nonisolated static func fetchAssets() -> PHFetchResult<PHAsset> {
        let options = PHFetchOptions()
        options.sortDescriptors = [
            NSSortDescriptor(key: "creationDate", ascending: false)
        ]

        return PHAsset.fetchAssets(with: options)
    }

    nonisolated static func fetchAssetSnapshot() -> [PHAsset] {
        let result = fetchAssets()
        return (0..<result.count).map { result.object(at: $0) }
    }

    nonisolated static func fetchAlbumSnapshot() -> [MediaAlbum] {
        let collections = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .any,
            options: nil
        )
        let options = PHFetchOptions()
        options.sortDescriptors = [
            NSSortDescriptor(key: "creationDate", ascending: false)
        ]

        return (0..<collections.count).compactMap { index in
            let collection = collections.object(at: index)
            let assets = PHAsset.fetchAssets(in: collection, options: options)
            let snapshot = (0..<assets.count).map(assets.object(at:))

            guard !snapshot.isEmpty else {
                return nil
            }

            return MediaAlbum(collection: collection, assets: snapshot)
        }
        .sorted {
            $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    func cachedImage(asset: PHAsset, size: CGSize) -> UIImage? {
        let cacheKey = "\(asset.localIdentifier)-\(size.width)x\(size.height)" as NSString
        return imageCache.object(forKey: cacheKey)
    }

    @discardableResult
    func requestImage(
        asset: PHAsset,
        size: CGSize,
        completion: @escaping (UIImage?) -> Void
    ) -> PHImageRequestID? {
        let cacheKey = "\(asset.localIdentifier)-\(size.width)x\(size.height)" as NSString

        if let image = imageCache.object(forKey: cacheKey) {
            completion(image)
            return nil
        }

        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        return manager.requestImage(
            for: asset,
            targetSize: size,
            contentMode: .aspectFit,
            options: options
        ) { image, _ in
            if size == PHImageManagerMaximumSize, let image {
                // Keep full-resolution images local to the displayed view so they
                // cannot evict the previews used for swipe transitions.
                image.prepareForDisplay { prepared in completion(prepared ?? image) }
                return
            }
            if let image {
                self.imageCache.setObject(image, forKey: cacheKey, cost: (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0))
            }
            completion(image)
        }
    }

    func cancelImageRequest(_ requestID: PHImageRequestID) {
        manager.cancelImageRequest(requestID)
    }

    func requestLivePhoto(
        asset: PHAsset,
        completion: @escaping (PHLivePhoto?) -> Void
    ) {
        let options = PHLivePhotoRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.isNetworkAccessAllowed = true

        manager.requestLivePhoto(
            for: asset,
            targetSize: CGSize(width: 1200, height: 1200),
            contentMode: .aspectFit,
            options: options
        ) { livePhoto, _ in
            completion(livePhoto)
        }
    }

    func requestVideo(
        asset: PHAsset,
        completion: @escaping (AVAsset?) -> Void
    ) {
        let cacheKey = asset.localIdentifier as NSString

        if let avAsset = videoCache.object(forKey: cacheKey) {
            completion(avAsset)
            return
        }

        let options = PHVideoRequestOptions()
        options.deliveryMode = .automatic
        options.isNetworkAccessAllowed = true

        manager.requestAVAsset(
            forVideo: asset,
            options: options
        ) { avAsset, _, _ in
            if let avAsset {
                self.videoCache.setObject(avAsset, forKey: cacheKey)
            }
            completion(avAsset)
        }
    }

    func cachedMediaFileSize(asset: PHAsset) -> Int64? {
        let key = "\(asset.localIdentifier)-\(asset.modificationDate?.timeIntervalSince1970 ?? 0)" as NSString
        return fileSizeCache.object(forKey: key)?.int64Value
    }

    /// Counts the current media representation, including both parts of a Live Photo.
    func mediaFileSize(asset: PHAsset, allowNetwork: Bool = true) async throws -> Int64 {
        try Task.checkCancellation()
        let cacheKey = "\(asset.localIdentifier)-\(asset.modificationDate?.timeIntervalSince1970 ?? 0)" as NSString
        if let cached = fileSizeCache.object(forKey: cacheKey) {
            return cached.int64Value
        }
        let total = try await Self.measureSize(of: asset, allowNetwork: allowNetwork)
        try Task.checkCancellation()
        fileSizeCache.setObject(NSNumber(value: total), forKey: cacheKey)
        return total
    }

    @concurrent private static func measureSize(of asset: PHAsset, allowNetwork: Bool) async throws -> Int64 {
        try Task.checkCancellation()
        let resources = PHAssetResource.assetResources(for: asset)
        var selected: [PHAssetResource] = []

        if asset.mediaType == .video {
            if let video = resources.first(where: { $0.type == .fullSizeVideo })
                ?? resources.first(where: { $0.type == .video }) {
                selected.append(video)
            }
        } else {
            if let photo = resources.first(where: { $0.type == .fullSizePhoto })
                ?? resources.first(where: { $0.type == .photo }) {
                selected.append(photo)
            }
            if asset.mediaSubtypes.contains(.photoLive) {
                guard let video = resources.first(where: { $0.type == .fullSizePairedVideo })
                    ?? resources.first(where: { $0.type == .pairedVideo }) else {
                    throw CocoaError(.fileReadNoSuchFile)
                }
                selected.append(video)
            }
        }

        guard !selected.isEmpty else {
            throw CocoaError(.fileReadNoSuchFile)
        }
        var total: Int64 = 0
        for resource in selected {
            try Task.checkCancellation()
            if #available(iOS 27, *), let bytes = resource.dataSize {
                total += Int64(bytes)
            } else {
                total += try await resourceFileSize(resource, allowNetwork: allowNetwork)
            }
        }
        return total
    }

    /// Streams byte counts without retaining media data; cancellation stops the request.
    nonisolated private static func resourceFileSize(_ resource: PHAssetResource, allowNetwork: Bool) async throws -> Int64 {
        let counts = AsyncThrowingStream<Int, Error> { continuation in
            let options = PHAssetResourceRequestOptions()
            options.isNetworkAccessAllowed = allowNetwork
            let resourceManager = PHAssetResourceManager.default()
            let requestID = resourceManager.requestData(
                for: resource,
                options: options,
                dataReceivedHandler: { data in
                    continuation.yield(data.count)
                },
                completionHandler: { error in
                    if let error {
                        continuation.finish(throwing: error)
                    } else {
                        continuation.finish()
                    }
                }
            )
            continuation.onTermination = { termination in
                if case .cancelled = termination {
                    resourceManager.cancelDataRequest(requestID)
                }
            }
        }

        var total: Int64 = 0
        for try await count in counts {
            total += Int64(count)
        }
        try Task.checkCancellation()
        return total
    }

    func requestShareFile(
        asset: PHAsset,
        completion: @escaping (URL?) -> Void
    ) {
        guard let resource = shareResource(for: asset) else {
            completion(nil)
            return
        }

        let fileExtension = URL(
            fileURLWithPath: resource.originalFilename
        ).pathExtension
        let fallbackExtension = asset.mediaType == .video ? "mov" : "jpg"
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(
                fileExtension.isEmpty ? fallbackExtension : fileExtension
            )
        let options = PHAssetResourceRequestOptions()
        options.isNetworkAccessAllowed = true

        PHAssetResourceManager.default().writeData(
            for: resource,
            toFile: destination,
            options: options
        ) { error in
            completion(error == nil ? destination : nil)
        }
    }

    func delete(
        assets: [PHAsset],
        completion: @escaping (PhotoDeletionResult) -> Void
    ) {
        PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(assets as NSArray)
        } completionHandler: { success, error in
            if success {
                completion(.success)
            } else if Self.isUserCancelled(error) {
                completion(.cancelled)
            } else {
                completion(.failure)
            }
        }
    }

    private static func isUserCancelled(_ error: Error?) -> Bool {
        guard let error else {
            return false
        }

        if let photosError = error as? PHPhotosError,
           photosError.code == .userCancelled {
            return true
        }

        let nsError = error as NSError
        return nsError.domain == "PHPhotosErrorDomain"
            && nsError.code == PHPhotosError.userCancelled.rawValue
    }

    private func shareResource(for asset: PHAsset) -> PHAssetResource? {
        let resources = PHAssetResource.assetResources(for: asset)

        if asset.mediaType == .video {
            return resources.first { $0.type == .video }
        }

        return resources.first { $0.type == .fullSizePhoto }
            ?? resources.first { $0.type == .photo }
    }

    private var cachedSize = PhotoService.browsingImageSize

    func preload(assets: [PHAsset], size: CGSize) {
        let oldIDs = Set(cachedAssets.map(\.localIdentifier))
        let newIDs = Set(assets.map(\.localIdentifier))
        let options = PHImageRequestOptions()
        options.deliveryMode = .highQualityFormat
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = false
        manager.stopCachingImages(
            for: cachedAssets.filter { size != cachedSize || !newIDs.contains($0.localIdentifier) },
            targetSize: cachedSize,
            contentMode: .aspectFit,
            options: options
        )
        manager.startCachingImages(
            for: assets.filter { size != cachedSize || !oldIDs.contains($0.localIdentifier) },
            targetSize: size,
            contentMode: .aspectFit,
            options: options
        )
        cachedSize = size
        cachedAssets = assets
    }
}
