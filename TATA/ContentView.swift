import SwiftUI
import Combine
import Photos

struct ContentView: View {
    @State private var session: LibrarySession?
    @State private var failed = false
    @State private var attempt = 0

    var body: some View {
        Group {
            if let session {
                LibraryTabs(session: session)
            } else if failed {
                ContentUnavailableView {
                    Label("Unable to Load Review History", systemImage: "exclamationmark.triangle")
                } actions: {
                    Button("Try Again") { attempt += 1 }
                }
            } else {
                ProgressView("Loading Media Library…")
            }
        }
        .task(id: attempt) {
            guard session == nil else { return }
            failed = false
            do {
                let snapshot = try await LibrarySession.fetch()
                try Task.checkCancellation()
                session = LibrarySession(snapshot)
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

@MainActor
private final class LibrarySession {
    let store: ReviewStore
    let deletion: DeletionManager
    let swipe: SwipeViewModel
    let timeline: TimelineViewModel
    let categories: CategoriesViewModel

    nonisolated struct Snapshot: Sendable {
        let store: ReviewStore
        let kept: Set<String>
        let pending: [(PHAsset, DeletionManager.Source)]
        let assets: [PHAsset]
    }

    @concurrent static func fetch() async throws -> Snapshot {
        let url = URL.applicationSupportDirectory.appending(path: "Reviews.sqlite")
        let store = try ReviewStore(url: url, defaults: .standard)
        let history = try store.snapshot()
        let assets = PhotoService.fetchAssetSnapshot()
        var available = [String: PHAsset]()
        if !history.pending.isEmpty {
            let result = PHAsset.fetchAssets(withLocalIdentifiers: history.pending.map(\.identifier), options: nil)
            result.enumerateObjects { asset, _, _ in
                available[asset.localIdentifier] = asset
            }
        }
        let pending = history.pending.compactMap { entry -> (PHAsset, DeletionManager.Source)? in
            guard let asset = available[entry.identifier],
                  let source = DeletionManager.Source(rawValue: entry.source) else { return nil }
            return (asset, source)
        }
        if PHPhotoLibrary.authorizationStatus(for: .readWrite) == .authorized {
            let missing = history.pending.map(\.identifier).filter { available[$0] == nil }
            if !missing.isEmpty { store.submit(.remove(missing)) }
        }
        return Snapshot(store: store, kept: history.kept, pending: pending, assets: assets)
    }

    init(_ snapshot: Snapshot) {
        store = snapshot.store
        let kept = KeptMediaFilter(store: store, identifiers: snapshot.kept)
        deletion = DeletionManager(store: store, pending: snapshot.pending)
        swipe = SwipeViewModel(deletionManager: deletion, kept: kept, snapshot: snapshot.assets)
        timeline = TimelineViewModel(kept: kept)
        categories = CategoriesViewModel(kept: kept)
        timeline.replace(with: snapshot.assets)
        categories.replace(with: snapshot.assets)
    }
}

private struct LibraryTabs: View {
    let store: ReviewStore

    private enum AppTab: Hashable {
        case swipe
        case date
        case categories
        case settings
    }

    @ObservedObject
    private var deletionManager: DeletionManager

    @ObservedObject
    private var swipeModel: SwipeViewModel

    @ObservedObject
    private var timelineModel: TimelineViewModel

    @ObservedObject
    private var categoriesModel: CategoriesViewModel

    @AppStorage(MediaAction.storageKey) private var actionOrder = MediaAction.defaultOrder
    @AppStorage(MediaAction.showUnavailableKey) private var showUnavailable = false
    @AppStorage(MediaAction.hiddenStorageKey) private var hiddenActions = ""

    @StateObject private var blockingAction = BlockingActionController()

    @StateObject private var playbackControl = MediaPlaybackControl()

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isShowingPendingDeletions = false
    @AppStorage("tapToHideMediaUI") private var tapToHideMediaUI = true
    @State private var isSwipeUIHidden = false

    @State private var selectedTab: AppTab = .swipe
    @State private var isRefreshingMediaLibrary = false
    @State private var shouldSuggestLatestAfterRefresh = false
    @State private var needsRefreshAfterCurrent = false
    @State private var hasCheckedInitialLatestSuggestion = false
    @State private var refreshGeneration = 0
    @State private var showsRefreshSuggestion = false
    @State private var backgroundedAt: Date?

    @AppStorage(UserGuideSheet.hasCompletedStorageKey)
    private var hasCompletedUserGuide = false

    @State private var isShowingUserGuide = false

    @Environment(\.scenePhase)
    private var scenePhase

    init(session: LibrarySession) {
        store = session.store
        deletionManager = session.deletion
        swipeModel = session.swipe
        timelineModel = session.timeline
        categoriesModel = session.categories
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                Tab("Swipe", systemImage: "hand.draw", value: .swipe) {
                    mediaTabContent {
                        // Each tab visit starts a fresh inline playback session.
                        // The shared model keeps the browsing position.
                        if selectedTab == .swipe {
                            SwipeView(model: swipeModel, playbackControl: playbackControl, isUIHidden: $isSwipeUIHidden)
                                .id(refreshGeneration)
                        }
                    }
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
                }

                Tab("Timeline", systemImage: "calendar", value: .date) {
                    mediaTabContent {
                        TimelineView(
                            model: timelineModel,
                            deletionManager: deletionManager,
                            isShowingPendingDeletions: $isShowingPendingDeletions
                        )
                        .id(refreshGeneration)
                    }
                }

                Tab("Categories", systemImage: "square.grid.2x2", value: .categories) {
                    mediaTabContent {
                        CategoriesView(
                            model: categoriesModel,
                            deletionManager: deletionManager,
                            isShowingPendingDeletions: $isShowingPendingDeletions
                        )
                        .id(refreshGeneration)
                    }
                }

                Tab("Settings", systemImage: "gearshape", value: .settings) {
                    SettingsView(
                        deletionManager: deletionManager,
                        presentUserGuide: {
                            isShowingUserGuide = true
                        },
                        clearKeptMediaAndReturnToLatest: swipeModel.clearKeptMediaAndReturnToLatest
                    )
                }
            }
            .tabViewStyle(.sidebarAdaptable)
            .defaultAdaptableTabBarPlacement(.sidebar)
            .disabled(blockingAction.message != nil)
            .accessibilityHidden(blockingAction.message != nil)


        }
        .environmentObject(blockingAction)
        .overlay {
            if let message = blockingAction.message {
                BlockingActionOverlay(message: message)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showsRefreshSuggestion)
        .task(id: showsRefreshSuggestion) {
            guard showsRefreshSuggestion else { return }
            do {
                try await Task.sleep(for: .seconds(5))
                try Task.checkCancellation()
                dismissRefreshSuggestion()
            } catch {}
        }
        .onChange(of: tapToHideMediaUI) { _, enabled in
            if !enabled { isSwipeUIHidden = false }
        }
        .onChange(of: selectedTab) { _, _ in isSwipeUIHidden = false }
        .onChange(of: scenePhase) { _, newPhase in
            handleScenePhaseChange(newPhase)
        }
        .onChange(of: deletionManager.deletedMediaCount) { _, _ in
            refreshMediaLibrary(suggestLatest: false, requiresFreshSnapshot: true)
        }
        .onChange(of: isShowingUserGuide) { _, isShowing in
            if !isShowing { checkInitialLatestSuggestion() }
        }
        .onAppear {
            if !hasCompletedUserGuide {
                isShowingUserGuide = true
            }
            checkInitialLatestSuggestion()
        }
        .sheet(isPresented: $isShowingPendingDeletions) {
            PendingDeletionSheet(deletionManager: deletionManager)
        }
        .sheet(isPresented: $isShowingUserGuide) {
            UserGuideSheet {
                hasCompletedUserGuide = true
            }
            .presentationDetents([.large])
            .presentationDragIndicator(.hidden)
        }
    }

    @ViewBuilder
    private var refreshSuggestion: some View {
        if showsRefreshSuggestion {
            Button {
                ActionFeedback.light()
                dismissRefreshSuggestion()
                selectedTab = .swipe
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

    @ViewBuilder
    private func mediaTabContent<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        if isRefreshingMediaLibrary {
            ProgressView("Refreshing Media Library…")
        } else {
            content()
        }
    }

    private func refreshMediaLibrary(suggestLatest: Bool, requiresFreshSnapshot: Bool = false) {
        shouldSuggestLatestAfterRefresh = shouldSuggestLatestAfterRefresh || suggestLatest
        guard !isRefreshingMediaLibrary else {
            needsRefreshAfterCurrent = needsRefreshAfterCurrent || requiresFreshSnapshot
            return
        }

        isRefreshingMediaLibrary = true
        dismissRefreshSuggestion()

        DispatchQueue.global(qos: .userInitiated).async {
            let assets = PhotoService.fetchAssetSnapshot()

            DispatchQueue.main.async {
                // A deletion may finish after this fetch started. Discard that
                // snapshot and fetch again instead of restoring deleted media.
                if needsRefreshAfterCurrent {
                    needsRefreshAfterCurrent = false
                    isRefreshingMediaLibrary = false
                    refreshMediaLibrary(suggestLatest: false)
                    return
                }
                swipeModel.reset(with: assets)
                timelineModel.replace(with: assets)
                categoriesModel.replace(with: assets)
                refreshGeneration += 1
                isRefreshingMediaLibrary = false

                let suggestLatest = shouldSuggestLatestAfterRefresh
                shouldSuggestLatestAfterRefresh = false
                if suggestLatest && scenePhase == .active && swipeModel.canReturnToLatest {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        showsRefreshSuggestion = true
                    }
                }
            }
        }
    }

    private func handleScenePhaseChange(_ newPhase: ScenePhase) {
        switch newPhase {
        case .background:
            backgroundedAt = .now
            do { try store.flush() }
            catch { NSLog("Unable to save review history: %@", String(describing: error)) }
            dismissRefreshSuggestion()
        case .active:
            checkInitialLatestSuggestion()
            guard let backgroundedAt else {
                return
            }

            self.backgroundedAt = nil
            guard Date.now.timeIntervalSince(backgroundedAt) > 5 * 60 else {
                return
            }

            refreshMediaLibrary(
                suggestLatest: true
            )
        case .inactive:
            break
        @unknown default:
            break
        }
    }

    private func dismissRefreshSuggestion() {
        withAnimation(.easeInOut(duration: 0.2)) {
            showsRefreshSuggestion = false
        }
    }

    private func checkInitialLatestSuggestion() {
        guard !hasCheckedInitialLatestSuggestion,
              scenePhase == .active,
              !isShowingUserGuide else { return }
        hasCheckedInitialLatestSuggestion = true
        showsRefreshSuggestion = swipeModel.canReturnToLatest
    }
}

#Preview {
    ContentView()
}
