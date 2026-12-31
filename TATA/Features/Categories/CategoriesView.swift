import Combine
import Photos
import SwiftUI

struct CategoriesView: View {
    @AppStorage(MediaAction.showUnavailableKey) private var showUnavailable = false

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var model: CategoriesViewModel

    @ObservedObject var deletionManager: DeletionManager
    @Binding var isShowingPendingDeletions: Bool

    private enum Shortcut: Hashable {
        case onThisDay
        case cleanup(CleanupCategory)
    }

    @State private var selectedShortcut: Shortcut?

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                if model.albums.isEmpty, model.mediaTypes.isEmpty {
                    if model.isLoading {
                        ProgressView("Loading Categories…")
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        ContentUnavailableView(
                            "No Categories",
                            systemImage: "square.grid.2x2",
                            description: Text(
                                "Your photo library doesn't contain media or albums."
                            )
                        )
                    }
                } else {
                    List {
                        shortcuts

                        albumSection(
                            title: "Personal Albums",
                            albums: personalAlbums
                        )

                        albumSection(
                            title: "Shared Albums",
                            albums: sharedAlbums
                        )

                        let mediaTypes = model.mediaTypes
                        if !mediaTypes.isEmpty {
                            Section("Media Types") {
                                ForEach(mediaTypes) { category in
                                    NavigationLink {
                                        MediaGridView(
                                            assets: category.assets,
                                            title: category.title,
                                            deletionManager: deletionManager,
                                            deletionSource: .category
                                        )
                                    } label: {
                                        CategoryMediaRow(
                                            title: category.title,
                                            assets: category.assets,
                                            deletionManager: deletionManager
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .onAppear { model.loadIfNeeded() }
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
            .navigationTitle("Categories")
            .navigationDestination(item: $selectedShortcut) { shortcut in
                switch shortcut {
                case .onThisDay:
                    if model.onThisDay.isEmpty {
                        ContentUnavailableView("On This Day", systemImage: "calendar",
                            description: Text("No photos or videos to review from this day in past years. Check back tomorrow."))
                    } else {
                        MediaGridView(assets: model.onThisDay, title: "On This Day",
                                      deletionManager: deletionManager, deletionSource: .category)
                    }
                case .cleanup(let category):
                    let items = model.cleanup[category] ?? []
                    if category.minimumBytes != nil {
                        LargeMediaView(category: category, candidates: items,
                                       generation: model.cleanupGeneration, deletionManager: deletionManager)
                    } else {
                        MediaGridView(assets: items, title: category.rawValue,
                                      deletionManager: deletionManager, deletionSource: .category)
                    }
                }
            }
        }
        .onAppear { model.loadIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.loadIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.loadIfNeeded()
        }
    }

    private var shortcuts: some View {
        Section {
            ScrollView(.horizontal) {
                HStack(spacing: 12) {
                    Button {
                        selectedShortcut = .onThisDay
                    } label: {
                        ShortcutCard(title: "On This Day", symbol: "calendar",
                                     value: model.onThisDay.count.formatted(), color: .yellow)
                    }

                    ForEach(CleanupCategory.allCases) { category in
                        if let items = model.cleanup[category] {
                            Button {
                                selectedShortcut = .cleanup(category)
                            } label: {
                                ShortcutCard(title: category.rawValue, symbol: category.symbol,
                                             value: category.minimumBytes.map { "≥" + MediaFileFormatting.size($0) }
                                                ?? items.count.formatted(),
                                             color: category.cardColor)
                            }
                            .accessibilityHint(category.detail ?? "")
                        }
                    }
                }
                .buttonStyle(.plain)
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
    }

    @ViewBuilder
    private func albumSection(
        title: String,
        albums: [MediaAlbum]
    ) -> some View {
        if !albums.isEmpty {
            Section(title) {
                ForEach(albums) { album in
                    NavigationLink {
                        MediaGridView(
                            assets: album.assets,
                            title: album.title,
                            deletionManager: deletionManager,
                            deletionSource: .category
                        )
                    } label: {
                        CategoryMediaRow(
                            title: album.title,
                            assets: album.assets,
                            deletionManager: deletionManager
                        )
                    }
                }
            }
        }
    }

    private var personalAlbums: [MediaAlbum] {
        model.albums.filter {
            $0.collection.assetCollectionSubtype != .albumCloudShared
        }
    }

    private var sharedAlbums: [MediaAlbum] {
        model.albums.filter {
            $0.collection.assetCollectionSubtype == .albumCloudShared
        }
    }

}

private struct CategoryMediaRow: View {
    let title: String
    let assets: [PHAsset]
    @ObservedObject var deletionManager: DeletionManager

    var body: some View {
        let mediaCount = deletionManager.pendingAssets.isEmpty ? assets.count : assets.count {
            !self.deletionManager.isPending($0)
        }
        HStack(spacing: 12) {
            CategoryMediaCollage(assets: Array(assets.lazy.filter { !self.deletionManager.isPending($0) }.prefix(3)))

            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.body.weight(.semibold))

                MediaCountText(text: "\(mediaCount) \(mediaCount == 1 ? "item" : "items")")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct CategoryMediaCollage: View {
    let assets: [PHAsset]

    var body: some View {
        ZStack {
            Color(uiColor: .tertiarySystemFill)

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
        }
        .frame(width: 76, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

private extension CleanupCategory {
    var cardColor: Color {
        switch self {
        case .largeVideos: .blue
        case .largePhotos: .orange
        case .shortVideos: .purple
        case .oldScreenshots: .teal
        case .screenshots: .green
        case .recordings: .pink
        case .bursts: .indigo
        }
    }
}

private struct ShortcutCard: View {
    let title: String
    let symbol: String
    let value: String
    let color: Color

    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 144
    @ScaledMetric(relativeTo: .subheadline) private var height: CGFloat = 84

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: symbol)
                    .font(.headline)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                Text(value)
                    .font(.footnote.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.black.opacity(0.72))
            }
            Text(title)
                .font(.subheadline.bold())
                .minimumScaleFactor(0.8)
        }
        .lineLimit(1)
        .foregroundStyle(.black.opacity(0.88))
        .padding(.horizontal, 12)
        .frame(width: width, height: height)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(.white)
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(LinearGradient(colors: [color.opacity(0.23), color.opacity(0.46)],
                                             startPoint: .topLeading, endPoint: .bottomTrailing))
                }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }
}
