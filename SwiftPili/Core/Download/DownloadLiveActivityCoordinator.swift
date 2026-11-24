import Foundation
import UIKit
#if canImport(ActivityKit)
import ActivityKit
#endif

struct DownloadLiveActivityUpdatePolicy: Sendable {
    static let minimumProgressInterval: TimeInterval = 0.8

    enum Decision: Equatable, Sendable {
        case ignore
        case pushImmediately
        case deferBy(TimeInterval)
    }

    static func decision(
        previous: DownloadActivityContentState?,
        next: DownloadActivityContentState,
        lastPushUptime: TimeInterval?,
        nowUptime: TimeInterval,
        minimumInterval: TimeInterval = minimumProgressInterval
    ) -> Decision {
        guard let previous else { return .pushImmediately }
        if previous == next { return .ignore }

        let isImmediateTransition = previous.status != next.status
            || previous.batchTotalCount != next.batchTotalCount
            || previous.completedCount != next.completedCount
            || previous.activeCount != next.activeCount
            || previous.currentTitle != next.currentTitle
            || previous.currentQualityLabel != next.currentQualityLabel
        if isImmediateTransition {
            return .pushImmediately
        }

        guard let lastPushUptime, nowUptime.isFinite, lastPushUptime.isFinite else {
            return .pushImmediately
        }
        let elapsed = nowUptime - lastPushUptime
        if elapsed < 0 || elapsed >= minimumInterval {
            return .pushImmediately
        }
        return .deferBy(max(0.05, minimumInterval - elapsed))
    }
}

@MainActor
final class DownloadLiveActivityCoordinator {
    static let shared = DownloadLiveActivityCoordinator()

    private static let completionDisplayDuration: TimeInterval = 4

    private init() {
        #if canImport(ActivityKit)
        observeAppLifecycle()
        #endif
    }

    #if canImport(ActivityKit)
    private var currentActivityID: String?
    private var isRequestInFlight = false
    private var lastPushedState: DownloadActivityContentState?
    private var lastPushUptime: TimeInterval?
    private var pendingDeferredState: DownloadActivityContentState?
    private var deferredUpdateTask: Task<Void, Never>?
    private var completionDismissTask: Task<Void, Never>?
    private var completionDismissDeadline: Date?
    private var completionFinalState: DownloadActivityContentState?
    private var pendingCreationState: DownloadActivityContentState?
    private var latestDesiredState: DownloadActivityContentState?
    private var operationTail: Task<Void, Never>?
    private var lifecycleGeneration: UInt64 = 0

    private var hasActiveOrPendingActivity: Bool {
        if isRequestInFlight { return true }
        return activeActivityIDIfValid() != nil
    }
    #endif

    func sync(with state: DownloadActivityState) {
        #if canImport(ActivityKit)
        syncContentState(state.contentState)
        #endif
    }

    func cleanupOrphanedActivitiesOnLaunch() {
        #if canImport(ActivityKit)
        let retainedID = currentActivityID
        let orphanIDs = Activity<DownloadActivityAttributes>.activities
            .map(\.id)
            .filter { $0 != retainedID }
        guard !orphanIDs.isEmpty else { return }
        PlayerLog.log("[LiveActivity] cleaning up \(orphanIDs.count) orphaned download activity(ies)")
        enqueueOperation {
            for id in orphanIDs {
                await Self.endActivity(id: id, finalState: nil, dismissAfter: nil)
            }
        }
        #endif
    }

    #if canImport(ActivityKit)
    private func observeAppLifecycle() {
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                DownloadLiveActivityCoordinator.shared.handleWillEnterForeground()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                DownloadLiveActivityCoordinator.shared.handleWillEnterForeground()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                DownloadLiveActivityCoordinator.shared.handleDidEnterBackground()
            }
        }
    }

    private func handleWillEnterForeground() {
        guard let pending = pendingCreationState else { return }
        guard !hasActiveOrPendingActivity else {
            pendingCreationState = nil
            return
        }
        let stateToCreate = latestDesiredState ?? pending
        pendingCreationState = nil
        guard stateToCreate.status == .downloading else { return }
        PlayerLog.log("[LiveActivity] retrying deferred creation on foreground")
        syncContentState(stateToCreate)
    }

    private func handleDidEnterBackground() {
        guard completionDismissTask != nil else { return }
        let finalState = completionFinalState
        let deadline = completionDismissDeadline ?? Date().addingTimeInterval(Self.completionDisplayDuration)
        cancelCompletionDismissWindow()
        endCurrentActivity(finalState: finalState, dismissAfter: max(Date(), deadline), reason: "completedInBackground")
    }

    private func enqueueOperation(_ work: @escaping @Sendable () async -> Void) {
        let previous = operationTail
        operationTail = Task {
            await previous?.value
            await work()
        }
    }

    private func syncContentState(_ nextState: DownloadActivityContentState?) {
        latestDesiredState = nextState

        guard let nextState else {
            pendingCreationState = nil
            cancelCompletionDismissWindow()
            endCurrentActivity(finalState: nil, dismissAfter: nil, reason: "immediate")
            return
        }

        switch nextState.status {
        case .downloading:
            cancelCompletionDismissWindow()
            if ensureActiveActivity(initialState: nextState) {
                return
            }
            scheduleOrPushUpdate(nextState)

        case .paused, .failed:
            cancelCompletionDismissWindow()
            if !hasActiveOrPendingActivity {
                if pendingCreationState != nil {
                    pendingCreationState = nextState
                }
                return
            }
            cancelDeferredUpdate()
            pushUpdate(nextState, staleDate: Date().addingTimeInterval(3600))

        case .completed:
            pendingCreationState = nil
            cancelDeferredUpdate()
            guard hasActiveOrPendingActivity else {
                clearTrackingState()
                return
            }
            PlayerLog.log(
                "[LiveActivity] completed batch \(nextState.completedCount)/\(nextState.batchTotalCount)"
            )
            if UIApplication.shared.applicationState == .active {
                let dismissDeadline = Date().addingTimeInterval(Self.completionDisplayDuration)
                pushUpdate(nextState, staleDate: dismissDeadline)
                armCompletionDismissWindow(finalState: nextState, deadline: dismissDeadline)
            } else {
                let dismissAt = Date().addingTimeInterval(Self.completionDisplayDuration)
                endCurrentActivity(finalState: nextState, dismissAfter: dismissAt, reason: "completed")
            }
        }
    }

    private func activeActivityIDIfValid() -> String? {
        guard let id = currentActivityID else { return nil }
        if let activity = Activity<DownloadActivityAttributes>.activities.first(where: { $0.id == id }),
           activity.activityState == .active {
            return id
        }
        currentActivityID = nil
        lastPushedState = nil
        lastPushUptime = nil
        return nil
    }

    /// Starts a new Live Activity (or reuses an existing active one) if none is tracked.
    /// Returns `true` if a new request was enqueued with `initialState` (no redundant update needed).
    private func ensureActiveActivity(initialState: DownloadActivityContentState) -> Bool {
        if hasActiveOrPendingActivity {
            return false
        }
        if let existingActive = Activity<DownloadActivityAttributes>.activities.first(where: {
            $0.activityState == .active
        }) {
            currentActivityID = existingActive.id
            pendingCreationState = nil
            return false
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            return false
        }
        if UIApplication.shared.applicationState == .background {
            pendingCreationState = initialState
            PlayerLog.log("[LiveActivity] deferred start while app is backgrounded")
            return true
        }

        lifecycleGeneration &+= 1
        let expectedGeneration = lifecycleGeneration
        isRequestInFlight = true
        pendingCreationState = nil
        lastPushedState = initialState
        lastPushUptime = ProcessInfo.processInfo.systemUptime
        cancelDeferredUpdate()

        let staleDate = Date().addingTimeInterval(120)
        enqueueOperation { [weak self] in
            await Self.endAllExistingActivities()
            let result = Self.requestActivity(initialState: initialState, staleDate: staleDate)
            await MainActor.run {
                guard let self else { return }
                self.isRequestInFlight = false
                switch result {
                case .success(let newID):
                    guard self.lifecycleGeneration == expectedGeneration else {
                        Task {
                            await Self.endActivity(id: newID, finalState: nil, dismissAfter: nil)
                        }
                        return
                    }
                    self.currentActivityID = newID
                    PlayerLog.log(
                        "[LiveActivity] started id=\(newID) batch=\(initialState.batchTotalCount)"
                    )
                case .failure(let error):
                    if self.lifecycleGeneration == expectedGeneration {
                        self.lastPushedState = nil
                        self.lastPushUptime = nil
                        if self.latestDesiredState?.status == .downloading {
                            self.pendingCreationState = self.latestDesiredState
                        }
                    }
                    PlayerLog.log("[LiveActivity] failed to start: \(error.localizedDescription)")
                }
            }
        }
        return true
    }

    private func scheduleOrPushUpdate(_ nextState: DownloadActivityContentState) {
        guard hasActiveOrPendingActivity else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let decision = DownloadLiveActivityUpdatePolicy.decision(
            previous: lastPushedState,
            next: nextState,
            lastPushUptime: lastPushUptime,
            nowUptime: now
        )
        switch decision {
        case .ignore:
            return
        case .pushImmediately:
            cancelDeferredUpdate()
            pushUpdate(nextState, staleDate: Date().addingTimeInterval(120))
        case .deferBy(let delay):
            pendingDeferredState = nextState
            guard deferredUpdateTask == nil else { return }
            deferredUpdateTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled, let self else { return }
                self.deferredUpdateTask = nil
                guard let pending = self.pendingDeferredState,
                      self.hasActiveOrPendingActivity else {
                    self.pendingDeferredState = nil
                    return
                }
                self.pendingDeferredState = nil
                self.pushUpdate(pending, staleDate: Date().addingTimeInterval(120))
            }
        }
    }

    private func pushUpdate(
        _ state: DownloadActivityContentState,
        staleDate: Date?
    ) {
        let expectedGeneration = lifecycleGeneration
        lastPushedState = state
        lastPushUptime = ProcessInfo.processInfo.systemUptime
        enqueueOperation { [weak self] in
            let targetID: String? = await MainActor.run {
                guard let self, self.lifecycleGeneration == expectedGeneration else { return nil }
                return self.currentActivityID
            }
            guard let targetID else { return }
            await Self.updateActivity(id: targetID, state: state, staleDate: staleDate)
        }
    }

    private func armCompletionDismissWindow(
        finalState: DownloadActivityContentState,
        deadline: Date
    ) {
        cancelCompletionDismissWindow()
        completionFinalState = finalState
        completionDismissDeadline = deadline
        let expectedGeneration = lifecycleGeneration
        let delay = max(0.1, deadline.timeIntervalSinceNow)
        completionDismissTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self,
                  self.lifecycleGeneration == expectedGeneration else { return }
            self.completionDismissTask = nil
            let stateToEnd = self.completionFinalState
            self.completionFinalState = nil
            self.completionDismissDeadline = nil
            self.endCurrentActivity(finalState: stateToEnd, dismissAfter: nil, reason: "completionWindowElapsed")
        }
    }

    private func cancelCompletionDismissWindow() {
        completionDismissTask?.cancel()
        completionDismissTask = nil
        completionDismissDeadline = nil
        completionFinalState = nil
    }

    private func endCurrentActivity(
        finalState: DownloadActivityContentState?,
        dismissAfter: Date?,
        reason: String
    ) {
        cancelDeferredUpdate()
        let hadActivity = currentActivityID != nil || isRequestInFlight
        let knownID = currentActivityID
        lifecycleGeneration &+= 1
        clearTrackingState()
        guard hadActivity else { return }

        enqueueOperation {
            if let knownID {
                await Self.endActivity(id: knownID, finalState: finalState, dismissAfter: dismissAfter)
            } else {
                await Self.endAllExistingActivities(finalState: finalState, dismissAfter: dismissAfter)
            }
        }
        PlayerLog.log("[LiveActivity] ended (\(reason))")
    }

    private nonisolated static func requestActivity(
        initialState: DownloadActivityContentState,
        staleDate: Date?
    ) -> Result<String, Error> {
        let attributes = DownloadActivityAttributes(batchID: UUID().uuidString)
        let content = ActivityContent(state: initialState, staleDate: staleDate)
        do {
            let activity = try Activity.request(
                attributes: attributes,
                content: content,
                pushType: nil
            )
            return .success(activity.id)
        } catch {
            return .failure(error)
        }
    }

    private nonisolated static func updateActivity(
        id: String,
        state: DownloadActivityContentState,
        staleDate: Date?
    ) async {
        guard let activity = Activity<DownloadActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        let content = ActivityContent(state: state, staleDate: staleDate)
        await activity.update(content)
    }

    private nonisolated static func endActivity(
        id: String,
        finalState: DownloadActivityContentState?,
        dismissAfter: Date?
    ) async {
        guard let activity = Activity<DownloadActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        let content = finalState.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = dismissAfter.map { .after($0) } ?? .immediate
        await activity.end(content, dismissalPolicy: policy)
    }

    private nonisolated static func endAllExistingActivities(
        finalState: DownloadActivityContentState? = nil,
        dismissAfter: Date? = nil
    ) async {
        let existingIDs = Activity<DownloadActivityAttributes>.activities.map(\.id)
        for id in existingIDs {
            await endActivity(id: id, finalState: finalState, dismissAfter: dismissAfter)
        }
    }

    private func cancelDeferredUpdate() {
        deferredUpdateTask?.cancel()
        deferredUpdateTask = nil
        pendingDeferredState = nil
    }

    private func clearTrackingState() {
        currentActivityID = nil
        lastPushedState = nil
        lastPushUptime = nil
        pendingDeferredState = nil
    }
    #endif
}
