import SwiftUI
import Photos

struct SwipeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("tapToHideMediaUI") private var tapToHideMediaUI = true
    @Binding var isUIHidden: Bool
    @StateObject private var confirmation = FavoriteDeletionConfirmation()
    private enum DragAxis {
        case horizontal
        case vertical
    }

    private let swipeThreshold: CGFloat = 30
    private let transitionDuration: Double = 0.2

    @ObservedObject
    var model: SwipeViewModel
    var playbackControl: MediaPlaybackControl? = nil
    let showPending: () -> Void

    @AppStorage("autoplayLivePhotos")
    private var autoplayLivePhotos = true

    @AppStorage("autoplayVideos")
    private var autoplayVideos = true

    @State private var offset: CGSize = .zero
    @State private var dragAxis: DragAxis?

    @State private var isTransitioning = false
    @State private var settlingDirection: CGSize = .zero
    @State private var returningAsset: PHAsset?

    private var transitionAnimation: Animation {
        .timingCurve(0.22, 1, 0.36, 1, duration: transitionDuration)
    }

    private var direction: CGSize { isTransitioning ? settlingDirection : offset }

    private var isReversing: Bool {
        dragAxis == .horizontal && direction.width > 0 && model.previous != nil
    }

    private var isAdvancing: Bool {
        model.current != nil && (
            (dragAxis == .horizontal && direction.width < 0)
                || (dragAxis == .vertical && direction.height < 0)
        )
    }

    private func progress(in size: CGSize) -> CGFloat {
        let distance = dragAxis == .vertical ? -offset.height : abs(offset.width)
        let extent = dragAxis == .vertical ? size.height : size.width
        return min(max(distance / max(extent, 1), 0), 1)
    }

    init(model: SwipeViewModel, playbackControl: MediaPlaybackControl? = nil,
         isUIHidden: Binding<Bool> = .constant(false), showPending: @escaping () -> Void) {
        self.showPending = showPending
        self._isUIHidden = isUIHidden
        self.model = model
        self.playbackControl = playbackControl
    }

    var body: some View {
        GeometryReader { safeAreaProxy in
            GeometryReader { proxy in
                let progress = progress(in: proxy.size)
                let shrinksCurrent = isReversing || (isAdvancing && dragAxis == .vertical)
                ZStack {
                    Color(uiColor: .systemBackground)

                    if let next = model.next {
                        MediaView(asset: next, showsPlaybackButton: false, targetSize: PhotoService.browsingImageSize)
                            .id(next.localIdentifier)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .scaleEffect(reduceMotion ? 1 : 0.8 + 0.2 * progress, anchor: .center)
                            .opacity(isAdvancing ? Double(progress) : 0)
                            .allowsHitTesting(false)
                    }

                    Group {
                        if let current = model.current {
                            MediaView(
                                asset: current,
                                showsPlaybackButton: true,
                                playsAnimatedImages: true,
                                autoplaysLivePhoto: autoplayLivePhotos,
                                autoplaysVideo: autoplayVideos,
                                playbackControl: playbackControl,
                                targetSize: current.mediaType == .image ? PHImageManagerMaximumSize : PhotoService.browsingImageSize
                            )
                            .id(current.localIdentifier)
                        } else if model.isComplete {
                            ReviewSummary(model: model, showPending: showPending)
                                .padding(.bottom, ActionButtonLayout.height + 24)
                        } else if model.isScoped {
                            ContentUnavailableView(
                                "Review Complete",
                                systemImage: "checkmark.circle",
                                description: Text("No more items to review here. Tap Done to return to the grid.")
                            )
                        } else {
                            ContentUnavailableView(
                                "No Media",
                                systemImage: "photo.on.rectangle.angled",
                                description: Text(
                                    model.previous == nil
                                        ? "Your photo library doesn't contain any media."
                                        : "You've reached the end of your media."
                                )
                            )
                        }
                    }
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .scaleEffect(!reduceMotion && shrinksCurrent ? 1 - 0.2 * progress : 1, anchor: .center)
                    .opacity(isReversing || (reduceMotion && isAdvancing) ? Double(1 - progress) : 1)
                    .offset(!reduceMotion && isAdvancing ? offset : .zero)
                    .scaleEffect(!reduceMotion && returningAsset != nil ? 0.8 : 1)
                    .opacity(returningAsset == nil ? 1 : 0)
                    .zIndex(1)

                    if let previous = model.previous {
                        MediaView(asset: previous, showsPlaybackButton: false, targetSize: PhotoService.browsingImageSize)
                            .id(previous.localIdentifier)
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .offset(x: reduceMotion ? 0 : -proxy.size.width * (1 - progress))
                            .opacity(isReversing ? (reduceMotion ? Double(progress) : 1) : 0)
                            .allowsHitTesting(false)
                            .zIndex(2)
                    }

                    if let returningAsset {
                        MediaView(
                            asset: returningAsset,
                            showsPlaybackButton: false,
                            targetSize: returningAsset.mediaType == .image
                                ? PHImageManagerMaximumSize : PhotoService.browsingImageSize
                        )
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .allowsHitTesting(false)
                        .transition(
                            reduceMotion ? .opacity
                                : .scale(scale: 0.8).combined(with: .offset(y: -proxy.size.height))
                        )
                        .zIndex(3)
                    }
                }
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .contentShape(Rectangle())
                .gesture(dragGesture(in: proxy.size))
                .hiddenMediaZoom(enabled: tapToHideMediaUI && isUIHidden, assetID: model.current?.localIdentifier)
                .onTapGesture {
                    guard model.current != nil, tapToHideMediaUI, !isTransitioning else { return }
                    isUIHidden.toggle()
                }
                .onReceive(model.deletionActions) { action in
                    guard !isTransitioning else { return }
                    switch action {
                    case .delete: requestDeletion(in: proxy.size)
                    case .undo: undoDecision()
                    }
                }
            }
            .mediaSafeArea(normalEdges: .vertical)
            .overlay(alignment: .topLeading) {
                if let asset = model.current {
                    MediaInfoOverlay(asset: asset)
                        .padding(.top, safeAreaProxy.safeAreaInsets.top + 6)
                        .padding(.leading, 16)
                        .mediaChromeHidden(tapToHideMediaUI && isUIHidden)
                }
            }
        }
        .favoriteDeletionConfirmation(confirmation)
    }

    private func dragGesture(in size: CGSize) -> SingleFingerDrag {
        SingleFingerDrag(enabled: !model.isComplete && !(tapToHideMediaUI && isUIHidden)) { translation in
            guard !isTransitioning else { return }
            if dragAxis == nil {
                let x = abs(translation.width)
                let y = abs(translation.height)
                guard max(x, y) > 8 else { return }
                dragAxis = x >= y ? .horizontal : .vertical
            }
            switch dragAxis {
            case .horizontal:
                let x = translation.width
                guard (x > 0 && model.previous != nil) || (x < 0 && model.current != nil) else {
                    offset = .zero
                    return
                }
                offset = CGSize(width: min(max(x, -size.width), size.width), height: 0)
            case .vertical:
                // Downward drags have no assigned action or media transform.
                offset = model.current == nil ? .zero : CGSize(
                    width: 0,
                    height: max(min(translation.height, 0), -size.height)
                )
            case nil:
                break
            }
        } ended: { translation in
            guard !isTransitioning else { return }
            if dragAxis == .vertical, translation.height < -swipeThreshold, model.current != nil {
                requestDeletion(in: size)
            } else if dragAxis == .horizontal, translation.width < -swipeThreshold, model.current != nil {
                complete(to: CGSize(width: -size.width, height: 0), action: model.moveNext)
            } else if dragAxis == .horizontal, translation.width > swipeThreshold, model.previous != nil {
                complete(to: CGSize(width: size.width, height: 0), action: model.movePrevious)
            } else {
                complete(to: .zero, action: {})
            }
        } cancelled: {
            guard !isTransitioning else { return }
            offset = .zero
            dragAxis = nil
        }
    }

    private func requestDeletion(in size: CGSize) {
        guard let asset = model.current else { return }
        confirmation.request(assets: [asset], onRequiresConfirmation: {
            withAnimation(.easeOut(duration: transitionDuration)) {
                offset = .zero
                dragAxis = nil
            }
        }) {
            guard model.current?.localIdentifier == asset.localIdentifier, !isTransitioning else { return }
            dragAxis = .vertical
            offset.width = 0
            if offset.height == 0 { offset.height = -1 }
            complete(to: CGSize(width: 0, height: -size.height)) {
                guard model.current?.localIdentifier == asset.localIdentifier else { return }
                model.markCurrentForDeletion()
            }
        }
    }

    private func undoDecision() {
        guard let step = model.history.last else { return }
        if reduceMotion || step.kind == .keep {
            model.undo(through: step.id)
            return
        }
        let asset = step.asset
        isTransitioning = true
        offset = .zero
        dragAxis = nil
        withAnimation(transitionAnimation, completionCriteria: .removed) {
            returningAsset = asset
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                model.undo(through: step.id)
                returningAsset = nil
                isTransitioning = false
            }
        }
    }

    private func complete(to destination: CGSize, action: @escaping () -> Void) {
        settlingDirection = offset
        isTransitioning = true
        withAnimation(
            transitionAnimation,
            completionCriteria: .removed
        ) {
            offset = destination
        } completion: {
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                action()
                offset = .zero
                dragAxis = nil
                isTransitioning = false
            }
        }
    }
}

#Preview {
    ContentView()
}
