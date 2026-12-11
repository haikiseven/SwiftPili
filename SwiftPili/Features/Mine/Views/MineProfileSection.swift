import SwiftUI

struct MineProfileSection: View {
    let viewModel: MineViewModel
    let isLoggedIn: Bool
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Section {
            Group {
                if let user = viewModel.userInfo {
                    Button {
                        UserSpaceSeedCache.seedProfile(mid: user.mid, name: user.name, face: user.face)
                        coordinator.navigate(to: .userSpace(user.mid))
                    } label: {
                        signedInHeader(for: user)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(user.name))
                    .accessibilityHint(Text("View Personal Space"))
                } else if isLoggedIn {
                    HStack {
                        Spacer()
                        ProgressView()
                            .accessibilityLabel(Text("Loading profile"))
                        Spacer()
                    }
                    .padding(.vertical, AppSpacing.xl)
                } else {
                    NavigationLink {
                        LoginView()
                    } label: {
                        signedOutHeader
                    }
                }
            }
            .id(ScrollTopAnchor.id)
            .listRowBackground(AppFill.card)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(
                top: AppSpacing.l, leading: AppSpacing.l, bottom: AppSpacing.s, trailing: AppSpacing.l
            ))

            if isLoggedIn {
                MineStatsRow(viewModel: viewModel)
                    .overlay(alignment: .top) {
                        Divider().opacity(0.20)
                    }
                    .listRowBackground(AppFill.card)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(
                        top: AppSpacing.xs, leading: AppSpacing.m, bottom: AppSpacing.s, trailing: AppSpacing.m
                    ))
            }
        }
        .listRowBackground(AppFill.card)
    }

    @ViewBuilder
    private func signedInHeader(for user: UserInfo) -> some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: AppSpacing.m) {
                AvatarImage(urlString: user.face, size: 64)
                signedInTextSummary(for: user)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, AppSpacing.xs)
        } else {
            HStack(alignment: .center, spacing: 14) {
                AvatarImage(urlString: user.face, size: 64)
                    .overlay {
                        Circle()
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }

                signedInTextSummary(for: user)

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.biliAccent)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 56, alignment: .leading)
            .padding(.vertical, AppSpacing.xs)
        }
    }

    private func signedInTextSummary(for user: UserInfo) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(user.name)
                .font(.title3.weight(.bold))
                .foregroundStyle(Color.primary)
                .lineLimit(1)

            accountBadgesRow(for: user)

            if let sign = user.sign?.trimmingCharacters(in: .whitespacesAndNewlines), !sign.isEmpty {
                Text(sign)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            }
        }
    }

    @ViewBuilder
    private func accountBadgesRow(for user: UserInfo) -> some View {
        let rawVipLabel = user.vip?.status == 1 ? user.vip?.label?.text : nil
        let vipLabel = rawVipLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasVip = vipLabel.map { !$0.isEmpty } ?? false
        if user.level != nil || hasVip || user.coins != nil {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) {
                    badgeItems(level: user.level, vipLabel: vipLabel, coins: user.coins)
                }
            } else {
                HStack(spacing: 6) {
                    badgeItems(level: user.level, vipLabel: vipLabel, coins: user.coins)
                }
            }
        }
    }

    @ViewBuilder
    private func badgeItems(level: Int?, vipLabel: String?, coins: Double?) -> some View {
        if let level {
            Text("LV\(level)")
                .appFont(.cardMeta, monospacedDigit: true)
                .fontWeight(.bold)
                .foregroundStyle(Color.biliAccent)
        }
        if let vipLabel, !vipLabel.isEmpty {
            HStack(spacing: 3) {
                Image(systemName: "crown.fill")
                    .font(.caption2)
                Text(vipLabel)
            }
            .appFont(.cardMeta)
            .fontWeight(.semibold)
            .foregroundStyle(Color.biliAccent)
            .lineLimit(1)
        }
        if let coins {
            HStack(spacing: 3) {
                Image(systemName: "b.circle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(verbatim: MineView.coinText(coins))
                    .appFont(.cardMeta, monospacedDigit: true)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var signedOutHeader: some View {
        HStack(spacing: AppSpacing.l) {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .scaledToFit()
                .frame(width: 56, height: 56)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text("Log In")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Access history, favorites, and more.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 44)
        .padding(.vertical, AppSpacing.xs)
    }

}

struct MineStatsRow: View {
    let viewModel: MineViewModel
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        HStack(alignment: .center, spacing: 0) {
            statItem(count: viewModel.userStat?.following, label: "Following") {
                coordinator.navigate(to: .following(mid: nil))
            }
            statItem(count: viewModel.userStat?.follower, label: "Followers") {
                coordinator.navigate(to: .followers(mid: nil))
            }
            statItem(count: viewModel.userStat?.dynamicCount, label: "Moments")
        }
    }

    @ViewBuilder
    private func statItem(
        count: Int?,
        label: LocalizedStringKey,
        action: (() -> Void)? = nil
    ) -> some View {
        let content = VStack(alignment: .center, spacing: 3) {
            Text(FormatUtils.viewCount(count ?? 0))
                .font(.headline.weight(.bold).monospacedDigit())
                .foregroundStyle(Color.primary)
                .lineLimit(1)
            Text(label)
                .appFont(.cardMeta)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
        }
        .padding(.vertical, 6)
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 48, alignment: .center)

        if let action {
            Button(action: action) {
                content.contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(Color.primary)
            .frame(minWidth: 0, maxWidth: .infinity)
        } else {
            content
        }
    }

}

struct MineQuickAccessSection: View {
    let isLoggedIn: Bool
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let items = MineQuickAccessPolicy.items(isLoggedIn: isLoggedIn)
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: AppSpacing.xs),
            count: max(1, items.count)
        )

        Section {
            if items.count == 1, let item = items.first {
                quickAccessRow(item)
            } else if dynamicTypeSize.isAccessibilitySize {
                ForEach(items, id: \.self) { item in
                    quickAccessRow(item)
                }
            } else {
                LazyVGrid(columns: columns, spacing: AppSpacing.s) {
                    ForEach(items, id: \.self) { item in
                        quickButton(icon: item.icon, tint: item.iconTint, label: item.label) {
                            coordinator.navigate(to: item.route)
                        }
                    }
                }
                .padding(.vertical, 6)
            }
        }
        .listRowBackground(AppFill.card)
        .listRowInsets(
            items.count > 1 && !dynamicTypeSize.isAccessibilitySize
                ? EdgeInsets(top: 8, leading: 10, bottom: 8, trailing: 10)
                : nil
        )
    }

    private func quickAccessRow(_ item: MineQuickAccessItem) -> some View {
        Button {
            coordinator.navigate(to: item.route)
        } label: {
            HStack {
                Label {
                    Text(item.label)
                } icon: {
                    SettingsIcon(symbol: item.icon, tint: item.iconTint)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary)
    }

    private func quickButton(
        icon: String,
        tint: Color,
        label: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 38, height: 38)
                    .background(
                        tint.opacity(0.13),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                Text(label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.primary)
                    .multilineTextAlignment(.center)
                    .lineLimit(1)
                    .minimumScaleFactor(0.80)
            }
            .frame(maxWidth: .infinity, minHeight: 58)
            .contentShape(Rectangle())
        }
        .buttonStyle(.appControl)
        .tint(Color.primary)
        .accessibilityLabel(label)
    }
}
