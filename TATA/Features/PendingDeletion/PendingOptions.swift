import Photos

struct PendingOptions: Equatable {
    enum Filter: String, CaseIterable {
        case all = "All Media"
        case photos = "Photos"
        case live = "Live Photos"
        case videos = "Videos"
        case screenshots = "Screenshots"
        case recordings = "Screen Recordings"
    }

    enum Order: String, CaseIterable {
        case added = "First Added"
        case recent = "Last Added"
        case newest = "Newest Captured"
        case oldest = "Oldest Captured"
        case largest = "Largest First"
        case smallest = "Smallest First"

        var usesSize: Bool { self == .largest || self == .smallest }
    }

    var filter: Filter = .all
    var favoritesOnly = false
    var order: Order = .added
    var filtered: Bool { filter != .all || favoritesOnly }

    func matches(_ asset: PHAsset, favorites: Set<String>? = nil) -> Bool {
        if favoritesOnly, !(favorites?.contains(asset.localIdentifier) ?? asset.isFavorite) { return false }
        switch filter {
        case .all: return true
        case .photos: return asset.mediaType == .image
        case .live: return asset.mediaSubtypes.contains(.photoLive)
        case .videos: return asset.mediaType == .video
        case .screenshots: return asset.mediaSubtypes.contains(.photoScreenshot)
        case .recordings: return asset.mediaSubtypes.contains(.videoScreenRecording)
        }
    }

    func sorted(_ items: [PHAsset], sizes: [String: Int64]) -> [PHAsset] {
        switch order {
        case .added: return items
        case .recent: return items.reversed()
        case .newest, .oldest:
            return items.sorted {
                precedes($0.creationDate, $1.creationDate, ascending: order == .oldest)
            }
        case .largest, .smallest:
            return items.sorted {
                precedes(sizes[$0.localIdentifier], sizes[$1.localIdentifier], ascending: order == .smallest)
            }
        }
    }

    // Unknown values stay last in either direction. Ties retain queue order.
    private func precedes<T: Comparable>(_ lhs: T?, _ rhs: T?, ascending: Bool) -> Bool {
        guard let lhs else { return false }
        guard let rhs else { return true }
        return ascending ? lhs < rhs : lhs > rhs
    }
}

nonisolated struct PendingFavoritesRequest: Equatable {
    let revision: Int
    let identifiers: [String]

    @concurrent func load() async -> Set<String> {
        let result = PHAsset.fetchAssets(withLocalIdentifiers: identifiers, options: nil)
        var favorites = Set<String>()
        for index in 0..<result.count {
            if Task.isCancelled { break }
            let asset = result.object(at: index)
            if asset.isFavorite { favorites.insert(asset.localIdentifier) }
        }
        return favorites
    }
}
