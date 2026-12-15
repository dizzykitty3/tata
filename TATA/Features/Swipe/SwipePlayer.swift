import Combine
import SwiftUI
import Photos

struct SwipeScope: Identifiable {
    let id = UUID()
    let title: String
    let model: SwipeViewModel
}

struct SwipePlayer: View {
    @ObservedObject var swipeModel: SwipeViewModel
    @ObservedObject var deletionManager: DeletionManager
    var showsRefreshSuggestion = false
    var dismissRefreshSuggestion: () -> Void = {}

    @AppStorage(MediaAction.storageKey) private var actionOrder = MediaAction.defaultOrder
    @AppStorage(MediaAction.showUnavailableKey) private var showUnavailable = false
    @AppStorage(MediaAction.hiddenStorageKey) private var hiddenActions = ""

    @StateObject private var playbackControl = MediaPlaybackControl()
    @AppStorage("tapToHideMediaUI") private var tapToHideMediaUI = true
    @State private var isSwipeUIHidden = false
    @State private var isShowingPendingDeletions = false

    var body: some View {
        SwipeView(model: swipeModel, playbackControl: playbackControl, isUIHidden: $isSwipeUIHidden)
            .overlay(alignment: .bottom) {
                VStack(spacing: 20) {
                    if let asset = swipeModel.current,
                       asset.mediaType == .video,
                       playbackControl.videoAssetIdentifier == asset.localIdentifier,
                       let player = playbackControl.videoPlayer {
                        VideoControlsRow(player: player) { swipeActions }
                            .id(ObjectIdentifier(player))
                    } else {
                        swipeActions
                    }
                }
                .padding(.bottom, 16)
                .mediaChromeHidden(tapToHideMediaUI && isSwipeUIHidden)
            }
            .toolbar(tapToHideMediaUI && isSwipeUIHidden ? .hidden : .visible, for: .tabBar)
            .toolbar(tapToHideMediaUI && isSwipeUIHidden ? .hidden : .automatic, for: .navigationBar)
            .onChange(of: tapToHideMediaUI) { _, enabled in
                if !enabled { isSwipeUIHidden = false }
            }
            .sheet(isPresented: $isShowingPendingDeletions) {
                PendingDeletionSheet(deletionManager: deletionManager)
            }
    }

    @ViewBuilder
    private var refreshSuggestion: some View {
        if showsRefreshSuggestion {
            Button {
                ActionFeedback.light()
                dismissRefreshSuggestion()
                swipeModel.returnToLatest()
            } label: {
                Text("Back to Latest")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(height: ActionButtonLayout.height)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Back to Latest")
            .accessibilityHint("Returns to the newest media in Swipe")
            .transition(.opacity)
        }
    }

    private var availableSwipeActions: [MediaAction] {
        MediaAction.visibleActions(order: actionOrder, hidden: hiddenActions).filter { action in
            if action == .removeFromPendingDeletions { return false }
            if action == .undo { return swipeActionIsAvailable(action) }
            return showUnavailable || swipeActionIsAvailable(action)
        }
    }

    private func swipeActionIsAvailable(_ action: MediaAction) -> Bool {
        switch action {
        case .playback, .mute:
            guard let asset = swipeModel.current else { return false }
            return asset.mediaType == .video || asset.mediaSubtypes.contains(.photoLive)
        case .favorite, .share:
            return swipeModel.current != nil
        case .undo:
            return swipeModel.undoableAsset != nil
        case .pendingDeletions:
            return !deletionManager.pendingAssets.isEmpty
        case .delete:
            return swipeModel.current != nil
        case .removeFromPendingDeletions:
            return false
        }
    }

    @ViewBuilder
    private var swipeActions: some View {
        if !availableSwipeActions.isEmpty || showsRefreshSuggestion {
            HStack(spacing: 0) {
                ForEach(availableSwipeActions) { action in
                    if swipeActionIsAvailable(action) {
                        swipeAction(action)
                    } else {
                        UnavailableMediaActionButton(action: action)
                    }
                }
                refreshSuggestion
            }
            .buttonStyle(.plain)
            .foregroundStyle(.primary)
            .padding(.horizontal, 6)
            .glassEffect(.regular.interactive(), in: .capsule)
        }
    }

    @ViewBuilder
    private func swipeAction(_ action: MediaAction) -> some View {
        switch action {
        case .playback:
            if let asset = swipeModel.current,
               asset.mediaType == .video || asset.mediaSubtypes.contains(.photoLive) {
                MediaPlaybackButton(control: playbackControl)
            }
        case .mute:
            MediaMuteButton()
        case .favorite:
            if let asset = swipeModel.current { MediaFavoriteButton(asset: asset) }
        case .share:
            if let asset = swipeModel.current {
                MediaShareButton(asset: asset)
                    .accessibilityLabel("Share Current Media")
            }
        case .undo:
            if swipeModel.undoableAsset != nil {
                Button { swipeModel.deletionActions.send(.undo) } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.title3)
                        .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Undo Last Deletion")
            }
        case .pendingDeletions:
            if !deletionManager.pendingAssets.isEmpty {
                Button {
                    ActionFeedback.light()
                    isShowingPendingDeletions = true
                } label: {
                    PendingDeletionCountLabel(count: deletionManager.pendingAssets.count)
                            .monospacedDigit()
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 14)
                        .frame(height: ActionButtonLayout.height)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("View Pending Deletions")
                    .accessibilityValue("\(deletionManager.pendingAssets.count) items")
            }
        case .delete:
            Button { swipeModel.deletionActions.send(.delete) } label: {
                    Image(systemName: MediaAction.delete.symbol)
                    .font(.title3)
                    .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Delete Current Media")
        case .removeFromPendingDeletions:
            EmptyView()
        }
    }
}
