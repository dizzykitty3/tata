import Combine
import SwiftUI
import Photos

struct TimelineView: View {
    @AppStorage(MediaAction.showUnavailableKey) private var showUnavailable = false

    @ObservedObject var model: TimelineViewModel
    @ObservedObject var deletionManager: DeletionManager
    @Binding var isShowingPendingDeletions: Bool

    @AppStorage(TimelineGrouping.storageKey)
    private var timelineGrouping = TimelineGrouping.date.rawValue

    private var grouping: TimelineGrouping {
        TimelineGrouping(rawValue: timelineGrouping) ?? .date
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Group {
                    if model.isLoading {
                        ProgressView("Loading Timeline…")
                    } else if model.sections.isEmpty {
                        ContentUnavailableView(
                            "No Media",
                            systemImage: "calendar.badge.exclamationmark",
                            description: Text(
                                "Your photo library doesn't contain media with a date."
                            )
                        )
                    } else {
                        List {
                            ForEach(model.sections) { section in
                                Section(sectionTitle(for: section)) {
                                    ForEach(section.periods) { period in
                                        if period.assets.isEmpty {
                                            TimelineRow(period: period, grouping: grouping, deletionManager: deletionManager)
                                        } else {
                                            NavigationLink {
                                                MediaGridView(
                                                    assets: period.assets,
                                                    title: periodTitle(for: period),
                                                    deletionManager: deletionManager,
                                                    deletionSource: .date
                                                )
                                            } label: {
                                                TimelineRow(
                                                    period: period,
                                                    grouping: grouping,
                                                    deletionManager: deletionManager
                                                )
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .listStyle(.insetGrouped)
                        .onAppear { model.loadIfNeeded(grouping: grouping) }
                    }
                }

                if showUnavailable || !deletionManager.pendingAssets.isEmpty {
                    Button {
                        ActionFeedback.light()
                        isShowingPendingDeletions = true
                    } label: {
                        PendingDeletionCountLabel(count: deletionManager.pendingAssets.count)
                            .monospacedDigit()
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: ActionButtonLayout.height)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular.interactive(), in: .capsule)
                    .buttonBorderShape(.capsule)
                    .disabled(deletionManager.pendingAssets.isEmpty)
                    .accessibilityLabel("View Pending Deletions")
                    .accessibilityValue("\(deletionManager.pendingAssets.count) items")
                    .padding(.bottom, 16)
                }
            }
            .navigationTitle("Timeline")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Timeline Span", selection: $timelineGrouping) {
                            ForEach(TimelineGrouping.allCases) { span in
                                Text(span.title).tag(span.rawValue)
                            }
                        }
                    } label: {
                        Label("Timeline Span", systemImage: "calendar.badge.clock")
                    }
                }
            }
        }
        .onAppear {
            model.loadIfNeeded(grouping: grouping)
        }
        .onChange(of: timelineGrouping) {
            model.loadIfNeeded(grouping: grouping)
        }
    }

    private func sectionTitle(for section: TimelineMediaSection) -> String {
        switch grouping {
        case .hour:
            section.date.formatted(date: .abbreviated, time: .omitted)
        case .year:
            "Years"
        case .date, .week:
            section.date.formatted(.dateTime.year().month(.wide))
        case .month:
            section.date.formatted(.dateTime.year())
        }
    }

    private func periodTitle(for period: TimelineMediaPeriod) -> String {
        switch grouping {
        case .hour:
            period.date.formatted(date: .abbreviated, time: .shortened)
        case .year:
            period.date.formatted(.dateTime.year())
        case .date:
            period.date.formatted(.dateTime.year().month(.wide).day())
        case .week:
            "Week of \(period.date.formatted(.dateTime.month(.wide).day()))"
        case .month:
            period.date.formatted(.dateTime.year().month(.wide))
        }
    }
}

private struct TimelineRow: View {
    let period: TimelineMediaPeriod
    let grouping: TimelineGrouping
    @ObservedObject var deletionManager: DeletionManager

    private let calendar = Calendar.autoupdatingCurrent

    var body: some View {
        HStack(spacing: 12) {
            if period.assets.isEmpty {
                Image(systemName: "checkmark.circle")
                    .font(.title)
                    .foregroundStyle(.green)
                    .frame(width: 76, height: 64)
            } else {
                TimelineMediaCollage(assets: Array(period.assets.prefix(3)))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(dayTitle)
                    .font(.body.weight(.semibold))

                if let subtitle {
                    Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                }

                if let reviewed = period.reviewedCount(using: deletionManager), reviewed > 0 {
                    if reviewed == period.total {
                        Label("All reviewed", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        MediaCountText(text: "\(reviewed.formatted()) of \(period.total.formatted()) reviewed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        ProgressView(value: Double(reviewed), total: Double(period.total))
                    }
                } else {
                    MediaCountText(text: mediaSummary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 4)
    }

    private var dayTitle: String {
        switch grouping {
        case .hour:
            return period.date.formatted(date: .omitted, time: .shortened)
        case .year:
            return period.date.formatted(.dateTime.year())
        case .date:
            if calendar.isDateInToday(period.date) {
                return "Today"
            }

            if calendar.isDateInYesterday(period.date) {
                return "Yesterday"
            }

            return period.date.formatted(.dateTime.month(.abbreviated).day())
        case .week:
            return "Week of \(period.date.formatted(.dateTime.month(.abbreviated).day()))"
        case .month:
            return period.date.formatted(.dateTime.month(.wide))
        }
    }

    private var subtitle: String? {
        switch grouping {
        case .hour, .year:
            return nil
        case .date:
            return period.date.formatted(.dateTime.weekday(.wide).day())
        case .week:
            guard let endDate = calendar.date(
                byAdding: .day,
                value: 6,
                to: period.date
            ) else {
                return nil
            }
            return "\(period.date.formatted(.dateTime.month(.abbreviated).day())) – \(endDate.formatted(.dateTime.month(.abbreviated).day()))"
        case .month:
            return period.date.formatted(.dateTime.year())
        }
    }

    private var mediaSummary: String {
        var components: [String] = []
        var photoCount = 0
        var videoCount = 0
        for asset in period.assets where !deletionManager.isPending(asset) {
            if asset.mediaType == .image { photoCount += 1 }
            if asset.mediaType == .video { videoCount += 1 }
        }

        if photoCount > 0 {
            components.append("\(photoCount) photos")
        }

        if videoCount > 0 {
            components.append("\(videoCount) videos")
        }

        return components.isEmpty ? "No media" : components.joined(separator: " · ")
    }
}

private struct TimelineMediaCollage: View {
    let assets: [PHAsset]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(assets, id: \.localIdentifier) { asset in
                MediaView(
                    asset: asset,
                    targetSize: CGSize(width: 240, height: 240),
                    contentMode: .fill
                )
                .frame(width: 24, height: 64)
                .clipped()
            }
        }
        .frame(width: 76, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

struct MediaGridView: View {
    @EnvironmentObject private var library: SwipeViewModel
    @StateObject private var confirmation = FavoriteDeletionConfirmation()
    let assets: [PHAsset]
    let title: String
    @ObservedObject var deletionManager: DeletionManager
    let deletionSource: DeletionManager.Source
    var fileSizes: [String: Int64] = [:]

    @State private var isSelecting = false
    @State private var selectedAssetIdentifiers = Set<String>()
    @State private var selectedPhoto: DatePhoto?

    var body: some View {
        let visible = visibleAssets
        ZStack(alignment: .bottom) {
            AdaptiveMediaGrid {
                ForEach(visible, id: \.localIdentifier) { asset in
                    TimelineGridCell(
                        asset: asset,
                        isSelecting: isSelecting,
                        isSelected: selectedAssetIdentifiers.contains(
                            asset.localIdentifier
                        ),
                        deletionManager: deletionManager,
                        deletionSource: deletionSource
                    ) {
                        toggleSelection(for: asset)
                    } previewAction: {
                        selectedPhoto = DatePhoto(asset: asset)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        if let size = fileSizes[asset.localIdentifier] {
                            Text(MediaFileFormatting.size(size))
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.6), in: .capsule)
                                .padding(5)
                                .allowsHitTesting(false)
                        }
                    }
                }
            }
            .contentMargins(.bottom, ActionButtonLayout.height + 32, for: .scrollContent)

            if visible.isEmpty {
                ContentUnavailableView(
                    "No Media to Review", systemImage: "photo.on.rectangle",
                    description: Text("Go back to choose another group or review Pending Deletions.")
                )
            }

            if isSelecting {
                Button(role: .destructive) {
                    moveSelectionToPendingDeletions()
                } label: {
                    MediaDeletionLabel(
                        assets: selectedAssets,
                        actionName: "Move to Pending Deletions"
                    )
                    .padding(.horizontal, 18)
                    .frame(height: ActionButtonLayout.height)
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.tint(.red).interactive(), in: .capsule)
                .buttonBorderShape(.capsule)
                .tint(.red)
                .foregroundStyle(.white)
                .disabled(selectedAssetIdentifiers.isEmpty)
                .padding(.bottom, 16)
            } else if !visible.isEmpty {
                Button {
                    library.scopeRequests.send((title, assets))
                } label: {
                    Label("Start Swipe", systemImage: "hand.draw")
                        .labelStyle(.titleAndIcon)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .frame(minHeight: ActionButtonLayout.height)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .glassEffect(.regular.interactive(), in: .capsule)
                .padding(.bottom, 16)
            }
        }
        .favoriteDeletionConfirmation(confirmation)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(isSelecting ? "Done" : "Select") {
                    isSelecting.toggle()
                    if !isSelecting {
                        selectedAssetIdentifiers.removeAll()
                    }
                }
            }
        }
        .sheet(item: $selectedPhoto) { photo in
            NavigationStack {
                MediaPhotoPreviewSheet(
                    asset: photo.asset,
                    deletionManager: deletionManager,
                    deletionSource: deletionSource
                )
            }
        }
    }

    private var visibleAssets: [PHAsset] {
        let excluded = library.gridExclusions
        guard !deletionManager.pendingAssets.isEmpty || !excluded.isEmpty else { return assets }
        return assets.filter { !deletionManager.isPending($0) && !excluded.contains($0.localIdentifier) }
    }

    private var selectedAssets: [PHAsset] {
        visibleAssets.filter {
            selectedAssetIdentifiers.contains($0.localIdentifier)
        }
    }

    private func toggleSelection(for asset: PHAsset) {
        guard isSelecting else {
            return
        }

        if !selectedAssetIdentifiers.insert(asset.localIdentifier).inserted {
            selectedAssetIdentifiers.remove(asset.localIdentifier)
        }
    }

    private func moveSelectionToPendingDeletions() {
        let assets = selectedAssets
        confirmation.request(assets: assets) {
            deletionManager.add(assets, source: deletionSource)
            selectedAssetIdentifiers.removeAll()
            isSelecting = false
        }
    }

}

private struct TimelineGridCell: View {
    let asset: PHAsset
    let isSelecting: Bool
    let isSelected: Bool
    let deletionManager: DeletionManager
    let deletionSource: DeletionManager.Source
    let action: () -> Void
    let previewAction: () -> Void

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                mediaContent(in: proxy)

                if isSelecting {
                    Button(action: action) {
                        hitTarget(in: proxy)
                    }
                    .buttonStyle(.plain)
                } else if isStaticPhoto {
                    Button(action: previewAction) {
                        hitTarget(in: proxy)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private var isStaticPhoto: Bool {
        asset.mediaType == .image
            && !asset.mediaSubtypes.contains(.photoLive)
    }

    private func mediaContent(in proxy: GeometryProxy) -> some View {
        MediaView(
            asset: asset,
            showsPlaybackButton: !isSelecting,
            targetSize: CGSize(width: 600, height: 600),
            contentMode: .fill,
            deletionManager: deletionManager,
            deletionSource: deletionSource
        )
        .frame(width: proxy.size.width, height: proxy.size.height)
        .clipped()
        .overlay {
            if isSelecting {
                Color.accentColor.opacity(isSelected ? 0.25 : 0)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isSelecting {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? Color.accentColor : .white)
                    .shadow(radius: 2)
                    .padding(8)
            }
        }
    }

    private func hitTarget(in proxy: GeometryProxy) -> some View {
        Rectangle()
            .fill(.clear)
            .frame(width: proxy.size.width, height: proxy.size.height)
            .contentShape(Rectangle())
    }
}

private struct DatePhoto: Identifiable {
    let asset: PHAsset

    var id: String {
        asset.localIdentifier
    }
}

#Preview {
    ContentView()
}
