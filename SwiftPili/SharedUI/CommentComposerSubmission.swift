import Foundation
import Observation
import SwiftUI

enum CommentSendFailure: Equatable, Sendable {
    case offline
    case rejected
    case authentication
    case rateLimited
    case unconfirmed

    init(_ error: BiliError) {
        switch error {
        case .network(let underlying):
            let ns = underlying as NSError
            let notDispatched: [URLError.Code] = [.notConnectedToInternet, .cannotFindHost, .dnsLookupFailed,
                                                   .cannotConnectToHost, .secureConnectionFailed]
            self = ns.domain == NSURLErrorDomain && notDispatched.contains(where: { $0.rawValue == ns.code })
                ? .offline : .unconfirmed
        case .httpError(let status, _):
            if status == 429 { self = .rateLimited }
            else if status == 401 { self = .authentication }
            else if status == 408 || status >= 500 { self = .unconfirmed }
            else { self = .rejected }
        case .apiError(let code, _):
            self = code == -101 ? .authentication : .rejected
        case .authRequired: self = .authentication
        case .decodingFailed: self = .unconfirmed
        }
    }

    var message: LocalizedStringResource {
        switch self {
        case .offline: "Comment not sent. Check your connection."
        case .rejected: "Comment couldn't be sent. Check what you wrote and try again."
        case .authentication: "Sign in again to send your comment."
        case .rateLimited: "Too many attempts. Try again later."
        case .unconfirmed: "Couldn't confirm whether your comment was sent."
        }
    }
}

@MainActor
@Observable
final class CommentSendCooldown {
    private(set) var deadline: Date?

    func register(_ error: BiliError, now: Date = .now) {
        guard case .httpError(429, let retryAfter) = error else { return }
        let seconds = retryAfter.flatMap { $0.isFinite && $0 > 0 ? $0 : nil } ?? 30
        deadline = max(deadline ?? now, now.addingTimeInterval(seconds))
    }

    func isWaiting(at date: Date = .now) -> Bool { deadline.map { $0 > date } ?? false }
}

struct CommentComposerSubmission: Sendable {
    struct Attempt: Equatable, Sendable {
        fileprivate let identifier: UUID
        fileprivate let draftRevision: UInt64
    }

    private var draftRevision: UInt64 = 0
    private var activeAttempt: Attempt?
    private var latestAttempt: Attempt?

    var isSending: Bool { activeAttempt != nil }

    mutating func draftDidChange() {
        draftRevision &+= 1
    }

    mutating func begin() -> Attempt? {
        guard activeAttempt == nil else { return nil }
        let attempt = Attempt(identifier: UUID(), draftRevision: draftRevision)
        activeAttempt = attempt
        latestAttempt = attempt
        return attempt
    }

    @discardableResult
    mutating func finish(_ attempt: Attempt) -> Bool {
        guard activeAttempt == attempt else { return false }
        activeAttempt = nil
        return true
    }

    func isActive(_ attempt: Attempt) -> Bool { activeAttempt == attempt }

    func canApply(_ attempt: Attempt) -> Bool {
        latestAttempt == attempt && draftRevision == attempt.draftRevision
    }
}

struct CommentComposerDraftID: Hashable, Sendable {
    fileprivate let value = UUID()
}

@MainActor
struct CommentComposerDraftAccess {
    let id: CommentComposerDraftID
    let text: Binding<String>
    let pictures: Binding<[ComposedPicture]>
    let selection: Binding<NSRange?>
    // Editor writes are tied to one activation. An admitted upload may outlive it.
    let isEditorCurrent: () -> Bool
    let uploadScope: CommentComposerUploadScope
}

@MainActor
@Observable
final class CommentComposerDraft {
    private(set) var id = CommentComposerDraftID()
    private(set) var text = ""
    private(set) var pictures: [ComposedPicture] = []
    struct SendFeedback: Equatable {
        let id = UUID()
        let failure: CommentSendFailure
    }

    private(set) var sendFeedback: SendFeedback?
    // Preserve the duplicate-post guard even if the draft is edited after an ambiguous receipt.
    private(set) var needsDeliveryCheck = false
    @ObservationIgnored private var selection: NSRange?
    var submission = CommentComposerSubmission()
    let upload = CommentComposerUploadOwner()
    @ObservationIgnored var sendTask: Task<Void, Never>?

    var hasContent: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !pictures.isEmpty
    }

    func updateText(_ value: String) {
        guard text != value else { return }
        draftDidChange()
        text = value
    }

    func updatePictures(_ value: [ComposedPicture]) {
        guard pictures != value else { return }
        draftDidChange()
        pictures = value
    }

    func draftDidChange() {
        submission.draftDidChange()
        if !needsDeliveryCheck { sendFeedback = nil }
    }

    func beginSubmission(cooldown: CommentSendCooldown, now: Date = .now) -> CommentComposerSubmission.Attempt? {
        guard !needsDeliveryCheck, !cooldown.isWaiting(at: now), !upload.isUploading,
              let attempt = submission.begin() else { return nil }
        sendFeedback = nil
        return attempt
    }

    func recordFailure(_ failure: CommentSendFailure, for attempt: CommentComposerSubmission.Attempt) {
        guard submission.isActive(attempt), failure == .unconfirmed || submission.canApply(attempt) else { return }
        needsDeliveryCheck = failure == .unconfirmed
        sendFeedback = SendFeedback(failure: failure)
    }

    func acknowledgeDeliveryCheck() {
        guard needsDeliveryCheck else { return }
        needsDeliveryCheck = false
        sendFeedback = nil
    }

    func finishSubmission(_ attempt: CommentComposerSubmission.Attempt) {
        if submission.finish(attempt) { sendTask = nil }
    }

    func clearContent() {
        acknowledgeDeliveryCheck()
        draftDidChange()
        text = ""
        pictures = []
        selection = nil
    }

    func renewIdentity() {
        id = CommentComposerDraftID()
        upload.retire()
    }

    func access(
        id capturedID: CommentComposerDraftID,
        isStored: @escaping @MainActor () -> Bool,
        isEditorCurrent: @escaping @MainActor () -> Bool
    ) -> CommentComposerDraftAccess {
        let isDraftCurrent: @MainActor () -> Bool = { [weak self] in
            self?.id == capturedID && isStored()
        }
        let canEdit: @MainActor () -> Bool = { isDraftCurrent() && isEditorCurrent() }
        return CommentComposerDraftAccess(
            id: capturedID,
            text: Binding(
                get: { isDraftCurrent() ? self.text : "" },
                set: { if canEdit() { self.updateText($0) } }
            ),
            // The upload task captures this binding and can outlive the selected reply target.
            pictures: Binding(
                get: { isDraftCurrent() ? self.pictures : [] },
                set: { if isDraftCurrent() { self.updatePictures($0) } }
            ),
            selection: Binding(
                get: { isDraftCurrent() ? self.selection : nil },
                set: { if canEdit(), self.selection != $0 { self.selection = $0 } }
            ),
            isEditorCurrent: canEdit,
            uploadScope: CommentComposerUploadScope(
                owner: upload,
                context: .init(owner: capturedID.value, sourceRevision: 0, replacementEpoch: 0),
                isCurrent: isDraftCurrent,
                onAdmission: { [weak self] in
                    if isDraftCurrent() { self?.draftDidChange() }
                }
            )
        )
    }
}

/// Slots belong to one account and content source. Looking up an empty slot from a SwiftUI body
/// only populates this cache. The selected slot's contents are observed independently.
@MainActor
final class CommentComposerDrafts {
    let identifier = UUID()
    let sessionGeneration: UUID
    let sendCooldown = CommentSendCooldown()
    private var drafts: [Int?: CommentComposerDraft] = [:]

    init(sessionGeneration: UUID) {
        self.sessionGeneration = sessionGeneration
    }

    subscript(parent: Int?) -> CommentComposerDraft {
        if let draft = drafts[parent] { return draft }
        let draft = CommentComposerDraft()
        drafts[parent] = draft
        return draft
    }

    func cancelSends() {
        for draft in drafts.values { draft.sendTask?.cancel() }
    }

    func retire() {
        cancelSends()
        for draft in drafts.values { draft.upload.retire() }
    }
}
