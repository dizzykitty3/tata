import Combine
import Photos
import SwiftUI

struct CategoriesView: View {
    @AppStorage(MediaAction.showUnavailableKey) private var showUnavailable = false

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject var model: CategoriesViewModel

    @ObservedObject var deletionManager: DeletionManager
    @Binding var isShowingPendingDeletions: Bool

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
                        onThisDaySection
                        cleanupSection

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
        }
        .onAppear { model.loadIfNeeded() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { model.loadIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            model.loadIfNeeded()
        }
    }

    private var cleanupSection: some View {
        Section("Cleanup") {
            ForEach(CleanupCategory.allCases) { category in
                if let items = model.cleanup[category] {
                    NavigationLink {
                        if category.minimumBytes != nil {
                            LargeMediaView(category: category, candidates: items,
                                           generation: model.cleanupGeneration, deletionManager: deletionManager)
                        } else {
                            MediaGridView(assets: items, title: category.rawValue,
                                          deletionManager: deletionManager, deletionSource: .category)
                        }
                    } label: {
                        CleanupRow(category: category)
                    }
                    .listRowInsets(.vertical, 8)
                }
            }
        }
    }

    private var onThisDaySection: some View {
        Section {
            let items = model.onThisDay
            if items.isEmpty {
                HStack(spacing: 12) {
                    Image(systemName: "calendar")
                        .font(.title2)
                        .foregroundStyle(.tint)
                        .frame(width: 76, height: 44)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("On This Day")
                            .font(.body.weight(.semibold))
                        Text("No photos or videos to review from this day in past years. Check back tomorrow.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                NavigationLink {
                    MediaGridView(
                        assets: items,
                        title: "On This Day",
                        deletionManager: deletionManager,
                        deletionSource: .category
                    )
                } label: {
                    CategoryMediaRow(title: "On This Day", assets: items, deletionManager: deletionManager)
                }
            }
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

private struct CleanupRow: View {
    let category: CleanupCategory

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: category.symbol)
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 76, height: 44)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(category.rawValue)
                    .font(.body.weight(.semibold))
                if let detail = category.detail {
                    Text(detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + 76 + 12 }
    }
}
