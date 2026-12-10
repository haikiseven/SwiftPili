import SwiftUI
import UIKit

struct LiveStandardChatView: View {
    let viewModel: LiveRoomViewModel
    let isWide: Bool

    @Environment(AppCoordinator.self) private var coordinator

    var body: some View {
        let renderedMessages = Array(
            LiveChatRenderPolicy.standardVisibleMessages(from: viewModel.chatMessages)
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

            UIKitLiveChatTableView(
                messages: renderedMessages,
                mode: .standard(isWide: isWide),
                onSelectUser: { uid in
                    guard uid > 0 else { return }
                    coordinator.navigate(to: .userSpace(uid))
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct LiveImmersiveChatView: View {
    let viewModel: LiveRoomViewModel

    @Environment(AppCoordinator.self) private var coordinator

    var body: some View {
        let renderedMessages = Array(
            LiveChatRenderPolicy.immersiveVisibleMessages(from: viewModel.chatMessages)
        )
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
            UIKitLiveChatTableView(
                messages: renderedMessages,
                mode: .immersive,
                onSelectUser: { uid in
                    guard uid > 0 else { return }
                    coordinator.navigate(to: .userSpace(uid))
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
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
