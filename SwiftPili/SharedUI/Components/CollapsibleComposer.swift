import Observation
import SwiftUI

@MainActor
@Observable
final class CommentComposerFocus {
    struct Command: Equatable {
        enum Action { case request, dismiss }

        let id = UUID()
        let action: Action
    }

    private(set) var command: Command?

    func request() {
        command = Command(action: .request)
    }

    func dismiss() {
        command = Command(action: .dismiss)
    }
}

@MainActor
@Observable
final class CommentComposerPresentation {
    var isExpanded = false
}

struct CollapsibleComposer: View {
    @AppMotion private var motion
    @Binding var text: String
    @Binding var pictures: [ComposedPicture]
    var placeholder: String
    var replyBanner: String?
    var isSending = false
    var sendError: String?
    var sendFeedback: CommentComposerDraft.SendFeedback?
    var sendCooldown: CommentSendCooldown?
    var focus: CommentComposerFocus
    var onCancelReply: (() -> Void)?
    var onSend: () -> Void
    var onCheckDelivery: (() -> Void)?
    var allowsCollapseAfterSend: () -> Bool = { true }
    var uploadScope: CommentComposerUploadScope?
    var isInteractionCurrent: () -> Bool = { true }

    var selection: Binding<NSRange?>?
    var expansion: Binding<Bool>?
    var observedExpansion: Binding<Bool>?
    var showsLauncher = true
    var ignoresContainerBottomSafeArea = false

    @State private var isLocallyExpanded = false

    private var usesExternalAuthority: Bool { expansion != nil }
    private var expansionBinding: Binding<Bool> { expansion ?? observedExpansion ?? $isLocallyExpanded }
    private var isExpanded: Bool { expansionBinding.wrappedValue }

    var body: some View {
        CommentComposerMorphContainer(
            isExpanded: isExpanded,
            hasDraft: hasDraft,
            sourceIdentity: selection == nil ? uploadScope.map { AnyHashable($0.context.sourceIdentity) } : nil,
            showsLauncher: showsLauncher,
            ignoresContainerBottomSafeArea: ignoresContainerBottomSafeArea,
            onExpand: {
                guard isInteractionCurrent() else { return }
                expand()
            },
            expandedComposer: { composerBar }
        )
        .frame(maxWidth: ReadableWidth.feed)
        .frame(maxWidth: .infinity)
        .onChange(of: replyBanner) {
            guard !usesExternalAuthority, isInteractionCurrent() else { return }
            if replyBanner != nil {
                expand()
            } else {
                collapseIfNothingDrafted()
            }
        }
        .onChange(of: focus.command) { _, command in
            guard command?.action == .request, !usesExternalAuthority,
                  isInteractionCurrent(), !isExpanded else { return }
            openForFocusRequest()
        }
        .onChange(of: uploadScope?.context) {
            guard !usesExternalAuthority, isInteractionCurrent() else { return }
            if allowsCollapseAfterSend() { collapseIfNothingDrafted() }
        }
        .onChange(of: isSending) {
            guard !usesExternalAuthority, isInteractionCurrent() else { return }
            if !isSending, allowsCollapseAfterSend() { collapseIfNothingDrafted() }
        }
    }

    private var composerBar: some View {
        CommentComposerBar(
            text: $text,
            pictures: $pictures,
            placeholder: placeholder,
            replyBanner: replyBanner,
            isSending: isSending,
            sendError: sendError,
            sendFeedback: sendFeedback,
            sendCooldown: sendCooldown,
            focus: focus,
            autoFocusOnAppear: isExpanded && !isSending,
            usesExternalMorphSurface: true,
            onCancelReply: {
                guard isInteractionCurrent() else { return }
                onCancelReply?()
            },
            onCollapse: collapse,
            onSend: {
                guard isExpanded, isInteractionCurrent() else { return }
                onSend()
            },
            onCheckDelivery: onCheckDelivery,
            uploadScope: uploadScope,
            isInteractionCurrent: { isExpanded && isInteractionCurrent() },
            selection: selection
        )
        .id(selection == nil ? uploadScope?.context.sourceIdentity : nil)
        .id(AuthManager.shared.sessionGeneration)
    }

    static var composerPanelTransition: AnyTransition { .opacity }

    static var composerExpandAnimation: Animation { KeyboardAnimation.panelExpand }

    static var composerCollapseAnimation: Animation { KeyboardAnimation.panelCollapse }

    static var composerPanelAnimation: Animation { composerExpandAnimation }

    private func expand() {
        guard isInteractionCurrent(), uploadScope?.isCurrent() ?? true else { return }
        if !isExpanded {
            PlayerLog.log("[Composer] expanding from launcher (collapsible)")
            expansionBinding.wrappedValue = true
        }
        focus.request()
    }

    private func openForFocusRequest() {
        guard isInteractionCurrent(), uploadScope?.isCurrent() ?? true, !isExpanded else { return }
        PlayerLog.log("[Composer] expanding for focus request (collapsible)")
        expansionBinding.wrappedValue = true
    }

    private func collapse() {
        guard isInteractionCurrent(), isExpanded else { return }
        focus.dismiss()
        PlayerLog.log(
            "[Composer] collapsing to launcher (collapsible) draft=\(hasDraft ? 1 : 0)"
        )
        expansionBinding.wrappedValue = false
    }

    private func collapseIfNothingDrafted() {
        guard isInteractionCurrent(), !hasDraft else { return }
        if isExpanded {
            collapse()
        } else {
            focus.dismiss()
        }
    }

    private var hasDraft: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !pictures.isEmpty
            || replyBanner != nil
    }
}
