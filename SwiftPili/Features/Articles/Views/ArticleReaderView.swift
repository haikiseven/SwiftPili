import Observation
import SwiftUI
import UIKit

struct ArticleReaderView: View {
    let cvid: Int
    @State private var viewModel = ArticleReaderViewModel()
    @State private var authorRelationship = DetailAuthorRelationship()
    @State private var previewImages: ImagePreviewItem?
    @State private var comments = ArticleCommentPresentation()
    @State private var showTypographyPopover = false
    @State private var containerSize = WindowMetricsFallback.currentSize
    private let readerPreferences = ArticleReaderPreferences.shared
    @Environment(AppCoordinator.self) private var coordinator
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private var usesSplit: Bool {
        DetailSplitPolicy.usesSplit(
            isRegularWidth: horizontalSizeClass == .regular,
            containerSize: containerSize
        )
    }

    private struct ArticleSourceCapture {
        let model: ArticleReaderViewModel
        let requestedCvid: Int
        let source: ArticleReaderViewModel.SourceReceipt?
    }

    private var authorScope: DetailAuthorRelationship.Scope? {
        DetailAuthorRelationship.Scope(content: .article(cvid), mid: viewModel.header.author?.mid)
    }

    private var articleURL: URL {
        URL(string: "https://www.bilibili.com/read/cv\(cvid)")!
    }

    var body: some View {
        let account = BlocklistManager.AccountSource.capture()
        Group {
            if viewModel.parseFailed, !viewModel.isLoading {
                webFallback
            } else {
                nativeReader
            }
        }
        .appAmbientBrowseBackground()
        .navigationTitle(viewModel.header.title ?? String(localized: "Article"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !viewModel.parseFailed {
                    Button {
                        showTypographyPopover.toggle()
                    } label: {
                        Image(systemName: "textformat.size")
                            .foregroundStyle(.primary)
                    }
                    .accessibilityLabel(Text("Reader Typography"))
                    .popover(isPresented: $showTypographyPopover, arrowEdge: .top) {
                        ArticleTypographyPopover(preferences: readerPreferences)
                            .presentationCompactAdaptation(.popover)
                    }
                }
            }
        }
        .onChange(of: account) {
            guard !comments.isCurrentAccount else { return }
            comments.commentFocus.dismiss()
            comments = ArticleCommentPresentation()
        }
        .task(id: account) { await viewModel.load(cvid: cvid) }
        .task(id: authorScope) { await refreshAuthorRelationship(authorScope) }
        .biliHandoffActivity(
            cvid > 0 ? .article(cvid: cvid, title: viewModel.header.title ?? "") : nil
        )
    }

    // MARK: - Native reader

    private var nativeReader: some View {
        let capture = sourceCapture
        let model = capture.model
        let requestedCvid = capture.requestedCvid
        let comments = comments
        let composerVisible = comments.isCurrentAccount && capture.source != nil
            && AuthManager.shared.isLoggedIn && !model.blocks.isEmpty && !model.commentsClosed
        return Group {
            if usesSplit {
                articleSplit(capture: capture, composerVisible: composerVisible)
            } else {
                ZStack(alignment: .bottom) {
                    commentFeed(
                        capture: capture,
                        headerItems: articleHeaderItems(capture: capture),
                        layout: .singleColumn(
                            composerVisible: composerVisible,
                            composerExpanded: comments.isExpanded
                        )
                    )

                    if composerVisible, comments.isExpanded {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                comments.commentFocus.dismiss()
                                comments.isExpanded = false
                            }
                    }

                    if composerVisible {
                        ArticleCommentComposerOverlay(
                            viewModel: model,
                            cvid: requestedCvid,
                            state: comments
                        )
                    }
                }
            }
        }
        .detailContainerSize { size in
            if containerSize != size { containerSize = size }
        }
        .contentLinks(presentsFeedback: false, handlesURLs: true, isCurrent: {
            viewModel === model && cvid == requestedCvid
        })
        .sheet(item: comments.threadBinding) { root in
            if comments.isCurrentAccount {
                threadSheet(for: root, comments: comments)
            }
        }
        .imagePreview(item: $previewImages)
    }

    private func threadSheet(for root: CommentThreadTarget, comments: ArticleCommentPresentation) -> some View {
        NavigationStack {
            CommentThreadView(
                oid: root.oid,
                rootComment: root.root,
                highlightRpid: root.highlightRpid,
                type: root.type,
                upMid: viewModel.info?.mid,
                onAvatarTap: { mid in
                    guard comments.isCurrentAccount else { return }
                    comments.thread = nil
                    coordinator.navigate(to: .userSpace(mid))
                }
            )
            .id(root.id)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        comments.thread = nil
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .tint(Color.primary)
                    .accessibilityLabel(Text("Close"))
                }
            }
        }
        .appAdaptiveSheet(padSizing: .page)
        .dismissingSheetOnBiliLink(coordinator: coordinator) { comments.thread = nil }
    }

    private func refreshAuthorRelationship(_ scope: DetailAuthorRelationship.Scope?) async {
        await authorRelationship.load(scope, isCurrent: { authorScope == scope })
    }

    private func articleHeader(availableWidth: CGFloat?) -> ArticleReaderHeader {
        let scope = authorScope
        let content = viewModel.header
        return ArticleReaderHeader(
            content: content,
            availableWidth: availableWidth,
            relationship: authorRelationship.presentation(for: scope),
            onAuthor: {
                if let author = content.author { coordinator.navigate(to: .userSpace(author.mid)) }
            },
            onFollow: { authorRelationship.toggle(scope, isCurrent: { authorScope == scope }) },
            onRetry: { Task { await refreshAuthorRelationship(scope) } }
        )
    }

    private func articleHeaderItems(capture: ArticleSourceCapture) -> [UIKitCommentFeedItem] {
        let model = capture.model
        var headerItems: [UIKitCommentFeedItem] = []
        let headerFP = ArticleHeaderFingerprint(
            content: model.header, relationship: authorRelationship.presentation(for: authorScope)
        )
        headerItems.append(UIKitCommentFeedItem(id: "article-header", fingerprint: headerFP) {
            ArticleWidthCell { width in
                articleHeader(availableWidth: width)
            }
        })
        let typography = readerPreferences.snapshot
        for item in model.indexedBlocks {
            headerItems.append(UIKitCommentFeedItem(
                id: "article-block-\(item.id)",
                fingerprint: ArticleBlockFingerprint(
                    block: item.block,
                    imageIndex: item.imageIndex,
                    typography: typography
                )
            ) {
                ArticleWidthCell { width in
                    ArticleBlockView(
                        block: item.block,
                        availableWidth: width,
                        typography: typography
                    ) {
                        previewImages = ImagePreviewItem(urls: model.imageURLs, index: item.imageIndex ?? 0)
                    }
                }
            })
        }
        if model.isLoading, model.blocks.isEmpty {
            headerItems.append(UIKitCommentFeedItem(id: "article-loading", fingerprint: 0) {
                HStack { Spacer(); ProgressView(); Spacer() }
                    .padding(.vertical, 60)
            })
        }
        if !model.blocks.isEmpty {
            headerItems.append(UIKitCommentFeedItem(id: "article-actions", fingerprint: capture.source) {
                articleActions(for: capture)
            })
            let commentsHeaderFP = ArticleCommentsHeaderFingerprint(
                commentTotal: model.commentTotal
            )
            headerItems.append(UIKitCommentFeedItem(id: "article-comments-header", fingerprint: commentsHeaderFP, nativeView: {
                let separator = UIView()
                separator.backgroundColor = .separator
                separator.heightAnchor.constraint(equalToConstant: 0.5).isActive = true
                let heading = CommentSectionHeading.makeView(total: commentsHeaderFP.commentTotal)
                heading.addArrangedSubview(UIView())
                let stack = UIStackView(arrangedSubviews: [separator, heading])
                stack.axis = .vertical
                stack.spacing = 14
                return stack
            }))
        }
        return headerItems
    }

    private func articleFooterState(
        model: ArticleReaderViewModel, showsInitialSkeletons: Bool
    ) -> ArticleFooterFingerprint? {
        guard !model.blocks.isEmpty else { return nil }
        if model.commentsClosed {
            return ArticleFooterFingerprint(
                commentsClosed: true, isLoading: false, isEmpty: false, hasLoaded: true, failure: nil
            )
        }
        guard !showsInitialSkeletons else { return nil }
        let needsFeedback = model.isLoadingComments || model.commentFeedback.failure != nil || model.comments.isEmpty
        guard needsFeedback else { return nil }
        return ArticleFooterFingerprint(
            commentsClosed: false,
            isLoading: model.isLoadingComments,
            isEmpty: model.comments.isEmpty,
            hasLoaded: model.commentFeedback.hasLoaded,
            failure: model.commentFeedback.failure
        )
    }

    private func articleFooterView(
        for state: ArticleFooterFingerprint,
        capture: ArticleSourceCapture,
        receipt: ArticleReaderViewModel.CommentListReceipt?
    ) -> UIView {
        if state.commentsClosed {
            CommentLoadFeedbackView.closed()
        } else {
            commentFeedback(for: capture, receipt: receipt).makeView()
        }
    }

    // MARK: - Web fallback

    private var webFallback: some View {
        ArticleWebView(url: articleURL)
            .ignoresSafeArea(edges: .bottom)
    }
}

private extension ArticleReaderView {
    private var sourceCapture: ArticleSourceCapture {
        let model = viewModel
        let requestedCvid = cvid
        return ArticleSourceCapture(
            model: model,
            requestedCvid: requestedCvid,
            source: model.source(for: requestedCvid)
        )
    }

    private func sourceIsCurrent(_ capture: ArticleSourceCapture) -> Bool {
        guard let source = capture.source else { return false }
        return viewModel === capture.model
            && cvid == capture.requestedCvid
            && capture.model.source(for: capture.requestedCvid) == source
    }

    private func commentRow(_ comment: CommentResult.CommentItem, capture: ArticleSourceCapture) -> CommentRowView {
        let model = capture.model
        let requestedCvid = capture.requestedCvid
        return CommentRowView(
            comment: comment,
            upMid: model.info?.mid,
            onReply: { target in
                guard sourceIsCurrent(capture) else { return }
                comments.beginReply(target, model: model, requestedCvid: requestedCvid)
            },
            onViewThread: { root in
                openCommentThread(root, capture: capture)
            },
            onOpenReply: { root, rpid in
                openCommentThread(root, highlightRpid: rpid, capture: capture)
            },
            onImageTap: { item in
                guard sourceIsCurrent(capture) else { return }
                previewImages = item
            },
            onDelete: {
                guard sourceIsCurrent(capture) else { return }
                model.comments.removeAll { $0.rpid == comment.rpid }
            }
        )
    }

    private func openCommentThread(
        _ root: CommentResult.CommentItem, highlightRpid: Int? = nil,
        capture: ArticleSourceCapture
    ) {
        guard sourceIsCurrent(capture), comments.isCurrentAccount else { return }
        let target = CommentThreadTarget(
            oid: capture.requestedCvid, type: 12, root: root, highlightRpid: highlightRpid
        )
        coordinator.contentLinks.cancel()
        comments.thread = target
    }

    private func commentFeedback(
        for capture: ArticleSourceCapture, receipt: ArticleReaderViewModel.CommentListReceipt?
    ) -> CommentLoadFeedbackView {
        let model = capture.model
        let requestedCvid = capture.requestedCvid
        let source = capture.source
        return CommentLoadFeedbackView(
            feedback: model.commentFeedback, isLoading: model.isLoadingComments,
            isEmpty: model.comments.isEmpty, retry: {
                guard viewModel === model, cvid == requestedCvid,
                      let activeSource = source ?? model.source(for: requestedCvid),
                      model.source(for: requestedCvid) == activeSource else { return }
                let request = model.commentFeedback.failure == .pagination
                    ? model.prepareMoreComments(from: receipt) : model.prepareCommentRefresh(from: activeSource)
                if let request { Task { await model.performCommentRequest(request) } }
            }
        )
    }
}

private struct ArticleActionRow: View {
    let viewModel: ArticleReaderViewModel
    let articleURL: URL
    let source: ArticleReaderViewModel.SourceReceipt?
    @State private var showCoinDialog = false

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    guard let source else { return }
                    Task { await viewModel.toggleLike(from: source) }
                } label: {
                    capsuleLabel(isActive: viewModel.liked) {
                        Image(systemName: viewModel.liked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            .appToggleFeedback(isOn: viewModel.liked, userActionInFlight: viewModel.isPerforming(.like))
                        Text(FormatUtils.viewCount(viewModel.likeCount))
                            .monospacedDigit()
                            .appCountFeedback(value: viewModel.likeCount)
                    }
                }
                .buttonStyle(.appControl)
                .disabled(viewModel.isPerforming(.like))
                .accessibilityLabel(Text("Like"))

                Button {
                    if viewModel.remainingCoins >= 2 {
                        showCoinDialog = true
                    } else {
                        performCoin(1)
                    }
                } label: {
                    capsuleLabel(isActive: viewModel.isCoined) {
                        Image(systemName: viewModel.isCoined ? "b.circle.fill" : "b.circle")
                            .appToggleFeedback(isOn: viewModel.isCoined, userActionInFlight: viewModel.isPerforming(.coin))
                        if viewModel.coinStatCount > 0 {
                            Text(FormatUtils.viewCount(viewModel.coinStatCount))
                                .monospacedDigit()
                                .appCountFeedback(value: viewModel.coinStatCount)
                        } else {
                            Text("Coin")
                        }
                    }
                }
                .buttonStyle(.appControl)
                .disabled(viewModel.isMutatingAction)
                .accessibilityLabel(Text("Coin"))
                .confirmationDialog(
                    "Coin this article",
                    isPresented: $showCoinDialog,
                    titleVisibility: .visible
                ) {
                    Button("Give 1 Coin") { performCoin(1) }
                    Button("Give 2 Coins") { performCoin(2) }
                }

                Button {
                    guard let source else { return }
                    Task { await viewModel.toggleFavorite(from: source) }
                } label: {
                    capsuleLabel(isActive: viewModel.favorited) {
                        Image(systemName: viewModel.favorited ? "star.fill" : "star")
                            .appToggleFeedback(isOn: viewModel.favorited, userActionInFlight: viewModel.isPerforming(.favorite))
                        if viewModel.favoriteCount > 0 {
                            Text(FormatUtils.viewCount(viewModel.favoriteCount))
                                .monospacedDigit()
                                .appCountFeedback(value: viewModel.favoriteCount)
                        } else {
                            Text("Favorite")
                        }
                    }
                }
                .buttonStyle(.appControl)
                .disabled(viewModel.isMutatingAction)
                .accessibilityLabel(Text("Favorite"))

                ShareLink(item: articleURL) {
                    capsuleLabel(isActive: false) {
                        Image(systemName: "square.and.arrow.up")
                        Text("Share")
                    }
                }
                .buttonStyle(.appControl)
            }
            .padding(.top, 8)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func performCoin(_ count: Int) {
        guard let source else { return }
        Task { await viewModel.giveCoin(count: count, from: source) }
    }

    private func capsuleLabel<Content: View>(
        isActive: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(spacing: 6) {
            content()
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(isActive ? AnyShapeStyle(.biliAccent) : AnyShapeStyle(.primary))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            isActive
                ? AnyShapeStyle(Color.biliAccent.opacity(0.14))
                : AnyShapeStyle(AppFill.inset),
            in: Capsule()
        )
        .fixedSize(horizontal: true, vertical: false)
    }
}

private struct ArticleTypographyPopover: View {
    @Bindable var preferences: ArticleReaderPreferences

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Reader Typography")
                    .font(.subheadline.weight(.semibold))
                Spacer(minLength: 8)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    preferences.reset()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.caption2.weight(.semibold))
                        Text("Reset")
                            .font(.caption.weight(.medium))
                    }
                    .foregroundStyle(preferences.isDefault ? Color.secondary.opacity(0.45) : Color.biliAccent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(AppFill.inset, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(preferences.isDefault)
            }

            HStack(spacing: 6) {
                ForEach(ArticleTypographyPreset.allCases) { preset in
                    let active = preferences.activePreset == preset
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        preferences.apply(preset)
                    } label: {
                        Text(preset.titleKey)
                            .font(.caption.weight(active ? .semibold : .medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .foregroundStyle(active ? Color.biliAccent : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 7)
                            .frame(maxWidth: .infinity)
                            .background(
                                active ? Color.biliAccent.opacity(0.15) : AppFill.inset,
                                in: Capsule()
                            )
                            .overlay {
                                Capsule()
                                    .strokeBorder(
                                        active ? Color.biliAccent.opacity(0.55) : .clear,
                                        lineWidth: 0.8
                                    )
                            }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Font Size")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: ArticleReaderPreferences.formattedFontScale(preferences.fontScale))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 10) {
                    Image(systemName: "textformat.size.smaller")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: $preferences.fontScale,
                        in: ArticleReaderPreferences.fontScaleRange,
                        step: 0.05
                    )
                    .tint(.biliAccent)
                    .accessibilityLabel(Text("Font Size"))
                    Image(systemName: "textformat.size.larger")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Line Spacing")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text(verbatim: ArticleReaderPreferences.formattedLineSpacing(preferences.lineSpacing))
                        .font(.caption.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.primary)
                }
                HStack(spacing: 10) {
                    Image(systemName: "line.3.horizontal")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Slider(
                        value: $preferences.lineSpacing,
                        in: ArticleReaderPreferences.lineSpacingRange,
                        step: 1.0
                    )
                    .tint(.biliAccent)
                    .accessibilityLabel(Text("Line Spacing"))
                    Image(systemName: "text.alignleft")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
        .frame(minWidth: 280, idealWidth: 300, maxWidth: 320)
        .accentContentBoundary()
    }
}

@MainActor
@Observable
private final class ArticleCommentPresentation {
    struct Capture {
        let model: ArticleReaderViewModel
        let requestedCvid: Int
        let source: ArticleReaderViewModel.SourceReceipt?
        let context: CommentComposerUploadOwner.Context
    }

    private let account = BlocklistManager.AccountSource.capture()
    var isCurrentAccount: Bool { account == BlocklistManager.AccountSource.capture() }

    var isExpanded = false
    var thread: CommentThreadTarget?
    var threadBinding: Binding<CommentThreadTarget?> {
        Binding(get: { self.isCurrentAccount ? self.thread : nil }, set: { self.thread = $0 })
    }

    var commentText = ""
    var commentPictures: [ComposedPicture] = []
    var commentSubmission = CommentComposerSubmission()
    @ObservationIgnored var acceptedCommentClear: Capture?
    var replyTarget: CommentResult.CommentItem?
    @ObservationIgnored let commentFocus = CommentComposerFocus()

    func draftDidChange() {
        commentSubmission.draftDidChange()
        acceptedCommentClear = nil
    }

    func beginReply(
        _ target: CommentResult.CommentItem,
        model: ArticleReaderViewModel,
        requestedCvid: Int
    ) {
        guard isCurrentAccount, model.source(for: requestedCvid) != nil else { return }
        acceptedCommentClear = nil
        if replyTarget?.rpid != target.rpid {
            commentSubmission.draftDidChange()
            model.clearCommentSendError()
        }
        replyTarget = target
        commentFocus.request()
    }
}

private struct ArticleCommentComposerOverlay: View {
    let viewModel: ArticleReaderViewModel
    let cvid: Int
    let state: ArticleCommentPresentation
    @AppMotion private var motion

    var body: some View {
        let composer = currentCapture
        @Bindable var state = state
        CollapsibleComposer(
            text: commentTextBinding(for: composer),
            pictures: commentPicturesBinding(for: composer),
            placeholder: state.replyTarget.map { CommentComposerBar.replyPlaceholder(to: $0.member.uname) }
                ?? String(localized: "Write a comment..."),
            replyBanner: state.replyTarget.map { CommentComposerBar.replyBannerText(for: $0.member.uname) },
            isSending: state.commentSubmission.isSending,
            sendError: composerIsCurrent(composer) ? viewModel.commentSendError : nil,
            focus: state.commentFocus,
            onCancelReply: {
                guard composerIsCurrent(composer) else { return }
                withAnimation(motion.animation(normal: CollapsibleComposer.composerCollapseAnimation)) {
                    setCommentReplyTarget(nil, for: composer)
                }
                state.commentFocus.dismiss()
            },
            onSend: { sendComment(from: composer) },
            allowsCollapseAfterSend: allowsCollapseAfterCommentSend,
            uploadScope: commentUploadScope(for: composer),
            isInteractionCurrent: { composerIsCurrent(composer) },
            observedExpansion: $state.isExpanded
        )
    }

    private var currentCapture: ArticleCommentPresentation.Capture {
        ArticleCommentPresentation.Capture(
            model: viewModel,
            requestedCvid: cvid,
            source: viewModel.source(for: cvid),
            context: viewModel.commentComposerContext
        )
    }

    private func composerIsCurrent(_ captured: ArticleCommentPresentation.Capture) -> Bool {
        guard state.isCurrentAccount, let source = captured.source else { return false }
        return viewModel === captured.model && cvid == captured.requestedCvid
            && captured.model.source(for: captured.requestedCvid) == source
            && captured.model.commentComposerContext == captured.context
    }

    private func commentUploadScope(
        for captured: ArticleCommentPresentation.Capture
    ) -> CommentComposerUploadScope {
        CommentComposerUploadScope(
            owner: captured.model.commentUpload,
            context: captured.context,
            isCurrent: { composerIsCurrent(captured) },
            onAdmission: {
                captured.model.clearCommentSendError()
                state.draftDidChange()
            }
        )
    }

    private func commentTextBinding(for captured: ArticleCommentPresentation.Capture) -> Binding<String> {
        Binding(get: { state.commentText }, set: { text in
            guard composerIsCurrent(captured) else { return }
            captured.model.clearCommentSendError()
            state.draftDidChange()
            state.commentText = text
        })
    }

    private func commentPicturesBinding(
        for captured: ArticleCommentPresentation.Capture
    ) -> Binding<[ComposedPicture]> {
        Binding(get: { state.commentPictures }, set: { pictures in
            guard composerIsCurrent(captured), pictures != state.commentPictures else { return }
            captured.model.clearCommentSendError()
            state.draftDidChange()
            state.commentPictures = pictures
        })
    }

    private func setCommentReplyTarget(
        _ target: CommentResult.CommentItem?,
        for captured: ArticleCommentPresentation.Capture
    ) {
        guard composerIsCurrent(captured) else { return }
        state.acceptedCommentClear = nil
        if state.replyTarget?.rpid != target?.rpid {
            state.commentSubmission.draftDidChange()
            captured.model.clearCommentSendError()
        }
        state.replyTarget = target
    }

    private func allowsCollapseAfterCommentSend() -> Bool {
        guard let accepted = state.acceptedCommentClear else { return false }
        return composerIsCurrent(accepted)
    }

    private func sendComment(from captured: ArticleCommentPresentation.Capture) {
        guard !Task.isCancelled, composerIsCurrent(captured),
              !captured.model.commentUpload.isUploading, let source = captured.source else { return }
        let msg = state.commentText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty || !state.commentPictures.isEmpty,
              let attempt = state.commentSubmission.begin() else { return }
        captured.model.clearCommentSendError()
        state.acceptedCommentClear = nil
        let target = state.replyTarget
        let pictures = state.commentPictures
        let model = captured.model
        Task {
            defer { state.commentSubmission.finish(attempt) }
            guard !Task.isCancelled, composerIsCurrent(captured) else { return }
            let accepted = await model.postComment(
                message: msg,
                root: target?.rpid,
                parent: target?.rpid,
                pictures: pictures,
                expectedSource: source
            )
            guard accepted, !Task.isCancelled, composerIsCurrent(captured),
                  state.commentSubmission.canApply(attempt) else { return }
            commentTextBinding(for: captured).wrappedValue = ""
            commentPicturesBinding(for: captured).wrappedValue = []
            setCommentReplyTarget(nil, for: captured)
            model.commentDraftWasReplaced()
            state.commentFocus.dismiss()
            state.acceptedCommentClear = currentCapture
        }
    }
}

private struct ArticleHeaderFingerprint: Hashable, Sendable {
    let content: ArticleReaderHeader.Content
    let relationship: DetailAuthorRelationship.Presentation
}

private struct ArticleBlockFingerprint: Hashable, Sendable {
    let block: ArticleBlock
    let imageIndex: Int?
    let typography: ArticleTypographySnapshot
}

private struct ArticleCommentsHeaderFingerprint: Hashable, Sendable {
    let commentTotal: Int
}

private struct ArticleFooterFingerprint: Hashable, Sendable {
    let commentsClosed, isLoading, isEmpty, hasLoaded: Bool
    let failure: CommentLoadFeedback.Failure?
}

private struct ArticleWidthCell<Content: View>: View {
    @ViewBuilder let content: (CGFloat?) -> Content
    @Environment(\.rowCardColumnWidth) private var columnWidth

    var body: some View { content(columnWidth) }
}

// MARK: - Comment feed and iPad landscape split

private struct ArticleFeedLayout {
    var maxContentWidth: CGFloat?
    var horizontalInset: CGFloat
    var bottomClearance: CGFloat
    var ignoresBottomSafeArea: Bool
    var headerSpacing: CGFloat
    var topInset: CGFloat

    static func singleColumn(composerVisible: Bool, composerExpanded: Bool = false) -> ArticleFeedLayout {
        ArticleFeedLayout(
            maxContentWidth: ReadableWidth.feed,
            horizontalInset: AppSpacing.l,
            bottomClearance: composerVisible ? (composerExpanded ? 140 : 88) : AppSpacing.l,
            ignoresBottomSafeArea: true,
            headerSpacing: 14,
            topInset: AppSpacing.m
        )
    }

    static func companion(composerVisible: Bool, composerExpanded: Bool = false) -> ArticleFeedLayout {
        ArticleFeedLayout(
            maxContentWidth: nil,
            horizontalInset: 20,
            bottomClearance: composerVisible ? (composerExpanded ? 144 : 96) : AppSpacing.l,
            ignoresBottomSafeArea: false,
            headerSpacing: 14,
            topInset: AppSpacing.m
        )
    }
}

private extension ArticleReaderView {
    private func commentFeed(
        capture: ArticleSourceCapture,
        headerItems: [UIKitCommentFeedItem],
        layout: ArticleFeedLayout
    ) -> some View {
        let model = capture.model
        let receipt = model.commentListReceipt
        let source = capture.source
        let requestedCvid = capture.requestedCvid
        let showsComments = !model.blocks.isEmpty && !model.commentsClosed
        let showsInitialSkeletons = showsComments
            && model.comments.isEmpty
            && (model.isLoadingComments
                || (!model.commentFeedback.hasLoaded && model.commentFeedback.failure == nil && model.isLoading))
        let visibleComments = CommentAIFilterEngine.shared.visibleComments(
            from: model.comments,
            upMid: model.info?.mid
        )
        let commentItems: [UIKitCommentFeedItem] = showsComments
            ? visibleComments.map { comment in
                UIKitCommentFeedItem(
                    comment: comment,
                    extraFingerprint: AnyHashableSendable(model.info?.mid),
                    nativeRow: { commentRow(comment, capture: capture) }
                )
            }
            : []
        let footerState = articleFooterState(model: model, showsInitialSkeletons: showsInitialSkeletons)
        let footerView: (@MainActor () -> UIView)?
        if let state = footerState {
            footerView = { articleFooterView(for: state, capture: capture, receipt: receipt) }
        } else {
            footerView = nil
        }
        return UIKitCommentFeedCollectionView(
            headerItems: headerItems,
            items: commentItems,
            nativeFooter: footerView,
            footerFingerprint: footerState.map(AnyHashableSendable.init),
            skeletonCount: showsInitialSkeletons ? 6 : 0,
            showsItemDividers: true,
            dividerLeadingInset: 48,
            itemSpacing: AppSpacing.l,
            headerSpacing: layout.headerSpacing,
            horizontalInset: layout.horizontalInset,
            topInset: layout.topInset,
            maxContentWidth: layout.maxContentWidth,
            bottomClearance: layout.bottomClearance,
            ignoresBottomSafeArea: layout.ignoresBottomSafeArea,
            keyboardDismissMode: .interactive,
            thresholdOffset: 4,
            onRefresh: {
                guard viewModel === model, cvid == requestedCvid,
                      let currentSource = model.source(for: requestedCvid),
                      let request = model.prepareCommentRefresh(from: currentSource) else { return false }
                await model.performCommentRequest(request)
                return false
            },
            onWillDisplayItemAt: { _ in
                guard viewModel === model, cvid == requestedCvid, let source,
                      model.source(for: requestedCvid) == source,
                      let request = model.prepareMoreComments(from: receipt) else { return }
                Task { await model.performCommentRequest(request) }
            }
        )
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }

    private func articleActions(for capture: ArticleSourceCapture) -> some View {
        ArticleActionRow(viewModel: capture.model, articleURL: articleURL, source: capture.source)
            .id(capture.source)
    }

    private func articleSplit(capture: ArticleSourceCapture, composerVisible: Bool) -> some View {
        let model = capture.model
        let showsCompanion = !model.blocks.isEmpty
        let contentWidth = DetailCompanionSplitLayout<EmptyView, EmptyView>
            .primaryContentWidth(containerWidth: containerSize.width, showsCompanion: showsCompanion)
        return DetailCompanionSplitLayout(
            containerWidth: containerSize.width,
            showsCompanion: showsCompanion
        ) {
            VStack(alignment: .leading, spacing: AppSpacing.l) {
                articleHeader(availableWidth: contentWidth)
                let typography = readerPreferences.snapshot
                ForEach(model.indexedBlocks) { item in
                    ArticleBlockView(
                        block: item.block,
                        availableWidth: contentWidth,
                        typography: typography
                    ) {
                        previewImages = ImagePreviewItem(urls: model.imageURLs, index: item.imageIndex ?? 0)
                    }
                }
                if model.isLoading, model.blocks.isEmpty {
                    HStack { Spacer(); ProgressView(); Spacer() }
                        .padding(.vertical, 60)
                }
                if !model.blocks.isEmpty {
                    articleActions(for: capture)
                }
            }
        } companion: {
            if showsCompanion {
                VStack(spacing: 0) {
                    VStack(spacing: 0) {
                        CommentSectionHeading(total: model.commentTotal)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 20)
                            .padding(.top, AppSpacing.l)
                            .padding(.bottom, AppSpacing.m)
                        Divider()
                            .opacity(0.35)
                    }
                    commentFeed(
                        capture: capture,
                        headerItems: [],
                        layout: .companion(
                            composerVisible: composerVisible,
                            composerExpanded: comments.isExpanded
                        )
                    )
                }
                .overlay {
                    if composerVisible, comments.isExpanded {
                        Color.clear
                            .contentShape(Rectangle())
                            .onTapGesture {
                                comments.commentFocus.dismiss()
                                comments.isExpanded = false
                            }
                    }
                }
                .overlay(alignment: .bottom) {
                    if composerVisible {
                        ArticleCommentComposerOverlay(
                            viewModel: model,
                            cvid: capture.requestedCvid,
                            state: comments
                        )
                    }
                }
            }
        }
    }
}
