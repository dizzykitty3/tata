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
    @AppStorage(MediaAction.skipKey) private var showSkip = false
    @AppStorage(MediaAction.hiddenStorageKey) private var hiddenActions = MediaAction.defaultHiddenActions

    @StateObject private var playbackControl = MediaPlaybackControl()
    @AppStorage("tapToHideMediaUI") private var tapToHideMediaUI = true
    @AppStorage("showLibraryProgress") private var showLibraryProgress = false
    @AppStorage("showScopedProgress") private var showScopedProgress = true
    @State private var isSwipeUIHidden = false
    @State private var showsHistory = false
    @State private var isShowingPendingDeletions = false

    var body: some View {
        SwipeView(model: swipeModel, playbackControl: playbackControl, isUIHidden: $isSwipeUIHidden,
                  showPending: { isShowingPendingDeletions = true })
            .overlay(alignment: .bottom) {
                VStack(spacing: 10) {
                    if swipeModel.current != nil, swipeModel.isScoped ? showScopedProgress : showLibraryProgress {
                        SwipeProgress(reviewed: swipeModel.reviewedCount, total: swipeModel.reviewTotal)
                    }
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
            .sheet(isPresented: $showsHistory) {
                SwipeHistoryView(model: swipeModel)
                    .presentationDetents([.medium, .large])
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
        MediaAction.visibleActions(order: actionOrder, hidden: hiddenActions, showSkip: showSkip).filter { action in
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
        case .favorite, .share, .skip:
            return swipeModel.current != nil
        case .undo:
            return !swipeModel.history.isEmpty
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
        HStack(spacing: 12) {
            groupedActions
            if showUnavailable || swipeActionIsAvailable(.pendingDeletions) {
                Group {
                    if swipeActionIsAvailable(.pendingDeletions) {
                        swipeAction(.pendingDeletions)
                    } else {
                        UnavailableMediaActionButton(action: .pendingDeletions)
                    }
                }
                .fixedSize(horizontal: true, vertical: false)
                .glassEffect(.regular.interactive(), in: .capsule)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var groupedActions: some View {
        if !availableSwipeActions.isEmpty || showsRefreshSuggestion {
            let buttons = HStack(spacing: 0) {
                ForEach(availableSwipeActions) { action in
                    if swipeActionIsAvailable(action) {
                        swipeAction(action)
                    } else {
                        UnavailableMediaActionButton(action: action)
                    }
                }
                refreshSuggestion
            }
            ViewThatFits(in: .horizontal) {
                buttons.fixedSize(horizontal: true, vertical: false)
                ScrollView(.horizontal) { buttons }
                    .scrollIndicators(.hidden)
                    .frame(height: ActionButtonLayout.height)
            }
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
            if let step = swipeModel.history.last {
                Button {
                    if !showsHistory { swipeModel.swipeActions.send(.undo) }
                } label: {
                    Image(systemName: "arrow.uturn.backward")
                        .font(.title3)
                        .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
                        .contentShape(Rectangle())
                }
                .simultaneousGesture(LongPressGesture().onEnded { _ in
                    showsHistory = true
                })
                .accessibilityLabel(step.kind.undoLabel)
                .accessibilityHint("Touch and hold to review recent swipes.")
                .accessibilityAction(named: "Show Swipe History") { showsHistory = true }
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
        case .skip:
            Button { swipeModel.swipeActions.send(.skip) } label: {
                Image(systemName: action.symbol)
                    .font(.title3)
                    .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Skip")
            .accessibilityHint("Move on without keeping or marking this item for deletion.")
        case .delete:
            Button { swipeModel.swipeActions.send(.delete) } label: {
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

private struct SwipeHistoryView: View {
    @ObservedObject var model: SwipeViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(model.history.reversed().enumerated()), id: \.element.id) { offset, step in
                        Button {
                            model.undo(through: step.id)
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                ImageView(asset: step.asset, targetSize: CGSize(width: 160, height: 160), contentMode: .fill)
                                    .frame(width: 52, height: 52)
                                    .clipShape(.rect(cornerRadius: 8))
                                VStack(alignment: .leading) {
                                    Text(step.kind.rawValue)
                                    if let date = step.asset.creationDate {
                                        Text(date.formatted(date: .numeric, time: .shortened))
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                                Text("Undo ×\(offset + 1)")
                                    .foregroundStyle(.tint)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text("Choose a swipe to undo it and all newer swipes.")
                }
            }
            .navigationTitle("Swipe History")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
