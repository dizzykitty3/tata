import Photos
import SwiftUI

nonisolated enum CleanupCategory: String, CaseIterable, Identifiable {
    case largeVideos = "Large Videos"
    case largePhotos = "Large Photos"
    case shortVideos = "Short Videos"
    case oldScreenshots = "Old Screenshots"
    case screenshots = "Screenshots"
    case recordings = "Screen Recordings"
    case bursts = "Bursts"

    var id: Self { self }

    var symbol: String {
        switch self {
        case .largeVideos: "video"
        case .largePhotos: "photo"
        case .shortVideos: "timer"
        case .oldScreenshots: "clock.arrow.circlepath"
        case .screenshots: "camera.viewfinder"
        case .recordings: "record.circle"
        case .bursts: "square.stack.3d.down.right"
        }
    }

    var minimumBytes: Int64? {
        switch self {
        case .largeVideos: 100_000_000
        case .largePhotos: 10_000_000
        default: nil
        }
    }

    var detail: String? {
        if let minimumBytes { return "\(MediaFileFormatting.size(minimumBytes)) or larger" }
        switch self {
        case .shortVideos: return "5 seconds or less"
        case .oldScreenshots: return "90 days or older"
        default: return nil
        }
    }

    func includesSize(_ bytes: Int64) -> Bool {
        guard let minimumBytes else { return false }
        return bytes >= minimumBytes
    }

    static func screenshotCutoff(now: Date, calendar: Calendar) -> Date {
        // Include the entire local date 90 days ago.
        calendar.date(byAdding: .day, value: -89, to: calendar.startOfDay(for: now)) ?? .distantPast
    }

    static func groups(
        type: PHAssetMediaType, subtypes: PHAssetMediaSubtype, duration: TimeInterval,
        created: Date?, cutoff: Date, isBurst: Bool
    ) -> [Self] {
        if type == .video {
            var result: [Self] = [.largeVideos]
            if duration > 0 && duration <= 5 { result.append(.shortVideos) }
            if subtypes.contains(.videoScreenRecording) { result.append(.recordings) }
            return result
        }
        guard type == .image else { return [] }
        var result: [Self] = [.largePhotos]
        if subtypes.contains(.photoScreenshot) {
            result.append(.screenshots)
            if let created, created < cutoff { result.append(.oldScreenshots) }
        }
        if isBurst { result.append(.bursts) }
        return result
    }
}

struct LargeMediaView: View {
    let category: CleanupCategory
    let candidates: [PHAsset]
    let generation: UUID
    @ObservedObject var deletionManager: DeletionManager

    @State private var checked = 0
    @State private var stopRequested = false
    @State private var foundCount = 0
    @State private var unavailable = 0
    @State private var matches: [PHAsset] = []
    @State private var sizes: [String: Int64] = [:]
    @State private var completed: UUID?

    var body: some View {
        Group {
            if completed != generation {
                VStack(spacing: 12) {
                    ProgressView(value: Double(checked), total: Double(max(candidates.count, 1))) {
                        Text("Checking File Sizes")
                    }
                    CrossfadeText(text: "\(checked.formatted()) / \(candidates.count.formatted())")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    if foundCount > 0 {
                        Button("Stop & View Results (\(foundCount))") { stopRequested = true }
                            .disabled(stopRequested)
                    }
                }
                .padding()
                .frame(maxWidth: 360)
            } else if matches.isEmpty {
                ContentUnavailableView {
                    Label("No Large Files Found", systemImage: category.symbol)
                } description: {
                    Text("No items with a known size match this category. Choose another category or check again later.")
                } actions: {
                    Button("Check Again") { completed = nil }
                }
            } else {
                MediaGridView(assets: matches, title: category.rawValue, deletionManager: deletionManager,
                              deletionSource: .category, fileSizes: sizes)
            }
        }
        .safeAreaInset(edge: .top) {
            if completed == generation, unavailable > 0 || checked < candidates.count {
                VStack(spacing: 4) {
                    if checked < candidates.count {
                        Button("Scan Again") { completed = nil }
                    }
                    if unavailable > 0 {
                        Text("File sizes unavailable: \(unavailable)")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .navigationTitle(category.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .task(id: completed == generation ? nil : generation) {
            guard completed != generation else { return }
            stopRequested = false
            foundCount = 0
            checked = 0
            unavailable = 0
            var found: [(PHAsset, Int64)] = []
            var skipped = 0
            for (index, asset) in candidates.enumerated() {
                guard !Task.isCancelled else { return }
                if stopRequested { break }
                if !deletionManager.isPending(asset) {
                    do {
                        let bytes = try await PhotoService.shared.mediaFileSize(asset: asset, allowNetwork: false)
                        if category.includesSize(bytes) {
                            found.append((asset, bytes))
                            if found.count == 1 { foundCount = 1 }
                        }
                    } catch {
                        if Task.isCancelled { return }
                        skipped += 1
                    }
                }
                if index % 32 == 0 || candidates.count < 100 || stopRequested || index == candidates.count - 1 {
                    foundCount = found.count
                    checked = index + 1
                    await Task.yield()
                }
            }
            guard !Task.isCancelled else { return }
            found.sort { $0.1 > $1.1 }
            sizes = Dictionary(uniqueKeysWithValues: found.map { ($0.0.localIdentifier, $0.1) })
            matches = found.map { $0.0 }
            unavailable = skipped
            completed = generation
        }
    }
}
