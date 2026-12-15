import Combine
import Foundation
import Photos

nonisolated enum TimelineGrouping: String, CaseIterable, Identifiable {
    case hour
    case date
    case week
    case month
    case year

    static let storageKey = "timelineGrouping"

    var id: String {
        rawValue
    }

    var title: String {
        rawValue.capitalized
    }
}

nonisolated struct TimelineMediaPeriod: Identifiable {
    let date: Date
    let assets: [PHAsset]

    var id: Date {
        date
    }

    var photoCount: Int {
        assets.filter { $0.mediaType == .image }.count
    }

    var videoCount: Int {
        assets.filter { $0.mediaType == .video }.count
    }
}

nonisolated struct TimelineMediaSection: Identifiable {
    let date: Date
    let periods: [TimelineMediaPeriod]

    var id: Date {
        date
    }
}

@MainActor
final class TimelineViewModel: ObservableObject {
    @Published private(set) var sections: [TimelineMediaSection] = []

    @Published private(set) var isLoading = true
    private var sourceAssets: [PHAsset]?
    private let kept: KeptMediaFilter
    private var filteredRevision: Int?
    private var loadedRevision: Int?
    private var loadedGrouping: TimelineGrouping?
    private var loading: Task<Void, Never>?

    init(kept: KeptMediaFilter) {
        self.kept = kept
    }

    func replace(with assets: [PHAsset]) {
        loading?.cancel()
        sourceAssets = assets
        loadedRevision = PhotoLibraryRevision.shared.value
        loadedGrouping = nil
        sections = []
        isLoading = true
    }

    func loadIfNeeded(grouping: TimelineGrouping) {
        let revision = PhotoLibraryRevision.shared.value
        if loadedRevision != revision { sourceAssets = nil }
        else if loadedGrouping == grouping, filteredRevision == kept.visibleRevision { return }

        loading?.cancel()
        loadedRevision = revision
        loadedGrouping = grouping
        filteredRevision = kept.visibleRevision
        isLoading = true
        let cached = sourceAssets
        let excluded = kept.excludedIdentifiers
        loading = Task { [weak self] in
            let result = await Self.group(cached, excluding: excluded, by: grouping)
            guard !Task.isCancelled, let self else { return }
            self.sourceAssets = result.assets
            self.sections = result.sections
            self.isLoading = false
        }
    }

    @concurrent private static func group(
        _ cached: [PHAsset]?, excluding excluded: Set<String>, by grouping: TimelineGrouping
    ) async -> (assets: [PHAsset], sections: [TimelineMediaSection]) {
        let assets = cached ?? PhotoService.fetchAssetSnapshot()
        let calendar = Calendar.current
        var assetsByPeriod: [Date: [PHAsset]] = [:]
        for asset in assets {
            if Task.isCancelled { return ([], []) }
            guard excluded.isEmpty || !excluded.contains(asset.localIdentifier),
                  let date = asset.creationDate else { continue }
            let start = periodStart(for: date, grouping: grouping, calendar: calendar)
            assetsByPeriod[start, default: []].append(asset)
        }
        let periods = assetsByPeriod.map { TimelineMediaPeriod(date: $0.key, assets: $0.value) }
        let periodsBySection = Dictionary(
            grouping: periods,
            by: { sectionStart(for: $0.date, grouping: grouping, calendar: calendar) }
        )

        let sections = periodsBySection.map { date, periods in
            TimelineMediaSection(
                date: date,
                periods: periods.sorted { $0.date > $1.date }
            )
        }
        .sorted { $0.date > $1.date }
        return (assets, sections)
    }

    nonisolated private static func periodStart(
        for date: Date,
        grouping: TimelineGrouping,
        calendar: Calendar
    ) -> Date {
        switch grouping {
        case .hour:
            calendar.dateInterval(of: .hour, for: date)?.start ?? date
        case .year:
            calendar.dateInterval(of: .year, for: date)?.start ?? date
        case .date:
            calendar.startOfDay(for: date)
        case .week:
            calendar.dateInterval(of: .weekOfYear, for: date)?.start
                ?? calendar.startOfDay(for: date)
        case .month:
            calendar.dateInterval(of: .month, for: date)?.start
                ?? calendar.startOfDay(for: date)
        }
    }

    nonisolated private static func sectionStart(
        for date: Date,
        grouping: TimelineGrouping,
        calendar: Calendar
    ) -> Date {
        switch grouping {
        case .hour:
            calendar.startOfDay(for: date)
        case .year:
            calendar.dateInterval(of: .era, for: date)?.start ?? date
        case .date, .week:
            calendar.dateInterval(of: .month, for: date)?.start ?? date
        case .month:
            calendar.dateInterval(of: .year, for: date)?.start ?? date
        }
    }
}
