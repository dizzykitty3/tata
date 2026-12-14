import SwiftUI
import Photos

struct PendingDeletionSheet: View {
    @ObservedObject var deletionManager: DeletionManager

    @Environment(\.dismiss) private var dismiss
    @State private var isDeleting = false
    @State private var errorMessage: String?
    @State private var isEditing = false
    @State private var selectedIdentifiers = Set<String>()
    @State private var preview: PendingDeletionPreview?

    var body: some View {
        NavigationStack {
            Group {
                if deletionManager.pendingAssets.isEmpty {
                    ContentUnavailableView(
                        "No Pending Deletions",
                        systemImage: "trash",
                        description: Text("Media you mark for deletion in Swipe, Timeline, or Categories appears here.")
                    )
                } else {
                    AdaptiveMediaGrid {
                        ForEach(deletionManager.pendingAssets, id: \.localIdentifier) { asset in
                            gridCell(for: asset)
                        }
                    }
                    .safeAreaPadding(.vertical, 8)
                    .safeAreaInset(edge: .bottom) {
                        bottomAction
                            .padding(.bottom, 16)
                    }
                }
            }
            .navigationTitle("Pending Deletions (\(deletionManager.pendingAssets.count))")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    CrossfadeText(text: "Pending Deletions (\(deletionManager.pendingAssets.count))")
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "Done" : "Edit") {
                        if isEditing {
                            finishEditing()
                        } else {
                            isEditing = true
                        }
                    }
                    .disabled(isDeleting || deletionManager.pendingAssets.isEmpty)
                }
            }
            .alert(
                "Unable to Delete",
                isPresented: Binding(
                    get: { errorMessage != nil },
                    set: { if !$0 { errorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorMessage ?? "Please try again.")
            }
        }
        .sheet(item: $preview) { item in
            NavigationStack {
                mediaPreview(for: item.asset)
            }
        }
        .interactiveDismissDisabled(isDeleting)
    }

    private func gridCell(for asset: PHAsset) -> some View {
        let isSelected = selectedIdentifiers.contains(asset.localIdentifier)
        return GeometryReader { proxy in
            Button {
                if isEditing {
                    if !selectedIdentifiers.insert(asset.localIdentifier).inserted {
                        selectedIdentifiers.remove(asset.localIdentifier)
                    }
                } else {
                    preview = PendingDeletionPreview(asset: asset)
                }
            } label: {
                MediaView(asset: asset, targetSize: CGSize(width: 600, height: 600), contentMode: .fill)
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .clipped()
                    .overlay {
                        if isEditing {
                            Color.accentColor.opacity(isSelected ? 0.25 : 0)
                        } else if asset.mediaType == .video || asset.mediaSubtypes.contains(.photoLive) {
                            Image(systemName: "play.circle.fill")
                                .font(.system(size: 52))
                                .symbolRenderingMode(.hierarchical)
                                .foregroundStyle(.white)
                                .shadow(radius: 6)
                        }
                    }
                    .overlay(alignment: .topTrailing) {
                        if isEditing {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? Color.accentColor : .white)
                                .shadow(radius: 2)
                                .padding(8)
                        }
                    }
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isDeleting)
            .accessibilityLabel(Text(mediaTitle(for: asset)))
            .accessibilityAddTraits(isEditing && isSelected ? .isSelected : [])
        }
        .aspectRatio(1, contentMode: .fit)
    }

    @ViewBuilder
    private var bottomAction: some View {
        if isEditing {
            Button {
                if deletionManager.restorePendingAssets(with: selectedIdentifiers) {
                    finishEditing()
                }
            } label: {
                Label {
                    Text("Remove from Pending Deletions (\(selectedIdentifiers.count))")
                } icon: {
                    Image(systemName: MediaAction.removeFromPendingDeletions.symbol)
                }
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 18)
                .frame(minHeight: ActionButtonLayout.height)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .disabled(selectedIdentifiers.isEmpty)
        } else {
            Button(role: .destructive) {
                deletePendingAssets()
            } label: {
                MediaDeletionLabel(assets: deletionManager.pendingAssets, actionName: "Delete")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 28)
                    .frame(height: ActionButtonLayout.height)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.tint(.red).interactive(), in: .capsule)
            .buttonBorderShape(.capsule)
            .tint(.red)
            .foregroundStyle(.white)
            .disabled(isDeleting)
        }
    }

    @ViewBuilder
    private func mediaPreview(for asset: PHAsset) -> some View {
        let remove = {
            if deletionManager.restorePendingAssets(with: [asset.localIdentifier]) {
                preview = nil
            }
        }
        if asset.mediaType == .video {
            VideoPlayerSheet(asset: asset, removeFromPendingDeletions: remove)
                .navigationTitle("Video Playback")
                .navigationBarTitleDisplayMode(.inline)
        } else if asset.mediaSubtypes.contains(.photoLive) {
            LivePhotoPlayerSheet(asset: asset, removeFromPendingDeletions: remove)
                .navigationTitle("Live Photo Playback")
                .navigationBarTitleDisplayMode(.inline)
        } else {
            MediaPhotoPreviewSheet(asset: asset, removeFromPendingDeletions: remove)
        }
    }

    private func mediaTitle(for asset: PHAsset) -> LocalizedStringKey {
        if asset.mediaType == .video { return "Video" }
        return asset.mediaSubtypes.contains(.photoLive) ? "Live Photo" : "Photo"
    }

    private func finishEditing() {
        selectedIdentifiers.removeAll()
        isEditing = false
    }

    private func deletePendingAssets() {
        ActionFeedback.light()
        isDeleting = true

        deletionManager.deleteAll { result in
            isDeleting = false

            switch result {
            case .success:
                dismiss()
            case .cancelled:
                break
            case .failure:
                errorMessage = "Unable to delete the selected media. Please try again."
            }
        }
    }
}

private struct PendingDeletionPreview: Identifiable {
    let asset: PHAsset
    var id: String { asset.localIdentifier }
}
