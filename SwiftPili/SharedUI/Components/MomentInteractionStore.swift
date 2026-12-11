import Foundation
import Observation

@MainActor
@Observable
final class MomentInteractionStore {
    private(set) var likeOverrides: [String: (liked: Bool, count: Int)] = [:]
    @ObservationIgnored private var likeObservers: [UUID: (String) -> Void] = [:]

    private let logTag: String

    init(logTag: String) {
        self.logTag = logTag
    }

    @discardableResult
    func addLikeObserver(_ observer: @escaping (String) -> Void) -> UUID {
        let token = UUID()
        likeObservers[token] = observer
        return token
    }

    func removeLikeObserver(_ token: UUID) {
        likeObservers.removeValue(forKey: token)
    }

    private func notifyLikeChanged(itemID: String) {
        for observer in likeObservers.values {
            observer(itemID)
        }
    }

    func reset() {
        let previousIDs = Array(likeOverrides.keys)
        likeOverrides = [:]
        for id in previousIDs {
            notifyLikeChanged(itemID: id)
        }
    }

    func likeState(for item: DynamicFeedResult.DynamicItem) -> (liked: Bool, count: Int) {
        if let override = likeOverrides[item.id] { return override }
        let stat = item.modules?.moduleStat?.like
        return (stat?.status ?? false, stat?.count ?? 0)
    }

    func toggleLike(for item: DynamicFeedResult.DynamicItem) async {
        guard let dynamicId = item.idStr else { return }
        let current = likeState(for: item)
        let next = (liked: !current.liked, count: max(0, current.count + (current.liked ? -1 : 1)))
        likeOverrides[item.id] = next
        notifyLikeChanged(itemID: item.id)
        do {
            _ = try await DynamicAPI.likeDynamic(dynamicId: dynamicId, up: next.liked ? 1 : 2)
        } catch {
            PlayerLog.log("[\(logTag)] like failed: \(error)")
            likeOverrides[item.id] = current
            notifyLikeChanged(itemID: item.id)
            if !Task.isCancelled, !BiliAPIRetryPolicy.isCancellation(error), !error.isCancellation {
                AppNoticeCenter.shared.showError(String(localized: "Like failed"))
            }
        }
    }

    func repost(item: DynamicFeedResult.DynamicItem, content: String) async -> Bool {
        guard let dynamicId = item.idStr else { return false }
        do {
            _ = try await DynamicAPI.repostDynamic(dynamicId: dynamicId, content: content)
            return true
        } catch {
            PlayerLog.log("[\(logTag)] repost failed: \(error)")
            return false
        }
    }
}
