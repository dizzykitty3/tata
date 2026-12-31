import SwiftUI

struct SettingsView: View {
    @ObservedObject var deletionManager: DeletionManager
    let presentUserGuide: () -> Void
    let clearKeptMediaAndReturnToLatest: () async -> Void
    @EnvironmentObject private var blockingAction: BlockingActionController

    @AppStorage(TimelineGrouping.storageKey)
    private var timelineGrouping = TimelineGrouping.date.rawValue

    @ObservedObject private var muteController = MediaPlaybackMuteController.shared

    @AppStorage("autoplayLivePhotos")
    private var autoplayLivePhotos = true

    @AppStorage("autoplayVideos")
    private var autoplayVideos = true

    @AppStorage(FavoriteDeletionConfirmation.settingKey)
    private var confirmBeforeDeletingFavorites = true

    @AppStorage(KeptMediaFilter.enabledKey)
    private var excludeKeptMedia = true

    @AppStorage("tapToHideMediaUI") private var tapToHideMediaUI = true

    @AppStorage("showLibraryProgress") private var showLibraryProgress = false
    @AppStorage("showScopedProgress") private var showScopedProgress = true

    @State private var isConfirmingClearKeptMedia = false

    var body: some View {
        NavigationStack {
            Form {
                NavigationLink("Media") {
                    mediaSettings
                }

                NavigationLink("Browsing History") {
                    browsingHistorySettings
                }

                NavigationLink("Interface") {
                    interfaceSettings
                }

                statsAndAboutSettings
            }
            .navigationTitle("Settings")
        }
    }

    private var mediaSettings: some View {
        Form {
            Section {
                Toggle("Autoplay Live Photos", isOn: $autoplayLivePhotos)

                Toggle("Autoplay Videos", isOn: $autoplayVideos)

                Toggle("Mute by Default", isOn: $muteController.muteByDefault)

            }
            Section {
                Toggle("Confirm Before Deleting Favorites", isOn: $confirmBeforeDeletingFavorites)

            }
            Section {
                Picker("Timeline Span", selection: $timelineGrouping) {
                    ForEach(TimelineGrouping.allCases) { grouping in
                        Text(grouping.title).tag(grouping.rawValue)
                    }
                }
                .pickerStyle(.navigationLink)
            }
        }
        .navigationTitle("Media")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var browsingHistorySettings: some View {
        Form {
            Section {
                Toggle("Hide Kept Media in Timeline and Categories", isOn: $excludeKeptMedia)

                Button("Clear Kept Media & Return to Latest") {
                    ActionFeedback.light()
                    isConfirmingClearKeptMedia = true
                }
                .confirmationDialog(
                    "Clear Kept Media & Return to Latest?",
                    isPresented: $isConfirmingClearKeptMedia,
                    titleVisibility: .hidden
                ) {
                    Button("Clear History & Return to Latest", role: .destructive) {
                        ActionFeedback.light()
                        blockingAction.run(message: "Clearing Kept Media…") {
                            await clearKeptMediaAndReturnToLatest()
                        }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("This will clear your kept media history and return Swipe to the newest available media. This cannot be undone. No photos or videos will be deleted.")
                }
            } footer: {
                Text("Swipe remembers the photos and videos you keep. Clear your history to review them again.")
            }
        }
        .navigationTitle("Browsing History")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var interfaceSettings: some View {
        Form {
            Section {
                Toggle("Tap to Hide UI", isOn: $tapToHideMediaUI)
            }
            Section("Swipe Progress") {
                Toggle("All Media", isOn: $showLibraryProgress)
                Toggle("Time Periods, Albums & Categories", isOn: $showScopedProgress)
            }
            Section {
                NavigationLink("Quick Info") {
                    QuickInfoSettings()
                }

                NavigationLink("Action Buttons") {
                    MediaActionOrderView()
                }

            }
            Section {
                Button("Show User Guide") {
                    ActionFeedback.light()
                    presentUserGuide()
                }
            }
        }
        .navigationTitle("Interface")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var statsAndAboutSettings: some View {
        Section("Stats & About") {
                LabeledContent("Deleted Media") {
                    CrossfadeText(text: deletionManager.deletedMediaCount.formatted())
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Storage Saved") {
                    CrossfadeText(text: MediaFileFormatting.size(deletionManager.deletedMediaBytes))
                        .foregroundStyle(.secondary)
                }

                LabeledContent("Version", value: versionString)

                Link(
                    "GitHub Repository",
                    destination: URL(string: "https://github.com/dizzykitty3/tata")!
                )

                Button("Open App Settings") {
                    ActionFeedback.light()
                    openSettings()
                }
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else {
            return
        }

        UIApplication.shared.open(url)
    }

    private var versionString: String {
        let version = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleShortVersionString"
        ) as? String ?? "1.0"
        let build = Bundle.main.object(
            forInfoDictionaryKey: "CFBundleVersion"
        ) as? String ?? "1"
        return "\(version) (\(build))"
    }
}

#Preview {
    SettingsView(
        deletionManager: DeletionManager(),
        presentUserGuide: {},
        clearKeptMediaAndReturnToLatest: {}
    )
    .environmentObject(BlockingActionController())
}
