import SwiftUI

enum MediaAction: String, CaseIterable, Identifiable {
    case playback, mute, favorite, share, undo, skip, delete, pendingDeletions
    case removeFromPendingDeletions

    static let skipKey = "showSwipeSkip"
    static let showUnavailableKey = "showUnavailableMediaActions"
    static let defaultHiddenActions = MediaAction.delete.rawValue
    static let hiddenStorageKey = "hiddenMediaActions"

    var isRequired: Bool { self == .playback || self == .pendingDeletions }

    func isVisible(hidden: String, showSkip: Bool = false) -> Bool {
        if self == .skip { return showSkip }
        return self == .removeFromPendingDeletions || isRequired || !hidden.split(separator: ",").contains(Substring(rawValue))
    }

    static func visibleActions(order: String, hidden: String, showSkip: Bool = false) -> [MediaAction] {
        ordered(order).filter { $0.isVisible(hidden: hidden, showSkip: showSkip) }
    }

    static let storageKey = "mediaActionOrder"
    static let defaultOrder = allCases.filter { $0 != .pendingDeletions }.map(\.rawValue).joined(separator: ",")

    var id: String { rawValue }

    var title: String {
        switch self {
        case .playback: "Play / Pause"
        case .mute: "Mute / Unmute"
        case .favorite: "Favorite"
        case .share: "Share"
        case .skip: "Skip"
        case .undo: "Undo"
        case .delete: "Delete"
        case .pendingDeletions: "View Pending Deletions"
        case .removeFromPendingDeletions: "Remove from Pending Deletions"
        }
    }

    var symbol: String {
        switch self {
        case .playback: "playpause"
        case .mute: "speaker.slash"
        case .favorite: "heart"
        case .share: "square.and.arrow.up"
        case .skip: "forward.end"
        case .undo: "arrow.uturn.backward"
        case .delete: "trash"
        case .pendingDeletions: "trash.circle"
        case .removeFromPendingDeletions: "minus.circle"
        }
    }

    static func ordered(_ stored: String) -> [MediaAction] {
        var result: [MediaAction] = []
        for value in stored.split(separator: ",") {
            if let action = MediaAction(rawValue: String(value)), !result.contains(action) {
                result.append(action)
            }
        }
        if !result.contains(.mute), let playbackIndex = result.firstIndex(of: .playback) {
            result.insert(.mute, at: playbackIndex + 1)
        }
        return (result + allCases.filter { !result.contains($0) }).filter { $0 != .pendingDeletions }
    }
}

struct MediaActionOrderView: View {
    @EnvironmentObject private var blockingAction: BlockingActionController
    @AppStorage(MediaAction.storageKey) private var storedOrder = MediaAction.defaultOrder

    @AppStorage(MediaAction.skipKey) private var showSkip = false
    @AppStorage(MediaAction.hiddenStorageKey) private var hiddenActions = MediaAction.defaultHiddenActions

    @AppStorage(MediaAction.showUnavailableKey) private var showUnavailable = false

    @State private var isConfirmingRestoreDefaults = false

    private var configurableActions: [MediaAction] {
        MediaAction.ordered(storedOrder).filter { $0 != .removeFromPendingDeletions }
    }

    var body: some View {
        List {
            Section {
                ForEach(configurableActions) { action in
                    Toggle(isOn: Binding(
                        get: { action.isVisible(hidden: hiddenActions, showSkip: showSkip) },
                        set: { isVisible in
                            ActionFeedback.light()
                            if action == .skip {
                                showSkip = isVisible
                                return
                            }
                            var hidden = Set(hiddenActions.split(separator: ",").map(String.init))
                            if isVisible || action.isRequired {
                                hidden.remove(action.rawValue)
                            } else {
                                hidden.insert(action.rawValue)
                            }
                            hiddenActions = hidden.sorted().joined(separator: ",")
                        }
                    )) {
                        Label(action.title, systemImage: action.symbol)
                    }
                    .disabled(action.isRequired)
                }
                .onMove { source, destination in
                    ActionFeedback.light()
                    var actions = configurableActions
                    actions.move(fromOffsets: source, toOffset: destination)
                    storedOrder = actions.map(\.rawValue).joined(separator: ",")
                }
            } footer: {
                Text("Touch and hold a row to reorder.")
            }

            Section {
                Toggle("Show Unavailable Buttons", isOn: $showUnavailable)
            }

            Section {
                Button("Restore Defaults") {
                    ActionFeedback.light()
                    isConfirmingRestoreDefaults = true
                }
                .foregroundStyle(.blue)
                .confirmationDialog(
                    "Restore Default Action Buttons?",
                    isPresented: $isConfirmingRestoreDefaults,
                    titleVisibility: .hidden
                ) {
                    Button("Restore Defaults", role: .destructive) {
                        ActionFeedback.light()
                        blockingAction.run(message: "Restoring Defaults…") {
                            storedOrder = MediaAction.defaultOrder
                            hiddenActions = MediaAction.defaultHiddenActions
                            showSkip = false
                            showUnavailable = false
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This will restore the default buttons and their order. Unavailable buttons will be hidden.")
                }
            }
        }
        .navigationTitle("Action Buttons")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct UnavailableMediaActionButton: View {
    let action: MediaAction

    var body: some View {
        Button {} label: {
            if action == .pendingDeletions {
                PendingDeletionCountLabel(count: 0)
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 14)
                    .frame(height: ActionButtonLayout.height)
            } else {
                Image(systemName: action == .playback ? "play.fill" : action.symbol)
                    .font(.title3)
                    .frame(width: ActionButtonLayout.height, height: ActionButtonLayout.height)
            }
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .disabled(true)
        .accessibilityLabel(action.title)
    }
}
