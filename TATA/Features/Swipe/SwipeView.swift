import SwiftUI
import Photos

struct SwipeView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("tapToHideMediaUI") private var tapToHideMediaUI = true
    @Binding var isUIHidden: Bool
    @StateObject private var confirmation = FavoriteDeletionConfirmation()
    @Environment(\.displayScale) private var displayScale
    @State private var drag = SwipeGesture()
    @State private var settledID: String?
    @State private var transition: Transition?

    private enum TransitionAction { case forward, backward, delete, skip }

    private struct Transition {
        let id = UUID()
        let target: String?
        let action: TransitionAction?
        let feedback: Bool
    }

    @ObservedObject
    var model: SwipeViewModel
    var playbackControl: MediaPlaybackControl? = nil
    let showPending: () -> Void

    @AppStorage("autoplayLivePhotos")
    private var autoplayLivePhotos = true

    @AppStorage("autoplayVideos")
    private var autoplayVideos = true

    @State private var offset: CGSize = .zero

    @State private var isTransitioning = false
    @State private var returningAsset: PHAsset?

    private var transitionAnimation: Animation {
        .timingCurve(0.22, 1, 0.36, 1, duration: 0.2)
    }

    private var isReversing: Bool {
        drag.direction == .backward && model.previous != nil
    }

    private var isAdvancing: Bool {
        model.current != nil && (drag.direction == .forward || drag.direction == .delete)
    }

    private func progress(in size: CGSize) -> CGFloat {
        let extent = drag.direction == .delete ? size.height : size.width
        let fraction = drag.distance(offset) / max(1, extent)
        // Give long edges a stronger initial response without reaching the end early.
        let gain = min(2, max(1, extent / 500))
        return min(1, max(0, fraction * (gain - (gain - 1) * fraction)))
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
                let mediaInsets: (PHAsset) -> EdgeInsets = { asset in
                    asset.mediaSubtypes.contains(.photoScreenshot) ? safeAreaProxy.safeAreaInsets : EdgeInsets()
                }
                let previewSize = SwipeGesture.previewSize(in: proxy.size, scale: displayScale)
                let progress = progress(in: proxy.size)
                let shrinksCurrent = isReversing || (isAdvancing && drag.direction == .delete)
                ZStack {
                    Color(uiColor: .systemBackground)

                    if let next = model.next {
                        MediaView(asset: next, showsPlaybackButton: false, targetSize: previewSize)
                            .id(next.localIdentifier)
                            .padding(mediaInsets(next))
                            .frame(width: proxy.size.width, height: proxy.size.height)
                            .scaleEffect(reduceMotion ? 1 : 0.8 + 0.2 * progress, anchor: .center)
                            .opacity(isAdvancing ? Double(progress) : 0)
                            .allowsHitTesting(false)
                    }

                    Group {
                        if let current = model.current {
                            let settled = settledID == current.localIdentifier
                            MediaView(
                                asset: current,
                                showsPlaybackButton: true,
                                playsAnimatedImages: true,
                                autoplaysLivePhoto: autoplayLivePhotos && settled,
                                autoplaysVideo: autoplayVideos && settled,
                                playbackControl: playbackControl,
                                targetSize: current.mediaType == .image ? PHImageManagerMaximumSize : previewSize
                            )
                            .environment(\.swipePreview, SwipePreview(size: previewSize, rapid: model.isBrowsingRapidly))
                            .id(current.localIdentifier)
                            .padding(mediaInsets(current))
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
                        MediaView(asset: previous, showsPlaybackButton: false, targetSize: previewSize)
                            .id(previous.localIdentifier)
                            .padding(mediaInsets(previous))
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
                            targetSize: previewSize
                        )
                        .padding(mediaInsets(returningAsset))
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
                .onChange(of: previewSize, initial: true) { _, size in
                    model.updatePreviewSize(size)
                }
                .task(id: model.current?.localIdentifier) {
                    settledID = nil
                    guard let current = model.current,
                          current.mediaType == .video || current.mediaSubtypes.contains(.photoLive) else { return }
                    let id = current.localIdentifier
                    do {
                        try await Task.sleep(for: .milliseconds(model.isBrowsingRapidly ? 360 : 160))
                        try Task.checkCancellation()
                        guard model.current?.localIdentifier == id else { return }
                        settledID = id
                    } catch {}
                }
                .gesture(dragGesture(in: proxy.size))
                .hiddenMediaZoom(enabled: tapToHideMediaUI && isUIHidden, assetID: model.current?.localIdentifier)
                .onTapGesture {
                    guard model.current != nil, tapToHideMediaUI, !isTransitioning else { return }
                    isUIHidden.toggle()
                }
                .onReceive(model.swipeActions) { action in
                    guard !isTransitioning, drag.direction == nil else { return }
                    switch action {
                    case .delete: requestDeletion(in: proxy.size)
                    case .undo: undoDecision()
                    case .skip:
                        guard model.current != nil else { return }
                        ActionFeedback.light()
                        drag.update(CGSize(width: -10, height: 0), in: proxy.size)
                        complete(to: CGSize(width: -proxy.size.width, height: 0), action: .skip, speed: 400)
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

    private func track(_ translation: CGSize, in size: CGSize) {
        // A new pan settles the previous decision immediately. Its old completion becomes a no-op.
        if let transition { finish(transition) }
        guard !isTransitioning, !confirmation.isPresented, !model.isComplete else { return }
        let crossed = drag.crossedThreshold
        drag.update(translation, in: size)
        let travel = max(0, drag.distance(translation))
        switch drag.direction {
        case .delete where model.current != nil:
            if !crossed && drag.crossedThreshold { ActionFeedback.light() }
            offset = CGSize(width: 0, height: -min(travel, size.height))
        case .forward where model.current != nil:
            offset = CGSize(width: -min(travel, size.width), height: 0)
        case .backward where model.previous != nil:
            offset = CGSize(width: min(travel, size.width), height: 0)
        default:
            offset = .zero
        }
    }

    private func dragGesture(in size: CGSize) -> SingleFingerDrag {
        SingleFingerDrag(enabled: !model.isComplete && !(tapToHideMediaUI && isUIHidden)) { translation in
            track(translation, in: size)
        } ended: { translation, velocity in
            track(translation, in: size)
            guard !isTransitioning, !confirmation.isPresented else { return }
            let speed = drag.distance(velocity)
            guard offset != .zero, drag.accepts(translation, velocity: velocity, in: size) else {
                complete(to: .zero, action: nil, speed: speed)
                return
            }
            switch drag.direction {
            case .delete:
                requestDeletion(in: size, speed: speed)
            case .forward:
                complete(to: CGSize(width: -size.width, height: 0), action: .forward, speed: speed)
            case .backward:
                complete(to: CGSize(width: size.width, height: 0), action: .backward, speed: speed)
            case nil: break
            }
        } cancelled: {
            guard !isTransitioning else { return }
            offset = .zero
            drag = SwipeGesture()
        }
    }

    private func requestDeletion(in size: CGSize, speed: CGFloat = 0) {
        guard let asset = model.current else { return }
        let feedback = !drag.crossedThreshold
        confirmation.request(assets: [asset], onRequiresConfirmation: {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.16)) {
                offset = .zero
                drag = SwipeGesture()
            }
        }) {
            guard model.current?.localIdentifier == asset.localIdentifier, !isTransitioning else { return }
            drag.update(CGSize(width: 0, height: -10), in: size)
            complete(to: CGSize(width: 0, height: -size.height), action: .delete, speed: speed, feedback: feedback)
        }
    }

    private func undoDecision() {
        guard let step = model.history.last else { return }
        if reduceMotion || step.kind != .delete {
            model.undo(through: step.id)
            return
        }
        let asset = step.asset
        isTransitioning = true
        offset = .zero
        drag = SwipeGesture()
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

    private func complete(to destination: CGSize, action: TransitionAction?,
                          speed: CGFloat, feedback: Bool = true) {
        let step = Transition(target: model.current?.localIdentifier, action: action, feedback: feedback)
        transition = step
        isTransitioning = true
        guard !reduceMotion, offset != destination else {
            finish(step)
            return
        }
        let duration = SwipeGesture.duration(speed: speed)
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: duration), completionCriteria: .removed) {
            offset = destination
        } completion: {
            finish(step)
        }
    }

    private func finish(_ step: Transition) {
        guard transition?.id == step.id else { return }
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            transition = nil
            if model.current?.localIdentifier == step.target {
                switch step.action {
                case .skip: model.skip()
                case .forward: model.moveNext()
                case .backward: model.movePrevious()
                case .delete: model.markCurrentForDeletion(feedback: step.feedback)
                case nil: break
                }
            }
            offset = .zero
            drag = SwipeGesture()
            isTransitioning = false
        }
    }

}

#Preview {
    ContentView()
}
