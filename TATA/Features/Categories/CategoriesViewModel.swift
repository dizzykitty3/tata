import Combine
import Foundation
import Photos

nonisolated struct OnThisDay: Equatable, Sendable {
    private let calendar: Calendar
    private let start: Date
    private let monthDay: DateComponents

    init(now: Date = .now, timeZone: TimeZone = .current) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
        start = calendar.startOfDay(for: now)
        monthDay = calendar.dateComponents([.month, .day], from: now)
    }

    func matches(_ date: Date?) -> Bool {
        guard let date, date < start else { return false }
        return calendar.dateComponents([.month, .day], from: date) == monthDay
    }
}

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
    @Published private(set) var onThisDay: [PHAsset] = []
    @Published private(set) var albums: [MediaAlbum] = []
    @Published private(set) var mediaTypes: [MediaTypeCategory] = []
    @Published private(set) var isLoading = true

    @Published private(set) var cleanup: [CleanupCategory: [PHAsset]] = [:]
    private(set) var cleanupGeneration = UUID()

    private let kept: KeptMediaFilter
    private var sourceAlbums: [MediaAlbum]?
    private var sourceAssets: [PHAsset]?
    private var loadedDay: OnThisDay?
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
        cleanup = [:]
        onThisDay = []
        albums = []
        mediaTypes = []
        isLoading = true
    }

    func loadIfNeeded() {
        let day = OnThisDay()
        let revision = PhotoLibraryRevision.shared.value
        if loadedRevision != revision {
            sourceAlbums = nil
            sourceAssets = nil
        } else if loadedDay == day, filteredRevision == kept.visibleRevision, loading != nil || !isLoading {
            return
        }

        loading?.cancel()
        loadedDay = day
        loadedRevision = revision
        filteredRevision = kept.visibleRevision
        isLoading = true
        let excluded = kept.excludedIdentifiers
        let cachedAlbums = sourceAlbums
        let cachedAssets = sourceAssets
        loading = Task { [weak self] in
            let result = await Self.group(cachedAssets, albums: cachedAlbums, excluding: excluded, day: day)
            guard !Task.isCancelled, let self else { return }
            self.sourceAlbums = result.originals
            self.sourceAssets = result.assets
            self.albums = result.albums
            self.onThisDay = result.anniversaries
            self.cleanupGeneration = UUID()
            self.cleanup = result.cleanup
            self.mediaTypes = result.types
            self.isLoading = false
            self.loading = nil
        }
    }

    @concurrent private static func group(
        _ cached: [PHAsset]?, albums: [MediaAlbum]?, excluding excluded: Set<String>, day: OnThisDay
    ) async -> (originals: [MediaAlbum], assets: [PHAsset], albums: [MediaAlbum],
                types: [MediaTypeCategory], anniversaries: [PHAsset], cleanup: [CleanupCategory: [PHAsset]]) {
        let originals = albums ?? PhotoService.fetchAlbumSnapshot()
        let assets = cached ?? PhotoService.fetchAssetSnapshot()
        let visible = excluded.isEmpty ? originals : originals.compactMap { album -> MediaAlbum? in
            let items = album.assets.filter { !excluded.contains($0.localIdentifier) }
            return items.isEmpty ? nil : MediaAlbum(collection: album.collection, assets: items)
        }
        let cutoff = CleanupCategory.screenshotCutoff(now: .now, calendar: .current)
        var cleanup: [CleanupCategory: [PHAsset]] = [:]
        var anniversaries: [PHAsset] = []
        var videos: [PHAsset] = []
        var live: [PHAsset] = []
        var others: [PHAsset] = []
        for asset in assets {
            if Task.isCancelled { break }
            guard excluded.isEmpty || !excluded.contains(asset.localIdentifier) else { continue }
            guard asset.mediaType == .image || asset.mediaType == .video else { continue }
            let groups = CleanupCategory.groups(
                type: asset.mediaType, subtypes: asset.mediaSubtypes, duration: asset.duration,
                created: asset.creationDate, cutoff: cutoff, isBurst: asset.burstIdentifier != nil
            )
            for group in groups { cleanup[group, default: []].append(asset) }
            if day.matches(asset.creationDate) { anniversaries.append(asset) }
            if asset.mediaType == .video { videos.append(asset) }
            else if asset.mediaSubtypes.contains(.photoLive) { live.append(asset) }
            else if asset.mediaType == .image { others.append(asset) }
        }
        let types = [
            MediaTypeCategory(title: "Videos", assets: videos),
            MediaTypeCategory(title: "Live Photos", assets: live),
            MediaTypeCategory(title: "Other Media", assets: others)
        ].filter { !$0.assets.isEmpty }
        return (originals, assets, visible, types, anniversaries, cleanup)
    }
}
