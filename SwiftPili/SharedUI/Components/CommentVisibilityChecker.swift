import Foundation

/// Checks whether a posted comment is publicly visible. Feedback goes through `AppNoticeCenter`;
/// the anonymous probe stays behind the `commentTools` gate.
@MainActor
enum CommentVisibilityChecker {
	enum Outcome: Equatable {
		case visible
		case notFound
		case unavailable
		case indeterminate
	}

	@discardableResult
	static func checkOwnComment(
		oid: Int, type: Int, rpid: Int, root: Int? = nil
	) async -> Outcome {
		guard let access = ExperimentalSettingsStore.shared.captureAccess(.commentTools) else {
			AppNoticeCenter.shared.show(
				String(localized: "Comment tools are unavailable. Enable them in Settings to check visibility."),
				style: .warning
			)
			return .unavailable
		}
		AppNoticeCenter.shared.show(String(localized: "Checking comment visibility…"), style: .progress)
		let outcome = await probe(delays: [0, 4], isCurrent: { access.isValid }) {
			await CommentAPI.checkCommentVisibleAnonymously(
				oid: oid, rpid: rpid, root: root, type: type, access: access
			)
		}
		report(outcome)
		return outcome
	}

	static func verifyAfterPosting(
		oid: Int, type: Int, rpid: Int, root: Int? = nil,
		verification: ExperimentalAutoVerifyReceipt?,
		isStillRelevant: (@MainActor () -> Bool)? = nil,
		present: (@MainActor (String, ToastMessage.Style) -> Void)? = nil
	) {
		guard let verification,
			  ExperimentalSettingsStore.shared.isCurrentAutoVerification(verification),
			  isStillRelevant?() ?? true else { return }
		let show: @MainActor (String, ToastMessage.Style) -> Void = present ?? { text, style in
			AppNoticeCenter.shared.show(text, style: style)
		}
		show(String(localized: "Comment posted. Checking visibility…"), .progress)
		let session = AuthManager.shared.sessionGeneration
		Task { @MainActor in
			let isCurrent: @MainActor () -> Bool = {
				AuthManager.shared.sessionGeneration == session
					&& ExperimentalSettingsStore.shared.isCurrentAutoVerification(verification)
					&& (isStillRelevant?() ?? true)
			}
			let outcome = await probe(delays: [3, 12, 30], isCurrent: isCurrent) {
				await CommentAPI.checkCommentVisibleAnonymously(
					oid: oid, rpid: rpid, root: root, type: type,
					access: verification.access, operation: verification.permit
				)
			}
			guard isCurrent() else { return }
			report(outcome, afterPosting: true, present: show)
		}
	}

	static func report(
		_ outcome: Outcome, afterPosting: Bool = false,
		present: @MainActor (String, ToastMessage.Style) -> Void = { AppNoticeCenter.shared.show($0, style: $1) }
	) {
		switch outcome {
		case .visible:
			present(String(localized: "Comment is publicly visible"), .success)
		case .notFound, .indeterminate:
			if afterPosting {
				present(String(localized: "Comment posted. Public visibility is not yet confirmed."), .warning)
			} else {
				present(outcome == .notFound ? String(localized: "Comment not found in public results yet.")
					: String(localized: "Unable to determine visibility"), .warning)
			}
		case .unavailable:
			break
		}
	}

	static func probe(
		delays: [Double],
		isCurrent: @MainActor () -> Bool,
		check: @MainActor () async -> CommentAPI.CommentVisibility
	) async -> Outcome {
		var sawUnknown = false
		for delay in delays {
			if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
			guard !Task.isCancelled, isCurrent() else { return .unavailable }
			let visibility = await check()
			guard !Task.isCancelled, isCurrent() else { return .unavailable }
			switch visibility {
			case .visible: return .visible
			case .notFound: break
			case .unknown: sawUnknown = true
			}
		}
		return sawUnknown || delays.isEmpty ? .indeterminate : .notFound
	}
}
