import Combine
import Foundation
import Photos

nonisolated struct MediaAlbum: Identifiable {
    let collection: PHAssetCollection
    let assets: [PHAsset]

    var id: String {
        collection.localIdentifier
    }

    var title: String {
        collection.localizedTitle ?? "Untitled Album"
    }

    var photoCount: Int {
        assets.filter { $0.mediaType == .image }.count
    }

    var videoCount: Int {
        assets.filter { $0.mediaType == .video }.count
    }
}

nonisolated struct MediaTypeCategory: Identifiable {
    let title: String
    let assets: [PHAsset]

    var id: String {
        title
    }
}

@MainActor
final class CategoriesViewModel: ObservableObject {
    @Published private(set) var albums: [MediaAlbum] = []
    @Published private(set) var mediaTypes: [MediaTypeCategory] = []
    @Published private(set) var isLoading = true

    private let kept: KeptMediaFilter
    private var sourceAlbums: [MediaAlbum]?
    private var sourceAssets: [PHAsset]?
    private var filteredRevision: Int?
    private var loadedRevision: Int?
    private var loading: Task<Void, Never>?

    init(kept: KeptMediaFilter) {
        self.kept = kept
    }

    func replace(with assets: [PHAsset]) {
        loading?.cancel()
        loading = nil
        loadedRevision = PhotoLibraryRevision.shared.value
        sourceAssets = assets
        sourceAlbums = nil
        albums = []
        mediaTypes = []
        isLoading = true
    }

    func loadIfNeeded() {
        let revision = PhotoLibraryRevision.shared.value
        if loadedRevision != revision {
            sourceAlbums = nil
            sourceAssets = nil
        } else if filteredRevision == kept.visibleRevision, loading != nil || !isLoading {
            return
        }

        loading?.cancel()
        loadedRevision = revision
        filteredRevision = kept.visibleRevision
        isLoading = true
        let excluded = kept.excludedIdentifiers
        let cachedAlbums = sourceAlbums
        let cachedAssets = sourceAssets
        loading = Task { [weak self] in
            let result = await Self.group(cachedAssets, albums: cachedAlbums, excluding: excluded)
            guard !Task.isCancelled, let self else { return }
            self.sourceAlbums = result.originals
            self.sourceAssets = result.assets
            self.albums = result.albums
            self.mediaTypes = result.types
            self.isLoading = false
            self.loading = nil
        }
    }

    @concurrent private static func group(
        _ cached: [PHAsset]?, albums: [MediaAlbum]?, excluding excluded: Set<String>
    ) async -> (originals: [MediaAlbum], assets: [PHAsset], albums: [MediaAlbum], types: [MediaTypeCategory]) {
        let originals = albums ?? PhotoService.fetchAlbumSnapshot()
        let assets = cached ?? PhotoService.fetchAssetSnapshot()
        let visible = excluded.isEmpty ? originals : originals.compactMap { album -> MediaAlbum? in
            let items = album.assets.filter { !excluded.contains($0.localIdentifier) }
            return items.isEmpty ? nil : MediaAlbum(collection: album.collection, assets: items)
        }
        var videos: [PHAsset] = []
        var live: [PHAsset] = []
        var others: [PHAsset] = []
        for asset in assets {
            if Task.isCancelled { break }
            guard excluded.isEmpty || !excluded.contains(asset.localIdentifier) else { continue }
            if asset.mediaType == .video { videos.append(asset) }
            else if asset.mediaSubtypes.contains(.photoLive) { live.append(asset) }
            else if asset.mediaType == .image { others.append(asset) }
        }
        let types = [
            MediaTypeCategory(title: "Videos", assets: videos),
            MediaTypeCategory(title: "Live Photos", assets: live),
            MediaTypeCategory(title: "Other Media", assets: others)
        ].filter { !$0.assets.isEmpty }
        return (originals, assets, visible, types)
    }
}
