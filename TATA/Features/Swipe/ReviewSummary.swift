import SwiftUI
import Photos

struct SwipeProgress: View {
    let reviewed: Int
    let total: Int
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 10) {
            CrossfadeText(text: "\(reviewed.formatted()) / \(total.formatted())")
                .font(.caption.monospacedDigit().weight(.medium))
            ProgressView(value: Double(reviewed), total: Double(max(1, total)))
                .frame(maxWidth: 100)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: reviewed)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassEffect(.regular, in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(reviewed) of \(total) reviewed")
        .allowsHitTesting(false)
    }
}

struct ReviewSummary: View {
    @ObservedObject var model: SwipeViewModel
    let showPending: () -> Void
    @State private var size = "…"

    var body: some View {
        let pending = model.pendingReviewAssets
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: model.skippedCount > 0 ? "forward.end.circle" : "checkmark.circle.fill")
                    .font(.largeTitle)
                    .foregroundStyle(.green)
                Text(model.skippedCount > 0 ? "Review Summary" : "Review Complete")
                    .font(.title2.bold())
                VStack(spacing: 10) {
                    row("Reviewed", model.reviewedCount.formatted())
                    row("Kept", model.keptCount.formatted())
                    if model.skippedCount > 0 { row("Skipped", model.skippedCount.formatted()) }
                    row("Marked for Deletion", pending.count.formatted())
                    if !pending.isEmpty { row("Marked Size", size) }
                }
                .monospacedDigit()
                if model.skippedCount > 0 {
                    Button("Review Skipped", action: model.reviewSkipped)
                        .buttonStyle(.glass)
                }
                if !pending.isEmpty {
                    Button("Review Pending Deletions", action: showPending)
                        .buttonStyle(.glassProminent)
                }
                if !model.isScoped && model.canReturnToLatest {
                    Button("Back to Latest", action: model.returnToLatest)
                        .buttonStyle(.glass)
                }
            }
            .frame(maxWidth: 360)
            .padding()
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.center, for: .alignment)
        .task(id: pending.map(\.localIdentifier)) {
            size = "…"
            do {
                var total: Int64 = 0
                for asset in pending {
                    total += try await PhotoService.shared.mediaFileSize(asset: asset, allowNetwork: false)
                }
                try Task.checkCancellation()
                size = MediaFileFormatting.size(total)
            } catch {
                if !Task.isCancelled { size = "Unavailable" }
            }
        }
    }

    private func row(_ title: LocalizedStringKey, _ value: String) -> some View {
        LabeledContent(title) { CrossfadeText(text: value) }
    }
}
