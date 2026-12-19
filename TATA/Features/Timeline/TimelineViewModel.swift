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

    let total: Int
    let unkept: [PHAsset]?

    init(date: Date, items: [PHAsset], kept: Set<String>?, hideKept: Bool) {
        self.date = date
        total = items.count
        unkept = kept.map { ids in
            ids.isEmpty ? items : items.filter { !ids.contains($0.localIdentifier) }
        }
        assets = hideKept ? unkept ?? items : items
    }

    @MainActor
    func reviewedCount(using manager: DeletionManager) -> Int? {
        guard let unkept else { return nil }
        let pending = manager.pendingAssets.isEmpty ? 0 : unkept.count { manager.isPending($0) }
        return total - unkept.count + pending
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
    private var hidesKept = false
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
        let remember = UserDefaults.standard.bool(forKey: SwipeViewModel.rememberKeptMediaKey)
        let historyRevision = remember ? kept.revision : nil
        let hide = kept.visibleRevision != nil
        if loadedRevision != revision { sourceAssets = nil }
        else if loadedGrouping == grouping, filteredRevision == historyRevision, hidesKept == hide { return }

        loading?.cancel()
        loadedRevision = revision
        loadedGrouping = grouping
        filteredRevision = historyRevision
        hidesKept = hide
        isLoading = true
        let cached = sourceAssets
        let reviewed = remember ? kept.identifiers : nil
        loading = Task { [weak self] in
            let result = await Self.group(cached, kept: reviewed, hideKept: hide, by: grouping)
            guard !Task.isCancelled, let self else { return }
            self.sourceAssets = result.assets
            self.sections = result.sections
            self.isLoading = false
        }
    }

    @concurrent private static func group(
        _ cached: [PHAsset]?, kept: Set<String>?, hideKept: Bool, by grouping: TimelineGrouping
    ) async -> (assets: [PHAsset], sections: [TimelineMediaSection]) {
        let assets = cached ?? PhotoService.fetchAssetSnapshot()
        let calendar = Calendar.current
        var assetsByPeriod: [Date: [PHAsset]] = [:]
        for asset in assets {
            if Task.isCancelled { return ([], []) }
            guard let date = asset.creationDate else { continue }
            let start = periodStart(for: date, grouping: grouping, calendar: calendar)
            assetsByPeriod[start, default: []].append(asset)
        }
        let periods = assetsByPeriod.map {
            TimelineMediaPeriod(date: $0.key, items: $0.value, kept: kept, hideKept: hideKept)
        }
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
