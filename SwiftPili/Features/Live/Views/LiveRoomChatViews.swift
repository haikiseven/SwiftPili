import SwiftUI
import UIKit

struct LiveStandardChatView: View {
    let viewModel: LiveRoomViewModel
    let isWide: Bool

    @Environment(AppCoordinator.self) private var coordinator
    @ScaledMetric(relativeTo: .callout) private var chatSenderNameMaxWidth: CGFloat = 130
    @State private var autoScroll = LiveChatAutoScrollPolicy<UUID>()

    var body: some View {
        ScrollViewReader { proxy in
            let renderedMessages = LiveChatRenderPolicy.standardVisibleMessages(
                from: viewModel.chatMessages
            )
            let horizontalInset: CGFloat = isWide ? 18 : 14
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: AppSpacing.s) {
                    Image(systemName: "bubble.left.and.bubble.right.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.biliAccent)
                    Text("Live Chat")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary.opacity(0.9))
                    Spacer()
                    if case .reconnecting(let attempt) = viewModel.connectionState {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                            Text(String(format: String(localized: "Reconnecting (%lld)"), attempt))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                    }
                }
                .padding(.horizontal, horizontalInset)
                .padding(.top, isWide ? AppSpacing.l : AppSpacing.m)
                .padding(.bottom, isWide ? AppSpacing.m : AppSpacing.s)

                Divider()
                    .opacity(0.24)

                if !viewModel.activeSuperChats.isEmpty {
                    LiveSuperChatBannerStrip(
                        superChats: viewModel.activeSuperChats,
                        isImmersive: false,
                        horizontalInset: horizontalInset,
                        onSelectUser: { uid in
                            guard uid > 0 else { return }
                            coordinator.navigate(to: .userSpace(uid))
                        }
                    )
                    Divider()
                        .opacity(0.18)
                }

                ScrollView {
                    LazyVStack(alignment: .leading, spacing: isWide ? 10 : 8) {
                        ForEach(renderedMessages) { msg in
                            chatBubble(msg)
                                .id(msg.id)
                        }

                        if renderedMessages.isEmpty {
                            HStack {
                                Spacer()
                                VStack(spacing: AppSpacing.s) {
                                    Image(systemName: "bubble.left.and.bubble.right")
                                        .font(.title2)
                                        .foregroundStyle(.tertiary)
                                    Text("Chat messages will appear here")
                                        .font(.footnote)
                                        .foregroundStyle(.tertiary)
                                }
                                .padding(.vertical, 48)
                                Spacer()
                            }
                        }
                    }
                    .padding(.horizontal, horizontalInset)
                    .padding(.vertical, isWide ? AppSpacing.m : AppSpacing.s)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .onChange(of: renderedMessages.last?.id) { _, latestID in
                guard let targetID = autoScroll.nextTarget(for: latestID) else {
                    return
                }
                var transaction = Transaction()
                transaction.disablesAnimations = true
                withTransaction(transaction) {
                    proxy.scrollTo(targetID, anchor: .bottom)
                }
            }
            .onDisappear {
                autoScroll.reset()
            }
        }
    }

    @ViewBuilder
    private func chatBubble(_ msg: ChatMessage) -> some View {
        if let price = msg.superChatPrice, price > 0 {
            let accent = LiveSuperChatColorPolicy.accentColor(hex: msg.superChatAccentHex, price: price)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text("SC ¥\(price)")
                        .font(.caption2.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent, in: Capsule())
                    Button {
                        guard msg.uid > 0 else { return }
                        coordinator.navigate(to: .userSpace(msg.uid))
                    } label: {
                        Text(msg.uname)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accent)
                            .lineLimit(1)
                    }
                    .buttonStyle(.plain)
                    .disabled(msg.uid <= 0)
                    Spacer(minLength: 0)
                }
                Text(msg.text)
                    .font(.callout)
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(accent.opacity(0.32), lineWidth: 0.75)
            )
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if msg.isSystem {
                    Image(systemName: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text(msg.text)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .italic()
                } else {
                    if let name = msg.medalName, let level = msg.medalLevel {
                        LiveChatMedalChip(name: name, level: level, color: msg.medalColor)
                            .alignmentGuide(.firstTextBaseline) {
                                LiveChatMedalChip.firstTextBaseline($0)
                            }
                    }
                    Button {
                        guard msg.uid > 0 else { return }
                        coordinator.navigate(to: .userSpace(msg.uid))
                    } label: {
                        Text(msg.uname)
                            .font(.callout)
                            .fontWeight(.semibold)
                            .foregroundStyle(.biliAccent)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: chatSenderNameMaxWidth, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(msg.uid <= 0)
                    .accessibilityLabel(Text(
                        msg.uid > 0
                            ? "Open \(msg.uname)'s profile"
                            : msg.uname
                    ))
                    Text(msg.text)
                        .font(.callout)
                        .foregroundStyle(.primary)
                        .layoutPriority(1)
                }
            }
        }
    }
}

struct LiveImmersiveChatView: View {
    let viewModel: LiveRoomViewModel

    @Environment(AppCoordinator.self) private var coordinator
    @ScaledMetric(relativeTo: .callout) private var chatSenderNameMaxWidth: CGFloat = 130
    @State private var autoScroll = LiveChatAutoScrollPolicy<UUID>()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !viewModel.activeSuperChats.isEmpty {
                LiveSuperChatBannerStrip(
                    superChats: viewModel.activeSuperChats,
                    isImmersive: true,
                    horizontalInset: 12,
                    onSelectUser: { uid in
                        guard uid > 0 else { return }
                        coordinator.navigate(to: .userSpace(uid))
                    }
                )
            }
            ScrollViewReader { proxy in
                let renderedMessages = LiveChatRenderPolicy.immersiveVisibleMessages(
                    from: viewModel.chatMessages
                )
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 6) {
                        ForEach(renderedMessages) { message in
                            immersiveChatBubble(message)
                                .id(message.id)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                }
                .scrollIndicators(.hidden)
                .scrollDismissesKeyboard(.interactively)
                .mask {
                    VStack(spacing: 0) {
                        LinearGradient(
                            colors: [.clear, .black],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 24)
                        Color.black
                    }
                }
                .onChange(of: renderedMessages.last?.id) { _, latestID in
                    guard let targetID = autoScroll.nextTarget(for: latestID) else {
                        return
                    }
                    var transaction = Transaction()
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        proxy.scrollTo(targetID, anchor: .bottom)
                    }
                }
                .onDisappear {
                    autoScroll.reset()
                }
            }
        }
    }

    @ViewBuilder
    private func immersiveChatBubble(_ message: ChatMessage) -> some View {
        if let price = message.superChatPrice, price > 0 {
            let accent = LiveSuperChatColorPolicy.accentColor(hex: message.superChatAccentHex, price: price)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text("SC ¥\(price)")
                    .font(.caption2.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(accent, in: Capsule())
                Text(message.uname)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(message.text)
                    .font(.callout)
                    .foregroundStyle(.white)
                    .lineLimit(2)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(accent.opacity(0.42), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if message.isSystem {
                    Image(systemName: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.80))
                    Text(message.text)
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.88))
                        .italic()
                } else {
                    if let name = message.medalName, let level = message.medalLevel {
                        LiveChatMedalChip(name: name, level: level, color: message.medalColor)
                            .alignmentGuide(.firstTextBaseline) {
                                LiveChatMedalChip.firstTextBaseline($0)
                            }
                    }
                    Button {
                        guard message.uid > 0 else { return }
                        coordinator.navigate(to: .userSpace(message.uid))
                    } label: {
                        Text(message.uname)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Color.biliAccent.mix(with: .white, by: 0.25))
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .frame(maxWidth: chatSenderNameMaxWidth, alignment: .leading)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.plain)
                    .disabled(message.uid <= 0)
                    .accessibilityLabel(Text(
                        message.uid > 0
                            ? "Open \(message.uname)'s profile"
                            : message.uname
                    ))
                    Text(message.text)
                        .font(.callout)
                        .lineLimit(2)
                        .layoutPriority(1)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.82), radius: 1, x: 0, y: 0.5)
            .shadow(color: .black.opacity(0.55), radius: 3, x: 0, y: 1.5)
        }
    }
}

private struct LiveChatMedalChip: View {
    let name: String
    let level: Int
    let color: Int?

    var body: some View {
        HStack(spacing: 2) {
            Text(name)
                .appFont(.overlayBadge)
                .fontWeight(.medium)
                .lineLimit(1)
            Text("\(level)")
                .appFont(.overlayBadge)
                .fontWeight(.bold)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 1)
        .background(medalColor)
        .clipShape(RoundedRectangle(cornerRadius: AppRadius.badge))
        .fixedSize()
    }

    private var medalColor: Color {
        guard let color else { return .secondary }
        return Color(
            red: Double((color >> 16) & 0xFF) / 255.0,
            green: Double((color >> 8) & 0xFF) / 255.0,
            blue: Double(color & 0xFF) / 255.0
        )
    }

    nonisolated static func firstTextBaseline(_ dimensions: ViewDimensions) -> CGFloat {
        let capHeight = UIFont.preferredFont(forTextStyle: .callout).capHeight
        return dimensions.height / 2 + capHeight / 2
    }
}

enum LiveSuperChatColorPolicy {
    static func accentColor(hex: String?, price: Int) -> Color {
        if let hex, let parsed = parseHex(hex) {
            return parsed
        }
        switch price {
        case 2000...: return Color(red: 0.67, green: 0.11, blue: 0.20)
        case 1000...: return Color(red: 0.88, green: 0.22, blue: 0.21)
        case 500...: return Color(red: 0.88, green: 0.44, blue: 0.15)
        case 100...: return Color(red: 0.89, green: 0.62, blue: 0.11)
        case 50...: return Color(red: 0.26, green: 0.49, blue: 0.62)
        default: return Color(red: 0.16, green: 0.38, blue: 0.68)
        }
    }

    private static func parseHex(_ raw: String) -> Color? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard cleaned.count == 6, let value = UInt64(cleaned, radix: 16) else { return nil }
        return Color(
            red: Double((value >> 16) & 0xFF) / 255.0,
            green: Double((value >> 8) & 0xFF) / 255.0,
            blue: Double(value & 0xFF) / 255.0
        )
    }
}

private struct LiveSuperChatBannerStrip: View {
    let superChats: [LiveSuperChatEvent]
    let isImmersive: Bool
    let horizontalInset: CGFloat
    let onSelectUser: (Int) -> Void

    @State private var expandedID: Int64?

    var body: some View {
        if !superChats.isEmpty {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let active = superChats.filter { !$0.isExpired(at: context.date) }
                if !active.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(active) { item in
                                    superChatPill(item, at: context.date)
                                }
                            }
                            .padding(.horizontal, horizontalInset)
                        }

                        if let selectedID = expandedID,
                           let selected = active.first(where: { $0.id == selectedID })
                        {
                            expandedCard(selected, at: context.date)
                                .padding(.horizontal, horizontalInset)
                        }
                    }
                    .padding(.vertical, 8)
                    .onChange(of: active.map(\.id)) { _, ids in
                        if let expandedID, !ids.contains(expandedID) {
                            self.expandedID = nil
                        }
                    }
                }
            }
        }
    }

    private func superChatPill(_ item: LiveSuperChatEvent, at now: Date) -> some View {
        let accent = LiveSuperChatColorPolicy.accentColor(
            hex: item.backgroundBottomColorHex ?? item.backgroundColorHex,
            price: item.price
        )
        let isExpanded = expandedID == item.id
        let remaining = item.remainingSeconds(at: now)
        let progress = item.remainingProgress(at: now)

        return Button {
            withAnimation(.snappy(duration: 0.22)) {
                expandedID = isExpanded ? nil : item.id
            }
        } label: {
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(accent.opacity(isImmersive ? 0.55 : 0.20))
                GeometryReader { geo in
                    Capsule()
                        .fill(accent.opacity(isImmersive ? 0.85 : 0.40))
                        .frame(width: max(0, geo.size.width * progress))
                }
                .clipShape(Capsule())

                HStack(spacing: 6) {
                    Text("¥\(item.price)")
                        .font(.caption.weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(isImmersive ? .white : accent)
                    Text(item.uname)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(isImmersive ? .white : .primary)
                        .lineLimit(1)
                        .frame(maxWidth: 84, alignment: .leading)
                    Text("\(remaining)s")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(isImmersive ? .white.opacity(0.85) : .secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
            }
            .fixedSize(horizontal: true, vertical: true)
            .overlay(
                Capsule()
                    .strokeBorder(accent.opacity(isExpanded ? 0.95 : 0.45), lineWidth: isExpanded ? 1.5 : 0.75)
            )
        }
        .buttonStyle(.plain)
    }

    private func expandedCard(_ item: LiveSuperChatEvent, at now: Date) -> some View {
        let accent = LiveSuperChatColorPolicy.accentColor(
            hex: item.backgroundBottomColorHex ?? item.backgroundColorHex,
            price: item.price
        )
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    onSelectUser(item.uid)
                } label: {
                    Text(item.uname)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                .buttonStyle(.plain)
                .disabled(item.uid <= 0)

                Text("¥\(item.price)")
                    .font(.caption.weight(.bold))
                    .monospacedDigit()
                    .foregroundStyle(.white.opacity(0.95))

                Spacer()

                Text("\(item.remainingSeconds(at: now))s")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.85))

                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        expandedID = nil
                    }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
                .buttonStyle(.plain)
            }

            Text(item.message)
                .font(.callout)
                .foregroundStyle(.white)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(accent.opacity(isImmersive ? 0.88 : 0.92), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}
