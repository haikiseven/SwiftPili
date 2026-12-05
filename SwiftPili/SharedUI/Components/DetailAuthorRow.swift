import Observation
import SwiftUI

struct DetailAuthor: Hashable, Sendable {
    let mid: Int
    let name: String
    let avatarURL: String?
}

/// The host owns the relationship and navigation lifetime. Layout changes and
/// collection-cell reuse keep the same state outside the rendered row.
struct DetailAuthorRow: View {
    let author: DetailAuthor
    let fillsWidth: Bool
    let relationship: DetailAuthorRelationship.Presentation
    let onProfile: () -> Void
    let onFollow: () -> Void
    var onRetry: () -> Void = {}
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: AppSpacing.xs) {
                profile
                relationshipButton
            }
        } else {
            HStack(spacing: 10) {
                profile
                if fillsWidth { Spacer(minLength: 0) }
                relationshipButton
            }
        }
    }

    private var profile: some View {
        Button(action: onProfile) {
            HStack(spacing: 10) {
                AvatarImage(urlString: author.avatarURL, size: 36)
                    .accessibilityHidden(true)
                Text(author.name)
                    .appFont(.screenOwner)
                    .fontWeight(.medium)
                    .lineLimit(fillsWidth || dynamicTypeSize.isAccessibilitySize ? nil : 1)
            }
            .foregroundStyle(.primary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.appControl)
        .disabled(author.mid <= 0)
    }

    @ViewBuilder
    private var relationshipButton: some View {
        switch relationship {
        case .hidden:
            EmptyView()
        case .failed:
            Button(action: onRetry) {
                Label("Retry", systemImage: "arrow.clockwise")
                    .appFont(.controlLabel)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.appControl)
        case .ready(let following, let isMutating):
            Button(action: onFollow) {
                (following ? Text("Following") : Text("+ Follow"))
                    .appFont(.controlLabel)
                    .fontWeight(.semibold)
                    .foregroundStyle(following ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(following ? Color(.tertiarySystemFill) : .biliAccent, in: Capsule())
                    .appStateLabelFeedback(isOn: following, userActionInFlight: isMutating)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.appControl)
            .disabled(isMutating)
        }
    }
}

@MainActor
@Observable
final class DetailAuthorRelationship {
    enum Content: Hashable, Sendable {
        case article(Int)
        case video(Int)
    }

    struct Scope: Hashable, Sendable {
        let content: Content
        let mid: Int
        let account: BlocklistManager.AccountSource

        @MainActor
        init?(content: Content, mid: Int?) {
            guard let mid, mid > 0, let account = BlocklistManager.AccountSource.capture(),
                  String(mid) != account.mid else { return nil }
            self.content = content
            self.mid = mid
            self.account = account
        }
    }

    enum Presentation: Hashable, Sendable {
        case hidden
        case failed
        case ready(following: Bool, isMutating: Bool)
    }

    private struct Request {
        let scope: Scope
        let id = UUID()
    }

    private struct MutationKey: Hashable {
        let accountMID: String
        let authorMID: Int

        init(_ scope: Scope) {
            accountMID = scope.account.mid
            authorMID = scope.mid
        }
    }

    private struct Snapshot {
        let scope: Scope
        let follows: Bool
        let blockRevision: UInt64
    }

    private let blocklist = BlocklistManager.shared
    private var settled: Snapshot?
    private var load: Request?
    private var mutations: [MutationKey: Request] = [:]
    private var failedScope: Scope?

    func presentation(for scope: Scope?) -> Presentation {
        guard let scope, scope.account == BlocklistManager.AccountSource.capture() else { return .hidden }
        if let settled, settled.scope == scope {
            let blockedSinceLoad = settled.blockRevision < blocklist.acceptedBlockRevision(mid: scope.mid)
            let isMutating = mutations[MutationKey(scope)] != nil
            return .ready(following: settled.follows && !blockedSinceLoad, isMutating: isMutating)
        }
        return failedScope == scope ? .failed : .hidden
    }

    func load(_ scope: Scope?, isCurrent: @MainActor () -> Bool) async {
        guard !Task.isCancelled, isCurrent(), let scope, scope.account == BlocklistManager.AccountSource.capture(),
              settled?.scope != scope, mutations[MutationKey(scope)]?.scope != scope,
              let auth = UserAPI.RelationMutationAuthentication.capture(mid: scope.account.mid) else { return }
        let request = Request(scope: scope)
        load = request
        failedScope = nil
        let blockRevision = blocklist.acceptedBlockRevision(mid: scope.mid)
        defer { if load?.id == request.id { load = nil } }
        do {
            let relation = try await UserAPI.getRelation(mid: scope.mid, authentication: auth)
            guard isCurrent(), load?.id == request.id, !Task.isCancelled,
                  scope.account == BlocklistManager.AccountSource.capture() else { return }
            settled = Snapshot(scope: scope, follows: relation.isFollowing, blockRevision: blockRevision)
        } catch {
            guard isCurrent(), load?.id == request.id, !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error),
                  scope.account == BlocklistManager.AccountSource.capture() else { return }
            failedScope = scope
            PlayerLog.log("[DetailAuthor] relation failed: \(error)")
        }
    }

    func toggle(_ scope: Scope?, isCurrent: @escaping @MainActor () -> Bool) {
        guard isCurrent(), let scope,
              case .ready(let following, false) = presentation(for: scope),
              !blocklist.isMutating(mid: scope.mid, for: scope.account),
              let auth = UserAPI.RelationMutationAuthentication.capture(mid: scope.account.mid) else { return }
        let request = Request(scope: scope)
        let key = MutationKey(scope)
        mutations[key] = request
        let blockRevision = blocklist.acceptedBlockRevision(mid: scope.mid)
        Task {
            defer { if mutations[key]?.id == request.id { mutations[key] = nil } }
            guard isCurrent(), scope.account == BlocklistManager.AccountSource.capture() else { return }
            do {
                try await UserAPI.setFollowing(!following, mid: scope.mid, authentication: auth)
                guard isCurrent(), mutations[key]?.id == request.id, !Task.isCancelled,
                      scope.account == BlocklistManager.AccountSource.capture() else { return }
                settled = Snapshot(scope: scope, follows: !following, blockRevision: blockRevision)
            } catch {
                guard isCurrent(), mutations[key]?.id == request.id, !Task.isCancelled,
                      !BiliAPIRetryPolicy.isCancellation(error),
                      scope.account == BlocklistManager.AccountSource.capture() else { return }
                PlayerLog.log("[DetailAuthor] follow change failed: \(error)")
                AppNoticeCenter.shared.showError(String(localized: "Follow failed"))
            }
        }
    }
}
