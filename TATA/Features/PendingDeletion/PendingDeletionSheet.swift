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

    @ObservedObject private var library = PhotoLibraryRevision.shared
    @State private var loadedFavorites: PendingFavoritesRequest?
    @State private var favorites = Set<String>()
    @State private var options = PendingOptions()
    @State private var sizes: [String: Int64] = [:]
    @State private var measuredIDs: [String] = []

    var body: some View {
        let pending = deletionManager.pendingAssets
        let request = options.favoritesOnly
            ? PendingFavoritesRequest(revision: library.value, identifiers: pending.map(\.localIdentifier))
            : nil
        let checkingFavorites = request != nil && request != loadedFavorites
        let visible = checkingFavorites ? [] : pending.filter { options.matches($0, favorites: favorites) }
        let ids = visible.map(\.localIdentifier)
        let ready = measuredIDs == ids
        let title = "Pending Deletions (\(visible.count))"
        NavigationStack {
            Group {
                if deletionManager.pendingAssets.isEmpty {
                    ContentUnavailableView(
                        "No Pending Deletions",
                        systemImage: "trash",
                        description: Text("Media you mark for deletion in Swipe, Timeline, or Categories appears here.")
                    )
                } else if checkingFavorites {
                    ProgressView("Checking Favorites…")
                } else if visible.isEmpty {
                    ContentUnavailableView {
                        Label("No Matching Media", systemImage: "line.3.horizontal.decrease.circle")
                    } description: {
                        Text("Clear the filters to see all pending deletions.")
                    } actions: {
                        Button("Clear Filters", action: clearFilters)
                    }
                } else {
                    AdaptiveMediaGrid {
                        ForEach(options.sorted(visible, sizes: sizes), id: \.localIdentifier) { asset in
                            gridCell(for: asset)
                        }
                    }
                    .safeAreaPadding(.vertical, 8)
                    .safeAreaInset(edge: .bottom) {
                        bottomAction(ids: ids, ready: ready)
                            .padding(.bottom, 16)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if options.filtered && !visible.isEmpty {
                    HStack {
                        Text(options.filter.rawValue)
                        if options.favoritesOnly { Image(systemName: "heart.fill").accessibilityLabel("Favorites") }
                        Spacer()
                        Button("Clear Filters", action: clearFilters)
                            .disabled(isDeleting)
                    }
                    .font(.subheadline)
                    .padding(.horizontal)
                    .padding(.vertical, 6)
                }
                if options.order.usesSize && !ready && !visible.isEmpty {
                    ProgressView("Checking File Sizes…")
                        .padding(.vertical, 6)
                }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    CrossfadeText(text: title)
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                }
                ToolbarItem(placement: .topBarLeading) {
                    optionsMenu.disabled(isDeleting || pending.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isEditing ? "Done" : "Edit") {
                        if isEditing {
                            finishEditing()
                        } else {
                            isEditing = true
                        }
                    }
                    .disabled(isDeleting || visible.isEmpty)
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
        .onChange(of: options.filter) { selectedIdentifiers.removeAll() }
        .onChange(of: options.favoritesOnly) { selectedIdentifiers.removeAll() }
        .task(id: request) {
            guard let request else { return }
            let current = await request.load()
            guard !Task.isCancelled else { return }
            favorites = current
            selectedIdentifiers.formIntersection(current)
            loadedFavorites = request
        }
        .task(id: ids) {
            var measured = sizes
            for asset in visible where measured[asset.localIdentifier] == nil {
                guard !Task.isCancelled else { return }
                measured[asset.localIdentifier] = try? await PhotoService.shared.mediaFileSize(
                    asset: asset, allowNetwork: false
                )
            }
            guard !Task.isCancelled else { return }
            sizes = measured
            measuredIDs = ids
        }
        .sheet(item: $preview) { item in
            NavigationStack {
                mediaPreview(for: item.asset)
            }
        }
        .interactiveDismissDisabled(isDeleting)
    }

    private var optionsMenu: some View {
        Menu {
            Picker("Filter", selection: $options.filter) {
                ForEach(PendingOptions.Filter.allCases, id: \.self) { filter in
                    Text(filter.rawValue).tag(filter)
                }
            }
            Toggle("Favorites Only", systemImage: "heart", isOn: $options.favoritesOnly)
            Divider()
            Picker("Sort By", selection: $options.order) {
                ForEach(PendingOptions.Order.allCases, id: \.self) { order in
                    Text(order.rawValue).tag(order)
                }
            }
        } label: {
            Label("Filter and Sort", systemImage: options.filtered
                  ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        }
    }

    private func clearFilters() {
        options.filter = .all
        options.favoritesOnly = false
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
                    .overlay(alignment: .bottomTrailing) {
                        if options.order.usesSize, let size = sizes[asset.localIdentifier] {
                            Text(MediaFileFormatting.size(size))
                                .font(.caption2.bold())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 3)
                                .background(.black.opacity(0.6), in: .capsule)
                                .padding(5)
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
    private func bottomAction(ids: [String], ready: Bool) -> some View {
        if isEditing {
            Button {
                if deletionManager.restorePendingAssets(with: selectedIdentifiers.intersection(ids)) {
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
            let bytes = ids.compactMap { sizes[$0] }
            let size = bytes.count == ids.count ? MediaFileFormatting.size(bytes.reduce(0, +)) : "—"
            Button(role: .destructive) {
                deletePendingAssets(ids)
            } label: {
                Label {
                    CrossfadeText(text: "\(ids.count.formatted()) (\(ready ? size : "…"))")
                        .monospacedDigit()
                } icon: {
                    Image(systemName: "trash")
                }
                .accessibilityLabel("Delete \(ids.count) items")
                .accessibilityValue(ready ? size : "Calculating size")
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

    private func deletePendingAssets(_ ids: [String]) {
        ActionFeedback.light()
        isDeleting = true

        deletionManager.deletePending(with: Set(ids)) { result in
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
