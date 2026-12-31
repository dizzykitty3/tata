import Photos
import SwiftUI
import UIKit

struct IncludedAlbumsPills: View {
    let asset: PHAsset

    @State private var albumTitles: [String] = []
    @State private var showsAllAlbums = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !albumTitles.isEmpty {
                ForEach(displayedTitles, id: \.self) { title in
                    Text("Included in \(title)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Color(uiColor: .systemGray).opacity(0.55),
                            in: Capsule()
                        )
                }

                if albumTitles.count > 2, !showsAllAlbums {
                    Button {
                        ActionFeedback.light()
                        showsAllAlbums = true
                    } label: {
                        Text("…")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                Color(uiColor: .systemGray).opacity(0.55),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Show all included albums")
                }
            }
        }
        .padding(.top, albumTitles.isEmpty ? 0 : 6)
        .task(id: asset.localIdentifier) {
            let titles = await Task.detached(priority: .userInitiated) {
                let albums = PHAssetCollection.fetchAssetCollectionsContaining(
                    asset, with: .album, options: nil
                )
                return (0..<albums.count).compactMap { albums.object(at: $0).localizedTitle }
            }.value
            guard !Task.isCancelled else { return }
            albumTitles = titles
            showsAllAlbums = false
        }
    }

    private var displayedTitles: [String] {
        showsAllAlbums ? albumTitles : Array(albumTitles.prefix(2))
    }
}

struct MediaShareButton: View {
    let asset: PHAsset

    @State private var sharedMedia: SharedMedia?
    @State private var isPreparingShare = false

    var body: some View {
        Button {
            ActionFeedback.light()
            prepareShare()
        } label: {
            Image(systemName: "square.and.arrow.up")
                .font(.title3)
                .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .disabled(isPreparingShare)
        .accessibilityLabel("Share Media")
        .sheet(item: $sharedMedia) { media in
            ActivityShareSheet(fileURL: media.fileURL) {
                try? FileManager.default.removeItem(at: media.fileURL)
                sharedMedia = nil
            }
        }
    }

    private func prepareShare() {
        isPreparingShare = true
        PhotoService.shared.requestShareFile(asset: asset) { fileURL in
            isPreparingShare = false

            if let fileURL {
                sharedMedia = SharedMedia(fileURL: fileURL)
            }
        }
    }
}

struct MediaPendingDeletionButton: View {
    @StateObject private var confirmation = FavoriteDeletionConfirmation()
    let asset: PHAsset
    let deletionManager: DeletionManager
    let source: DeletionManager.Source
    let dismiss: () -> Void

    var body: some View {
        Button {
            confirmation.request(assets: [asset]) {
                deletionManager.add(asset, source: source)
                dismiss()
            }
        } label: {
            Image(systemName: "trash")
                .font(.title3)
                .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
        .accessibilityLabel("Move to Pending Deletions")
        .favoriteDeletionConfirmation(confirmation)
    }
}

struct MediaDetailActionBar: View {
    @AppStorage(MediaAction.storageKey) private var actionOrder = MediaAction.defaultOrder
    @AppStorage(MediaAction.showUnavailableKey) private var showUnavailable = false
    @AppStorage(MediaAction.hiddenStorageKey) private var hiddenActions = MediaAction.defaultHiddenActions

    let asset: PHAsset
    let deletionManager: DeletionManager?
    let deletionSource: DeletionManager.Source?
    var removeFromPendingDeletions: (() -> Void)? = nil
    let dismiss: () -> Void

    private var availableActions: [MediaAction] {
        MediaAction.visibleActions(order: actionOrder, hidden: hiddenActions, showSkip: false).filter { action in
            if action == .removeFromPendingDeletions { return detailActionIsAvailable(action) }
            return showUnavailable || detailActionIsAvailable(action)
        }
    }

    private func detailActionIsAvailable(_ action: MediaAction) -> Bool {
        switch action {
        case .mute: return asset.mediaType == .video || asset.mediaSubtypes.contains(.photoLive)
        case .favorite, .share: return true
        case .delete: return deletionManager != nil && deletionSource != nil
        case .removeFromPendingDeletions: return removeFromPendingDeletions != nil
        default: return false
        }
    }

    var body: some View {
        if !availableActions.isEmpty {
            HStack(spacing: 0) {
                ForEach(availableActions) { action in
                    if !detailActionIsAvailable(action) {
                        UnavailableMediaActionButton(action: action)
                    } else {
                        detailAction(action)
                    }
                }
            }
            .padding(.horizontal, 6)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    @ViewBuilder
    private func detailAction(_ action: MediaAction) -> some View {
        switch action {
        case .mute:
            MediaMuteButton()
        case .favorite:
            MediaFavoriteButton(asset: asset)
        case .share:
            MediaShareButton(asset: asset)
        case .delete:
            if let deletionManager, let deletionSource {
                MediaPendingDeletionButton(
                    asset: asset,
                    deletionManager: deletionManager,
                    source: deletionSource,
                    dismiss: dismiss
                )
            }
        case .removeFromPendingDeletions:
            if let removeFromPendingDeletions {
                let action = MediaAction.removeFromPendingDeletions
                Button(action: removeFromPendingDeletions) {
                    Image(systemName: action.symbol)
                        .font(.title3)
                        .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(action.title)
            }
        default:
            EmptyView()
        }
    }
}

struct MediaPhotoPreviewSheet: View {
    @AppStorage("tapToHideMediaUI") private var tapToHideMediaUI = true
    @State private var isUIHidden = false

    let asset: PHAsset
    let deletionManager: DeletionManager?
    let deletionSource: DeletionManager.Source?
    let removeFromPendingDeletions: (() -> Void)?

    @Environment(\.dismiss) private var dismiss

    init(
        asset: PHAsset,
        deletionManager: DeletionManager? = nil,
        deletionSource: DeletionManager.Source? = nil,
        removeFromPendingDeletions: (() -> Void)? = nil
    ) {
        self.asset = asset
        self.deletionManager = deletionManager
        self.deletionSource = deletionSource
        self.removeFromPendingDeletions = removeFromPendingDeletions
    }

    var body: some View {
        ZStack {
            MediaView(
                asset: asset,
                playsAnimatedImages: true,
                targetSize: PHImageManagerMaximumSize,
                contentMode: .fit
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
            .hiddenMediaZoom(enabled: tapToHideMediaUI && isUIHidden, assetID: asset.localIdentifier)
            .onTapGesture { if tapToHideMediaUI { isUIHidden.toggle() } }
            .mediaSafeArea()

            VStack {
                HStack {
                    MediaInfoOverlay(asset: asset)
                    Spacer()
                }
                .padding(.top, 12)
                .padding(.leading, 16)

                Spacer()

                MediaDetailActionBar(
                    asset: asset,
                    deletionManager: deletionManager,
                    deletionSource: deletionSource,
                    removeFromPendingDeletions: removeFromPendingDeletions,
                    dismiss: { dismiss() }
                )
                    .padding(.bottom, 16)
            }
            .mediaChromeHidden(tapToHideMediaUI && isUIHidden)
        }
        .navigationTitle("Photo")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct SharedMedia: Identifiable {
    let id = UUID()
    let fileURL: URL
}

struct ActivityShareSheet: UIViewControllerRepresentable {
    let fileURL: URL
    let completion: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let controller = UIActivityViewController(
            activityItems: [fileURL],
            applicationActivities: nil
        )
        controller.completionWithItemsHandler = { _, _, _, _ in
            completion()
        }
        return controller
    }

    func updateUIViewController(
        _ uiViewController: UIActivityViewController,
        context: Context
    ) {}
}

struct QuickInfoVisibility: DynamicProperty {
    @AppStorage("quickInfoShowsDate") var date = true
    @AppStorage("quickInfoShowsFileDetails") var fileDetails = true
    @AppStorage("quickInfoShowsMutedStatus") var mutedStatus = true
    @AppStorage("quickInfoShowsAlbums") var albums = true
}

struct MediaInfoOverlay: View {
    static let preferenceKey = "showQuickInfo"

    @AppStorage(Self.preferenceKey) private var showQuickInfo = true
    let asset: PHAsset

    var body: some View {
        if showQuickInfo {
            MediaInfoContent(asset: asset)
        }
    }
}

private struct MediaInfoContent: View {
    private var visibility = QuickInfoVisibility()
    private var datePreferences = QuickInfoDatePreferences()
    let asset: PHAsset

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var muteController = MediaPlaybackMuteController.shared

    private var showsMutedPill: Bool {
        visibility.mutedStatus && (asset.mediaType == .video || asset.mediaSubtypes.contains(.photoLive))
            && muteController.shouldMuteNewPlayback
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            // The album group supplies spacing only when it contains pills.
            VStack(alignment: .leading, spacing: 0) {
                if visibility.date, let date = asset.creationDate {
                    Text(datePreferences.display(date))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .systemGray).opacity(0.55), in: Capsule())
                        .padding(.bottom, 6)
                }

                if visibility.fileDetails {
                    MediaMetadataPill(asset: asset)
                }

                if showsMutedPill {
                    Text("Muted")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            Color(uiColor: .systemGray).opacity(0.55),
                            in: Capsule()
                        )
                        .padding(.top, 6)
                        .transition(.opacity)
                }

                if visibility.albums {
                    IncludedAlbumsPills(asset: asset)
                }
            }
            .id(asset.localIdentifier)
            .transition(.opacity)
        }
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.2),
            value: asset.localIdentifier
        )
        .animation(
            reduceMotion ? nil : .easeInOut(duration: 0.2),
            value: showsMutedPill
        )
    }
}

private struct MediaMetadataPill: View {
    let asset: PHAsset

    @State private var fileSize: Int64?
    @State private var fileFormat: String?
    @State private var isLoadingSize = true

    var body: some View {
        CrossfadeText(text: metadataText)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Color(uiColor: .systemGray).opacity(0.55),
                in: Capsule()
            )

            .task(id: asset.localIdentifier) {
                fileSize = nil
                fileFormat = nil
                isLoadingSize = true
                defer { isLoadingSize = false }
                do {
                    try await Task.sleep(for: .milliseconds(250))
                    let format = await Task.detached(priority: .userInitiated) {
                        MediaFileFormatting.format(for: asset)
                    }.value
                    try Task.checkCancellation()
                    fileFormat = format
                    let size = try await PhotoService.shared.mediaFileSize(asset: asset)
                    try Task.checkCancellation()
                    fileSize = size
                } catch {
                    // Show an unavailable placeholder when the resource cannot be read.
                }
            }
    }

    private var metadataText: String {
        let size = fileSize.map(MediaFileFormatting.size) ?? (isLoadingSize ? "…" : "—")
        var components = [size]
        if let fileFormat { components.append(fileFormat) }
        return components.joined(separator: " ")
    }


}
