import SwiftUI

/// Hover popover with title, page count, summary, and a tappable tag cloud.
struct ArchiveHoverDetailsView: View {
    let title: String
    let summary: String
    let tags: String
    let pageCount: Int
    let onSelectTag: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 8) {
                Text(title.isEmpty ? "Untitled" : title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if pageCount > 0 {
                    Text("\(pageCount) pp")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.quaternary)
                        .clipShape(Capsule())
                        .fixedSize()
                }
            }

            let trimmedSummary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedSummary.isEmpty {
                Divider()
                Text(trimmedSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }

            let trimmedTags = tags.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedTags.isEmpty {
                Divider()
                HoverTagCloud(tags: trimmedTags, onSelectTag: onSelectTag)
            }
        }
        .padding(14)
        .frame(width: 300)
    }
}

struct HoverTagCloud: View {
    let tags: String
    let onSelectTag: (String) -> Void

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(MetadataTagFormatter.grouped(tags: tags)) { group in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(group.title)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        FlowLayout(spacing: 4, lineSpacing: 4) {
                            ForEach(group.items, id: \.rawToken) { tag in
                                Text(tag.display)
                                    .font(.caption2)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(.quaternary.opacity(0.6))
                                    .clipShape(Capsule())
                                    .contentShape(Capsule())
                                    .onTapGesture { onSelectTag(tag.rawToken) }
                                    .help("Search: \(tag.display)")
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 2)
        }
        .scrollIndicators(.visible)
        .frame(maxHeight: 220)
    }
}

struct ArchiveHoverDetailsPopoverModifier: ViewModifier {
    let title: String
    let summary: String
    let tags: String
    let pageCount: Int
    var allowHoverDetails: Bool = true
    @Binding var isHoveringCover: Bool
    @Binding var isPresented: Bool
    let onSelectTag: (String) -> Void

    @State private var hoveringPopover: Bool = false
    @State private var popoverOpenTask: Task<Void, Never>?
    @State private var popoverCloseTask: Task<Void, Never>?

    private static let hoverOpenDelayNs: UInt64 = 140_000_000
    private static let hoverCloseDelayNs: UInt64 = 200_000_000

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                isHoveringCover = hovering
                updatePopoverVisibility()
            }
            .popover(isPresented: $isPresented) {
                ArchiveHoverDetailsView(
                    title: title,
                    summary: summary,
                    tags: tags,
                    pageCount: pageCount,
                    onSelectTag: { rawTag in
                        onSelectTag(rawTag)
                        isPresented = false
                    }
                )
                .onHover { hovering in
                    hoveringPopover = hovering
                    updatePopoverVisibility()
                }
            }
    }

    private func updatePopoverVisibility() {
        popoverOpenTask?.cancel()
        popoverCloseTask?.cancel()

        if isHoveringCover {
            guard allowHoverDetails else {
                isPresented = false
                return
            }
            popoverOpenTask = Task {
                try? await Task.sleep(nanoseconds: Self.hoverOpenDelayNs)
                if !Task.isCancelled, isHoveringCover {
                    isPresented = true
                }
            }
            return
        }

        if hoveringPopover {
            isPresented = true
            return
        }

        popoverCloseTask = Task {
            try? await Task.sleep(nanoseconds: Self.hoverCloseDelayNs)
            if !Task.isCancelled, !(isHoveringCover || hoveringPopover) {
                isPresented = false
            }
        }
    }
}
