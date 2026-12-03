import Foundation
import Observation

@MainActor
@Observable
final class MessageUnreadCenter {
    static let shared = MessageUnreadCenter()

    private(set) var replyUnread = 0
    private(set) var atUnread = 0
    private(set) var likeUnread = 0
    private(set) var systemUnread = 0
    private(set) var dmUnread = 0

    @ObservationIgnored private var lastRefreshedAt: Date?
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var trackedAccountIdentity: UInt64 = AccountManager.shared.identityRevision

    var totalUnread: Int {
        max(0, replyUnread) + max(0, atUnread) + max(0, likeUnread) + max(0, systemUnread) + max(0, dmUnread)
    }

    var badgeText: String? {
        Self.formattedBadgeText(for: totalUnread)
    }

    nonisolated static func formattedBadgeText(for count: Int) -> String? {
        guard count > 0 else { return nil }
        return count > 99 ? "99+" : "\(count)"
    }

    func reset() {
        replyUnread = 0
        atUnread = 0
        likeUnread = 0
        systemUnread = 0
        dmUnread = 0
        lastRefreshedAt = nil
    }

    func apply(feedUnread: MessageUnreadCount?, sessions: [SessionListResult.SessionItem]?) {
        if let feedUnread {
            replyUnread = max(0, feedUnread.reply ?? 0)
            atUnread = max(0, feedUnread.at ?? 0)
            likeUnread = max(0, feedUnread.like ?? 0)
            systemUnread = max(0, feedUnread.sysMsg ?? 0)
        }
        if let sessions {
            dmUnread = sessions.reduce(into: 0) { sum, session in
                sum += max(0, session.unreadCount ?? 0)
            }
        }
        lastRefreshedAt = .now
    }

    func refreshIfNeeded(force: Bool = false) async {
        let currentIdentity = AccountManager.shared.identityRevision
        if trackedAccountIdentity != currentIdentity {
            trackedAccountIdentity = currentIdentity
            reset()
        }
        guard AuthManager.shared.isLoggedIn else {
            reset()
            return
        }
        guard !isRefreshing else { return }
        if !force, let lastRefreshedAt, Date().timeIntervalSince(lastRefreshedAt) < 45 {
            return
        }

        isRefreshing = true
        defer { isRefreshing = false }

        async let feedTask: MessageUnreadCount? = try? await MessageAPI.getUnreadCount()
        async let sessionsTask: [SessionListResult.SessionItem]? = try? await MessageAPI.getSessionList().sessionList
        let (feed, sessions) = await (feedTask, sessionsTask)
        guard AccountManager.shared.identityRevision == currentIdentity,
              AuthManager.shared.isLoggedIn else {
            reset()
            return
        }
        apply(feedUnread: feed, sessions: sessions)
    }
}

enum ChatRecallPolicy {
    static let maxRecallWindowSeconds: TimeInterval = 120

    static func canRecall(
        message: SessionMsgsResult.ChatMessage,
        myUID: Int?,
        now: Date = .now
    ) -> Bool {
        guard let myUID, message.senderUid == myUID else { return false }
        guard message.msgType != 5, (message.msgStatus ?? 0) == 0 else { return false }
        guard let msgKey = message.msgKey, msgKey > 0 else { return false }
        guard let timestamp = message.timestamp, timestamp > 0 else { return false }
        let age = now.timeIntervalSince1970 - TimeInterval(timestamp)
        return age >= -10 && age <= maxRecallWindowSeconds
    }
}
