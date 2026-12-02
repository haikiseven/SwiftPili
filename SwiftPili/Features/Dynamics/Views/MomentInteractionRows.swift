import SwiftUI

struct MomentForwardRow: View {
    let forward: DynamicForwardItem
    let openPost: (String) -> Void
    let openProfile: (Int) -> Void

    private let avatarSize: CGFloat = 36

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            avatarButton
            contentButton
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var avatarButton: some View {
        if let mid = forward.user.numericMID, mid > 0 {
            Button {
                openProfile(mid)
            } label: {
                AvatarImage(urlString: forward.user.face, size: avatarSize)
            }
            .buttonStyle(.plain)
        } else {
            AvatarImage(urlString: forward.user.face, size: avatarSize)
        }
    }

    private var contentButton: some View {
        Button {
            openPost(forward.idStr)
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                headerLine
                bodyTextLine
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(Text("Open reposted dynamic"))
    }

    private var headerLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(forward.user.name ?? String(localized: "Unknown User"))
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)

            if !forward.pubTime.isEmpty {
                Text(verbatim: forward.pubTime)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 6)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
    }

    @ViewBuilder
    private var bodyTextLine: some View {
        let display = Self.formattedForwardText(
            rawText: forward.desc.text,
            nodes: forward.desc.richTextNodes
        )
        if let display {
            Text(display)
                .font(.subheadline)
                .lineSpacing(2.5)
                .lineLimit(4)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Text("Repost")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    static func formattedForwardText(
        rawText: String?,
        nodes: [DynamicRichContent.Node]?
    ) -> AttributedString? {
        if let nodes, !nodes.isEmpty {
            var result = AttributedString()
            for node in nodes {
                let piece = DynamicRichContent.displayText(node)
                guard !piece.isEmpty else { continue }
                var attr = AttributedString(piece)
                let isHighlight = node.type == "RICH_TEXT_NODE_TYPE_AT"
                    || node.type == "RICH_TEXT_NODE_TYPE_TOPIC"
                    || piece.hasPrefix("@")
                attr.foregroundColor = isHighlight ? .biliAccent : .primary
                result.append(attr)
            }
            if !result.characters.isEmpty {
                return result
            }
        }
        guard let trimmed = rawText?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        var attr = AttributedString(trimmed)
        attr.foregroundColor = .primary
        return attr
    }
}

struct MomentReactionRow: View {
    let reaction: DynamicReactionResult.ReactionItem
    let openProfile: (Int) -> Void

    @ViewBuilder
    var body: some View {
        if let mid = reaction.numericMID, mid > 0 {
            Button {
                openProfile(mid)
            } label: {
                rowContent
            }
            .buttonStyle(.plain)
        } else {
            rowContent
        }
    }

    private var rowContent: some View {
        HStack(spacing: 10) {
            AvatarImage(urlString: reaction.face, size: 36)
            Text(reaction.name ?? String(localized: "Unknown User"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Spacer(minLength: 8)
            if let action = reaction.action, !action.isEmpty {
                Text(verbatim: action)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppFill.inset, in: Capsule())
            }
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

struct MomentInteractionSelector: View {
    let selection: Binding<MomentDetailView.InteractionSection>
    let isAccessibilitySize: Bool
    let label: (MomentDetailView.InteractionSection) -> (name: LocalizedStringKey, total: Int)

    @AppMotion private var motion
    @State private var userPicks = 0
    @Namespace private var indicator

    @ViewBuilder
    var body: some View {
        if isAccessibilitySize {
            picker
                .pickerStyle(.menu)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
        } else {
            HStack(spacing: 18) {
                ForEach(MomentDetailView.InteractionSection.allCases, id: \.self) { target in
                    tabButton(target)
                }
            }
            .appSelectionHaptic(userPicks: userPicks)
        }
    }

    private func tabButton(_ target: MomentDetailView.InteractionSection) -> some View {
        let isSelected = selection.wrappedValue == target
        let entry = label(target)
        return Button {
            guard selection.wrappedValue != target else { return }
            userPicks &+= 1
            withAnimation(motion.animation(normal: .snappy(duration: 0.22))) {
                selection.wrappedValue = target
            }
        } label: {
            VStack(spacing: 6) {
                HStack(spacing: 4) {
                    Text(entry.name)
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                    if entry.total > 0 {
                        Text(FormatUtils.viewCount(entry.total))
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .monospacedDigit()
                    }
                }
                .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                .lineLimit(1)

                ZStack {
                    Capsule()
                        .fill(Color.clear)
                        .frame(width: 20, height: 2.5)
                    if isSelected {
                        Capsule()
                            .fill(Color.biliAccent)
                            .frame(width: 20, height: 2.5)
                            .matchedGeometryEffect(id: "activeTab", in: indicator)
                    }
                }
            }
            .padding(.top, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var picker: some View {
        Picker("Moment Interactions", selection: selection) {
            ForEach(MomentDetailView.InteractionSection.allCases, id: \.self) { target in
                let entry = label(target)
                let suffix = entry.total > 0 ? " " + FormatUtils.viewCount(entry.total) : ""
                Text("\(Text(entry.name))\(Text(verbatim: suffix))")
                    .tag(target)
            }
        }
    }
}

struct MomentInteractionUnavailableState: View {
    let title: LocalizedStringKey
    let message: LocalizedStringKey
    let systemImage: String
    let actionTitle: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            Text(message)
        } actions: {
            Button(actionTitle, action: action)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
        }
    }
}
