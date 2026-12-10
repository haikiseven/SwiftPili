import Foundation
import Kingfisher
import Observation
import SwiftUI
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite(.serialized)
struct CommentComposerRegressionTests {
    @Test func openingFullCommentListSizesNativeRowsAndFooter() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let comments = try (1...12).map { id in
            try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
            {"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
            "member":{"mid":"8888","uname":"评论作者","avatar":""},"content":{"message":"评论正文 \(id)"}}
            """.utf8))
        }
        let presentation = CommentZoomPresentation()
        let fixture = CommentDrawerFixture()
        let root = UIHostingController(rootView: CommentZoomContainer(
            presentation: presentation,
            destination: { CommentDrawerFixtureView(presentation: presentation, fixture: fixture, comments: comments) },
            onPresentationChanged: { _ in }
        )
        .padding(.top, 210))
        window.rootViewController = root
        window.makeKeyAndVisible()
        presentation.isPresented = true
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        let collection = try #require(findSubview(in: window, ofType: UICollectionView.self))
        #expect(collection.numberOfItems(inSection: 0) == 6)
        fixture.isLoading = false
        try await Task.sleep(for: .milliseconds(100))
        window.layoutIfNeeded()
        collection.layoutIfNeeded()
        let first = IndexPath(item: 0, section: 0)
        let firstCell = try #require(collection.cellForItem(at: first))
        #expect(firstCell.bounds.height > 0)
        #expect(firstCell.contentView.accessibilityIdentifier == "comment.row")
        let footerIndex = IndexPath(item: 0, section: 1)
        collection.scrollToItem(at: footerIndex, at: .bottom, animated: false)
        collection.layoutIfNeeded()
        let footer = try #require(collection.cellForItem(at: footerIndex))
        let more = try #require(findSubview(in: footer, ofType: UIButton.self))
        #expect(footer.bounds.height >= 44)
        more.sendActions(for: .touchUpInside)
        #expect(fixture.moreCount == 1)
    }

    @Test func nativeCommentFitsDisclosureBeforeDisplayAndResizesOnExpansion() throws {
        let message = Array(repeating: "A long comment line for the native collection view.", count: 12).joined(separator: " ")
        let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
        {"rpid":501,"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
        "member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"\(message)"}}
        """.utf8))
        let cell = UIKitCommentFeedCell()
        cell.contentConfiguration = NativeCommentCellConfiguration(
            row: CommentRowView(comment: comment), openURL: { _ in }, openProfile: { _ in }, initialWidth: 288
        )
        func fittedHeight(width: CGFloat) -> CGFloat {
            let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
            attributes.size = CGSize(width: width, height: 132)
            return cell.preferredLayoutAttributesFitting(attributes).size.height
        }
        let collapsed = fittedHeight(width: 288)
        let more = try #require(findSubview(in: cell.contentView, ofType: UIButton.self) {
            $0.title(for: .normal) == String(localized: "View Full Text")
        })
        #expect(!more.isHidden)
        #expect(fittedHeight(width: 288) == collapsed)
        more.sendActions(for: .touchUpInside)
        #expect(more.isHidden)
        let expanded = fittedHeight(width: 288)
        #expect(expanded > collapsed)
        #expect(fittedHeight(width: 390) < expanded)
    }

    @Test func fastNativeCommentScrollKeepsRowsLaidOutAndDefersPagination() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let controller = UIKitCommentFeedViewController()
        defer {
            controller.tearDown()
            window.isHidden = true
            previous?.makeKey()
        }
        let items = try (1...72).map { id in
            let body = String(repeating: "A mixed-length comment for fast scrolling. ", count: 1 + id % 14)
            let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
            {"rpid":\(id),"oid":123,"mid":8888,"rcount":0,"like":0,"ctime":1700000000,
            "member":{"mid":"8888","uname":"Author","avatar":""},"content":{"message":"\(body)"}}
            """.utf8))
            return UIKitCommentFeedItem(comment: comment, nativeRow: { CommentRowView(comment: comment) })
        }
        var paginationCount = 0
        controller.apply(config: UIKitCommentFeedConfiguration(
            items: items, showsItemDividers: true, onWillDisplayItemAt: { _ in paginationCount += 1 }
        ), environment: CommentFeedEnvironment(), externalBottomSafeAreaInset: 0)
        window.rootViewController = controller
        window.makeKeyAndVisible()
        window.layoutIfNeeded()
        let collection = controller.collectionView
        collection.layoutIfNeeded()
        #expect(collection.numberOfItems(inSection: 0) == items.count)
        for index in stride(from: 6, to: items.count - 1, by: 6) {
            collection.scrollToItem(at: IndexPath(item: index, section: 0), at: .top, animated: false)
            collection.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(12))
            #expect(!collection.visibleCells.isEmpty)
            for cell in collection.visibleCells {
                #expect(cell.bounds.height > 0 && cell.bounds.width.isFinite)
            }
        }
        let last = IndexPath(item: items.count - 1, section: 0)
        collection.scrollToItem(at: last, at: .bottom, animated: false)
        collection.layoutIfNeeded()
        let lastCell = try #require(collection.cellForItem(at: last))
        let countBeforeDisplayPass = paginationCount
        controller.collectionView(collection, willDisplay: lastCell, forItemAt: last)
        controller.collectionView(collection, willDisplay: lastCell, forItemAt: last)
        #expect(paginationCount == countBeforeDisplayPass)
        try await Task.sleep(for: .milliseconds(50))
        #expect(paginationCount == countBeforeDisplayPass + 1)
        #expect(collection.cellForItem(at: last) === lastCell)
    }

    @Test func invalidNativeCellHeightUsesTheCollectionEstimate() {
        let cell = UIKitCommentFeedCell()
        let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
        attributes.size = CGSize(width: 350, height: 80)
        cell.contentConfiguration = NativeCommentChromeConfiguration {
            let content = UIView()
            content.heightAnchor.constraint(equalToConstant: 3_000_000).isActive = true
            return content
        }
        #expect(cell.preferredLayoutAttributesFitting(attributes).size == CGSize(width: 350, height: 80))
        cell.contentConfiguration = NativeCommentChromeConfiguration {
            let content = UIView()
            content.heightAnchor.constraint(equalToConstant: 70).isActive = true
            return content
        }
        #expect(cell.preferredLayoutAttributesFitting(attributes).size == CGSize(width: 350, height: 70))
    }

    @Test func commentSortHeaderKeepsCloseGlyphCompactAndTappable() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        var closeCount = 0
        let anchors = CommentZoomAnchors()
        let header = CommentSheetListHeader(total: 38, sortSelection: .latest, anchors: anchors,
                                           onSelectSort: { _ in }, onClose: { closeCount += 1 })
        let host = UIHostingController(rootView: VStack(spacing: 0) {
            header.frame(width: 320)
            Spacer()
        })
        window.rootViewController = host
        window.overrideUserInterfaceStyle = .light
        window.makeKeyAndVisible()
        try await Task.sleep(for: .milliseconds(80))
        window.layoutIfNeeded()

        let close = try #require(anchors.closeControl as? NativeCommentHeaderButton)
        let sort = try #require(findSubview(in: window, ofType: CommentSortControl.self))
        record(window, as: "SwiftPili-comment-sort-close.png")
        #expect(close.bounds.size == CGSize(width: 44, height: 44))
        #expect(close.accessibilityLabel == String(localized: "Close comments"))
        let glyph = close.glyphView
        #expect(glyph.image != nil)
        #expect(glyph.frame == CGRect(x: 14, y: 14, width: 16, height: 16))
        let closeFrame = close.convert(close.bounds, to: window)
        let sortFrame = sort.convert(sort.bounds, to: window)
        #expect(closeFrame.minX > sortFrame.maxX)
        #expect(abs(closeFrame.midY - sortFrame.midY) < 1)
        #expect(window.hitTest(CGPoint(x: closeFrame.midX, y: closeFrame.midY), with: nil) === close)
        close.sendActions(for: .touchUpInside)
        #expect(closeCount == 1)
    }

    @Test func nativeCommentCellsSizeLongTextAndShowNativeReplies() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previous = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        defer { window.isHidden = true; previous?.makeKey() }
        let message = String(repeating: "评论正文用于检查换行和完整展开。", count: 24)
        let urls = (1...4).map { "https://example.com/comment-fixture-\($0).png" }
        let pictures = urls.map { "{\"img_src\":\"\($0)\"}" }.joined(separator: ",")
        let items = urls.compactMap { URL(string: $0).map { UIKitDynamicDrawGridView.MediaItem(url: $0) } }
        let requests = UIKitDynamicDrawGridView.coverRequests(for: items, availableWidth: 240,
            maxWidth: CommentMediaMetrics.maxWidth, commentLayout: true, scale: scene.traitCollection.displayScale)
        for (index, request) in requests.enumerated() {
            let url = try #require(request.url)
            let image = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96)).image { context in
                let colors: [UIColor] = [.systemTeal, .systemOrange, .systemIndigo, .systemMint]
                colors[index].setFill()
                context.fill(CGRect(x: 0, y: 0, width: 96, height: 96))
                UIColor.white.withAlphaComponent(0.7).setFill()
                context.cgContext.fillEllipse(in: CGRect(x: 26, y: 24, width: 26, height: 26))
                context.cgContext.fill(CGRect(x: 22, y: 63, width: 52, height: 7))
            }
            ImageCache.default.store(image, forKey: url.cacheKey,
                                     processorIdentifier: DownsamplingImageProcessor(size: request.requestBox).identifier,
                                     toDisk: false, completionHandler: nil)
        }
        let data = Data("""
        {"rpid":701,"oid":123,"mid":8888,"rcount":1,"like":10,"ctime":1700000000,
         "member":{"mid":"8888","uname":"评论作者","avatar":""},"content":{"message":"\(message)","pictures":[\(pictures)]},
         "replies":[{"rpid":702,"oid":123,"mid":9999,"rcount":0,"like":0,"ctime":1700000000,
         "member":{"mid":"9999","uname":"回复作者","avatar":""},"content":{"message":"楼中楼内容"}}]}
        """.utf8)
        let root = try JSONDecoder().decode(CommentResult.CommentItem.self, from: data)
        var openedRpid: Int?
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        let config = NativeCommentCellConfiguration(row: CommentRowView(
            comment: root, upMid: 9999, bypassContentFilter: true, onOpenReply: { _, rpid in openedRpid = rpid }
        ), openURL: { _ in }, openProfile: { _ in }, highlighted: true)
        window.overrideUserInterfaceStyle = .light
        if #available(iOS 17.0, *) { controller.traitOverrides.preferredContentSizeCategory = .large }
        controller.view.backgroundColor = .systemBackground
        let cell = UICollectionViewCell(frame: CGRect(x: 24, y: 104, width: 288, height: 400))
        controller.view.addSubview(cell)
        cell.contentConfiguration = config
        cell.layoutIfNeeded()
        let row = try #require(cell.contentView.subviews.first { $0.accessibilityIdentifier == "comment.row" }
                              ?? (cell.contentView.accessibilityIdentifier == "comment.row" ? cell.contentView : nil))
        let measured = row.systemLayoutSizeFitting(CGSize(width: 288, height: 0), withHorizontalFittingPriority: .required,
                                                   verticalFittingPriority: .fittingSizeLevel)
        #expect(measured.height > 120)
        cell.frame.size.height = measured.height
        cell.layoutIfNeeded()
        let grid = try #require(descendants(of: row, type: UIKitDynamicDrawGridView.self).first)
        #expect(grid.subviews.map(\.frame) == [
            CGRect(x: 0, y: 0, width: 78, height: 78), CGRect(x: 81, y: 0, width: 78, height: 78),
            CGRect(x: 0, y: 81, width: 78, height: 78), CGRect(x: 81, y: 81, width: 78, height: 78),
        ])
        let textViews = descendants(of: row, type: UITextView.self)
        let body = try #require(textViews.first { $0.text.hasPrefix("评论正文") })
        let preview = try #require(textViews.first { $0.text.contains("楼中楼内容") })
        let isRegular = row.traitCollection.horizontalSizeClass == .regular
        #expect((body.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == (isRegular ? 16 : 15))
        #expect((preview.attributedText.attribute(.font, at: 0, effectiveRange: nil) as? UIFont)?.pointSize == (isRegular ? 15 : 14))
        #expect(preview.attributedText.attribute(.attachment, at: "回复作者 ".utf16.count, effectiveRange: nil) is NSTextAttachment)
        let author = try #require(descendants(of: row, type: UILabel.self).first { $0.text == "评论作者" })
        cell.removeFromSuperview()
        controller.view.addSubview(cell)
        cell.layoutIfNeeded()
        // Reattaching a configured row must not rebuild its author and media hierarchy.
        #expect(descendants(of: row, type: UILabel.self).contains { $0 === author })
        let open = try #require(preview.accessibilityCustomActions?.first)
        #expect(openedRpid == nil)
        let handler = try #require(open.actionHandler)
        #expect(handler(open))
        #expect(openedRpid == 702)
        record(window, as: "SwiftPili-comment-four-images.png")
        let more = try #require(descendants(of: row, type: UIButton.self).first { $0.title(for: .normal) == String(localized: "View Full Text") && !$0.isHidden })
        more.sendActions(for: .touchUpInside)
        row.layoutIfNeeded()
        let expanded = row.systemLayoutSizeFitting(CGSize(width: 288, height: 0), withHorizontalFittingPriority: .required,
                                                   verticalFittingPriority: .fittingSizeLevel)
        #expect(expanded.height > measured.height)
    }

    @Test(arguments: [nil, CGSize(width: 900, height: 500), CGSize(width: 300, height: 500), CGSize(width: 300, height: 1500)] as [CGSize?])
    func nativeCommentSingleImageKeepsLegacySizing(pixelSize: CGSize?) {
        let expected = CommentMediaMetrics.gridGeometry(count: 1, singlePixelSize: pixelSize, width: 240)
        let native = UIKitDynamicDrawGridView.computeLayout(count: 1, firstPixelSize: pixelSize,
            availableWidth: 240, maxWidth: CommentMediaMetrics.maxWidth, commentLayout: true)
        #expect(native.frames == expected.frames)
        #expect(native.totalHeight == expected.size.height)
        if pixelSize == nil { #expect(native.frames.first?.size == CGSize(width: 156, height: 156)) }
    }

    private func descendants<V: UIView>(of view: UIView, type: V.Type) -> [V] {
        view.subviews.flatMap { child in (child as? V).map { [$0] } ?? [] }
            + view.subviews.flatMap { descendants(of: $0, type: type) }
    }

    @Test func replyDraftsKeepTextSelectionAndLateUploadTogether() throws {
        let drafts = CommentComposerDrafts(sessionGeneration: UUID())
        let first = drafts[1]
        let second = drafts[2]
        var firstActivation = true
        let firstEditor = first.access(id: first.id, isStored: { true }, isEditorCurrent: { firstActivation })
        firstEditor.text.wrappedValue = "First reply"
        let caret = NSRange(location: 5, length: 0)
        firstEditor.selection.wrappedValue = caret
        let scope = firstEditor.uploadScope
        let batch = try #require(scope.prepare(origin: scope.context))
        firstActivation = false
        let secondEditor = second.access(id: second.id, isStored: { true }, isEditorCurrent: { true })
        #expect(secondEditor.text.wrappedValue.isEmpty)
        #expect(secondEditor.selection.wrappedValue == nil)
        #expect(secondEditor.pictures.wrappedValue.isEmpty)
        secondEditor.text.wrappedValue = "Second reply"

        firstEditor.text.wrappedValue = "Stale editor"
        firstEditor.selection.wrappedValue = nil
        #expect(scope.admits(batch))
        let picture = ComposedPicture(imgSrc: "https://example.com/first.png", width: 10, height: 10)
        firstEditor.pictures.wrappedValue.append(picture)
        scope.owner.finish(batch)

        let reopened = drafts[1].access(id: first.id, isStored: { true }, isEditorCurrent: { true })
        #expect(reopened.text.wrappedValue == "First reply")
        #expect(reopened.selection.wrappedValue == caret)
        #expect(reopened.pictures.wrappedValue == [picture])
        #expect(secondEditor.pictures.wrappedValue.isEmpty)
        #expect(secondEditor.text.wrappedValue == "Second reply")
    }

    @Test func newerEditsAndOtherDraftsAreIndependentOfAnEarlierSend() throws {
        let drafts = CommentComposerDrafts(sessionGeneration: UUID())
        let first = drafts[1]
        let second = drafts[2]
        first.updateText("Sending this version")
        let started = first.submission.begin()
        let attempt = try #require(started)
        second.updateText("Another draft")
        #expect(first.submission.canApply(attempt))
        first.updateText("Keep my new text")
        #expect(!first.submission.canApply(attempt))
        first.finishSubmission(attempt)
        #expect(!first.submission.isSending)
        #expect(second.text == "Another draft")
    }

    @Test func retiredDraftAndOldAccountCannotWritePictures() throws {
        let first = CommentComposerDraft()
        var accountIsCurrent = true
        let access = first.access(id: first.id, isStored: { accountIsCurrent }, isEditorCurrent: { true })
        let scope = access.uploadScope
        let batch = try #require(scope.prepare(origin: scope.context))
        accountIsCurrent = false
        let picture = ComposedPicture(imgSrc: "https://example.com/old.png", width: 10, height: 10)
        access.pictures.wrappedValue.append(picture)
        #expect(first.pictures.isEmpty)
        #expect(!scope.admits(batch))
        accountIsCurrent = true
        first.renewIdentity()
        #expect(!scope.admits(batch))
        #expect(!access.isEditorCurrent())
    }

    @Test func dismissSupersedesAPendingFocusRequest() throws {
        let focus = CommentComposerFocus()
        focus.request()
        let original = try #require(focus.command)
        #expect(original.action == .request)
        focus.dismiss()
        #expect(focus.command?.action == .dismiss)
        #expect(focus.command != original)
        focus.request()
        #expect(focus.command?.action == .request)
        #expect(focus.command != original)
    }

    @Test func panelInsertsAtCaretAndClampsOutOfBoundsRanges() {
        let panel = CommentComposerPanelView()
        var text = "前半后半"
        var selection = NSRange(location: 2, length: 0)
        panel.apply(CommentComposerPanelConfiguration(
            text: text,
            pictures: [],
            placeholder: "写评论…",
            replyBanner: nil,
            isSending: false,
            sendError: nil,
            presentedFailure: nil,
            isCoolingDown: false,
            focusCommand: nil,
            autoFocusOnAppear: false,
            reduceTransparency: false,
            uploadScope: nil,
            isInteractionCurrent: { true },
            savedSelection: selection,
            onTextChange: { text = $0 },
            onPicturesChange: { _ in },
            onSelectionChange: { selection = $0 },
            onCancelReply: nil,
            onCollapse: {},
            onSend: {},
            onCheckDelivery: nil
        ))
        panel.textView.selectedRange = NSRange(location: 2, length: 0)

        panel.insertAtCaret("[doge]")
        #expect(text == "前半[doge]后半")
        #expect(selection == NSRange(location: 8, length: 0))
        #expect(panel.textView.selectedRange == NSRange(location: 8, length: 0))

        panel.insertAtCaret("@测试 ")
        #expect(text == "前半[doge]@测试 后半")
        #expect(selection == NSRange(location: 12, length: 0))

        #expect(CommentInputTextView.clampedRange(NSRange(location: NSNotFound, length: 0), length: 4) == NSRange(location: 4, length: 0))
        #expect(CommentInputTextView.clampedRange(NSRange(location: 99, length: 5), length: 4) == NSRange(location: 4, length: 0))
    }

    @Test func keyboardAccessoryPolicyResolvesSplitColumnAndFallbackBounds() {
        let host = CGRect(x: 0, y: 0, width: 1024, height: 768)
        let splitColumn = CGRect(x: 620, y: 700, width: 404, height: 68)
        let resolvedSplit = CommentKeyboardAccessoryPolicy.resolvedHorizontalSpan(
            anchorFrameInHost: splitColumn,
            hostBounds: host
        )
        #expect(resolvedSplit.leading == 620)
        #expect(resolvedSplit.width == 404)

        let zeroAnchor = CGRect(x: 500, y: 700, width: 0, height: 0)
        let resolvedFallback = CommentKeyboardAccessoryPolicy.resolvedHorizontalSpan(
            anchorFrameInHost: zeroAnchor,
            hostBounds: host
        )
        #expect(resolvedFallback.leading == 0)
        #expect(resolvedFallback.width == 1024)
    }

    @Test func previewRejectsACommentGridCropEvenWithoutOriginalDimensions() throws {
        let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/\(UUID()).jpg"))
        let tileSize = CGSize(width: 120, height: 120)
        let viewport = CGSize(width: 393, height: 852)
        let pixels = CGSize(width: 240, height: 120)
        let items = [UIKitDynamicDrawGridView.MediaItem(url: url), .init(url: url)]
        let request = try #require(UIKitDynamicDrawGridView.coverRequests(
            for: items, availableWidth: 240, commentLayout: true, scale: 2
        ).first)
        let requestedURL = try #require(request.url)
        let isCropped = ImagePreviewRasterPolicy.requestsServerCrop(requestedURL)
        let tile = UIGraphicsImageRenderer(size: tileSize).image { $0.fill(CGRect(origin: .zero, size: tileSize)) }
        let full = UIGraphicsImageRenderer(size: pixels).image { $0.fill(CGRect(origin: .zero, size: pixels)) }
        #expect(isCropped)
        #expect(ImagePreviewMemoryLookup.resolveOpeningImage(
            url: url, tileImage: tile, tileImageIsServerCropped: isCropped, viewportSize: viewport, pixelSize: nil
        ) == nil)
        #expect(ImagePreviewMemoryLookup.resolveOpeningImage(
            url: url, tileImage: tile, tileImageIsServerCropped: false, viewportSize: viewport, pixelSize: pixels
        ) == nil)
        #expect(ImagePreviewMemoryLookup.resolveOpeningImage(
            url: url, tileImage: full, tileImageIsServerCropped: false, viewportSize: viewport, pixelSize: nil
        ) === full)

        let viewerThumbnailURL = ImagePreviewRasterPolicy.thumbnailURL(for: url, viewportWidth: viewport.width, displayScale: 2)
        #expect(!ImagePreviewRasterPolicy.requestsServerCrop(viewerThumbnailURL))
        let cache = KingfisherManager.shared.cache
        cache.store(full, forKey: viewerThumbnailURL.cacheKey, toDisk: false, completionHandler: nil)
        defer { cache.removeImage(forKey: viewerThumbnailURL.cacheKey, fromDisk: false) }
        #expect(ImagePreviewMemoryLookup.resolveOpeningImage(
            url: url, tileImage: tile, tileImageIsServerCropped: isCropped, viewportSize: viewport, pixelSize: nil, displayScale: 2
        ) === full)
    }

    @Test func previewDissolvesFromAClippedTileWithACompleteCachedImage() throws {
        let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/preview.jpg"))
        let item = ImagePreviewItem(urls: [url], index: 0)
        let tile = CGRect(x: 20, y: 100, width: 120, height: 120)
        let pixels = CGSize(width: 240, height: 120)
        let image = UIGraphicsImageRenderer(size: pixels).image { $0.fill(CGRect(origin: .zero, size: pixels)) }
        let controller = ImagePreviewViewController()
        controller.loadViewIfNeeded()

        func source(usesAspectFill: Bool) -> ImagePreviewSourceSnapshot {
            ImagePreviewSourceSnapshot(frameInWindow: tile, visibleFrameInWindow: tile, cornerRadius: 8,
                                       cornerCurve: .continuous, topAligned: false, pixelSize: pixels,
                                       thumbnailImage: image, sourceUsesAspectFill: usesAspectFill, sourceView: nil)
        }
        controller.prepareInitialVisualState(item: item, source: source(usesAspectFill: true))
        #expect(controller.transitionClipView.isHidden)
        #expect(!controller.pagerView.isHidden)
        #expect(controller.pagerView.transform == .identity)
        if !UIAccessibility.isReduceMotionEnabled {
            controller.prepareInitialVisualState(item: item, source: source(usesAspectFill: false))
            #expect(!controller.transitionClipView.isHidden)
            #expect(controller.transitionImageView.frame == CGRect(x: 0, y: 30, width: 120, height: 60))
        }
    }

    @Test(arguments: [false, true])
    func previewRetainsItsFinalFrameUntilTheSourceWindowIsReady(croppedTile: Bool) async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previousWindow = scene.keyWindow
        let window = UIWindow(windowScene: scene)
        let owner = UUID()
        let coordinator = ImagePreviewOverlayCoordinator.shared(for: scene)
        defer {
            coordinator.dismiss(ownerID: owner, animated: false)
            window.isHidden = true
            previousWindow?.makeKey()
        }
        let sourceController = UIViewController()
        sourceController.view.backgroundColor = .systemBlue
        let image = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 120)).image { context in
            UIColor.systemYellow.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 240, height: 120))
        }
        let tile = UIImageView(image: image)
        tile.contentMode = croppedTile ? .scaleAspectFill : .scaleAspectFit
        tile.clipsToBounds = true
        tile.frame = CGRect(x: 36, y: 175, width: 120, height: 120)
        sourceController.view.addSubview(tile)
        window.rootViewController = sourceController
        window.makeKeyAndVisible()
        let provider = PreviewExitOrigin(tile: tile, cropped: croppedTile)
        let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/\(UUID()).jpg"))
        let origin = ImagePreviewOrigin(provider: provider, generation: UUID(), urls: [url])
        let item = ImagePreviewItem(urls: [url], index: 0, origin: origin)
        coordinator.present(item: item, ownerID: owner, sourceWindow: window) { _ in }
        let overlay = try #require(scene.keyWindow)
        let viewer = try #require(overlay.rootViewController as? ImagePreviewViewController)
        for _ in 0..<60 where viewer.phase != .presented { try await Task.sleep(for: .milliseconds(20)) }
        #expect(viewer.phase == .presented)
        let frameBeforeClose = viewer.pagerView.frame
        try await Task.sleep(for: .milliseconds(250))

        var handedOff = false
        let finish = viewer.onDidFinishDismissal
        viewer.onDidFinishDismissal = { id in
            #expect(viewer.phase == .dismissing)
            #expect(viewer.item?.id == item.id)
            #expect(!overlay.isHidden)
            #expect(!tile.isHidden)
            if !croppedTile, !UIAccessibility.isReduceMotionEnabled {
                #expect(!viewer.transitionClipView.isHidden)
                #expect(viewer.transitionImageView.image != nil)
            }
            finish?(id)
            handedOff = true
        }
        defer { viewer.onDidFinishDismissal = finish }
        viewer.dismiss(animated: true)
        #expect(viewer.phase == .dismissing)
        if croppedTile { #expect(!tile.isHidden) }
        var backdropSamples: [CGFloat] = []
        let trace = FrameTrace {
            guard viewer.phase == .dismissing else { return }
            #expect(overlay.isKeyWindow && !overlay.isHidden)
            #expect(!overlay.isOpaque && overlay.backgroundColor == .clear)
            #expect(viewer.hidesStatusBar)
            #expect(viewer.pagerView.frame.size.width <= frameBeforeClose.width + 1)
            if let opacity = viewer.backdropView.layer.presentation()?.opacity {
                backdropSamples.append(CGFloat(opacity))
            }
        }
        trace.start()
        defer { trace.stop() }
        for _ in 0..<60 where !handedOff { try await Task.sleep(for: .milliseconds(20)) }
        #expect(handedOff && overlay.isHidden && window.isKeyWindow)
        #expect(backdropSamples.contains { $0 > 0.1 && $0 < 0.9 })
        #expect(zip(backdropSamples, backdropSamples.dropFirst()).allSatisfy { $1 <= $0 + 0.025 })
    }

    @Test func loadingInlineStickerKeepsTheCommentRowHeight() async throws {
        let url = try #require(URL(string: "https://i0.hdslb.com/comment-fixture/\(UUID()).png"))
        let format = UIGraphicsImageRendererFormat()
        format.opaque = false
        format.scale = 2
        let source = UIGraphicsImageRenderer(size: CGSize(width: 48, height: 12), format: format).image { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(x: 4, y: 0, width: 40, height: 12))
        }
        let disk = ImageCache.default.diskStorage
        try disk.store(value: #require(source.pngData()), forKey: url.cacheKey)
        defer { try? disk.remove(forKey: url.cacheKey) }
        let comment = try JSONDecoder().decode(CommentResult.CommentItem.self, from: Data("""
        {"rpid":321,"oid":1,"type":1,"mid":1,"rcount":0,"like":0,"ctime":0,
         "member":{"mid":"1","uname":"Fixture","avatar":""},
         "content":{"message":"[贴纸] 这行文字用来检查贴纸加载前后的排版位置。",
                    "emote":{"[贴纸]":{"url":"\(url.absoluteString)","meta":{"alias":"测试贴纸"}}}}}
        """.utf8))
        let cell = UIKitCommentFeedCell(frame: CGRect(x: 0, y: 0, width: 230, height: 132))
        cell.contentConfiguration = NativeCommentCellConfiguration(
            row: CommentRowView(comment: comment), openURL: { _ in }, openProfile: { _ in }
        )
        let textView = try #require(findSubview(in: cell, ofType: UITextView.self))
        let attachment = try #require(textView.textStorage.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment)
        let placeholder = try #require(attachment.image)
        let bounds = attachment.bounds
        func measuredHeight() -> CGFloat {
            let attributes = UICollectionViewLayoutAttributes(forCellWith: IndexPath(item: 0, section: 0))
            attributes.size = cell.bounds.size
            return cell.preferredLayoutAttributesFitting(attributes).size.height
        }
        let before = measuredHeight()
        #expect(before > 0)
        #expect(attachment.accessibilityLabel == "测试贴纸")
        for _ in 0..<40 where attachment.image === placeholder { try await Task.sleep(for: .milliseconds(25)) }
        let loaded = try #require(attachment.image)
        #expect(loaded !== placeholder)
        #expect(alpha(at: .zero, in: loaded) == 0)
        #expect(alpha(at: CGPoint(x: 0.5, y: 0.5), in: loaded) == 255)
        #expect(textView.textStorage.attribute(.attachment, at: 0, effectiveRange: nil) as? NSTextAttachment === attachment)
        #expect(attachment.bounds == bounds)
        #expect(measuredHeight() == before)
    }

    private func alpha(at unitPoint: CGPoint, in image: UIImage) -> UInt8? {
        guard let cgImage = image.cgImage,
              let pixel = cgImage.cropping(to: CGRect(x: floor(unitPoint.x * CGFloat(cgImage.width)),
                                                      y: floor(unitPoint.y * CGFloat(cgImage.height)), width: 1, height: 1)) else { return nil }
        var rgba = [UInt8](repeating: 0, count: 4)
        return rgba.withUnsafeMutableBytes { bytes in
            guard let bitmap = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                         bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                                            | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
            bitmap.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return bytes[3]
        }
    }


    @Test func rateLimitSurvivesDraftEditsAndKeepsServerDeadline() throws {
        let drafts = CommentComposerDrafts(sessionGeneration: UUID())
        let cooldown = drafts.sendCooldown
        let draft = drafts[1]
        draft.updateText("A draft with an uploaded image")
        let originalPicture = ComposedPicture(imgSrc: "https://example.com/photo.png", width: 40, height: 40)
        draft.updatePictures([originalPicture])
        let now = Date(timeIntervalSince1970: 10_000)
        let started = draft.beginSubmission(cooldown: cooldown, now: now)
        let attempt = try #require(started)
        cooldown.register(.httpError(statusCode: 429, retryAfter: 75), now: now)
        draft.recordFailure(.rateLimited, for: attempt)
        draft.finishSubmission(attempt)
        draft.updateText("My edited draft")
        #expect(draft.sendFeedback == nil)
        #expect(draft.beginSubmission(cooldown: cooldown, now: now.addingTimeInterval(74)) == nil)
        #expect(drafts[2].beginSubmission(cooldown: cooldown, now: now.addingTimeInterval(74)) == nil)
        #expect(draft.pictures == [originalPicture])
        #expect(draft.beginSubmission(cooldown: cooldown, now: now.addingTimeInterval(75)) != nil)
    }

    @Test func ambiguousSendBlocksAnotherPostUntilDeliveryCheck() throws {
        let draft = CommentComposerDraft()
        let cooldown = CommentSendCooldown()
        draft.updateText("Original draft")
        let started = draft.beginSubmission(cooldown: cooldown)
        let attempt = try #require(started)
        draft.updateText("Keep my edit")
        draft.recordFailure(CommentSendFailure(.network(URLError(.timedOut))), for: attempt)
        draft.finishSubmission(attempt)
        #expect(draft.sendFeedback?.failure == .unconfirmed)
        #expect(draft.text == "Keep my edit")
        #expect(draft.beginSubmission(cooldown: cooldown) == nil)
        draft.acknowledgeDeliveryCheck()
        #expect(draft.beginSubmission(cooldown: cooldown) != nil)
        draft.recordFailure(.unconfirmed, for: attempt)
        #expect(draft.sendFeedback == nil)
    }


    @Test func activeImageUploadBlocksDraftSubmissionUntilFinished() throws {
        let draft = CommentComposerDraft()
        draft.updateText("Wait for the attachment")
        let scope = draft.access(id: draft.id, isStored: { true }, isEditorCurrent: { true }).uploadScope
        let batch = try #require(scope.prepare(origin: scope.context))
        #expect(draft.beginSubmission(cooldown: CommentSendCooldown()) == nil)
        scope.owner.finish(batch)
        #expect(draft.beginSubmission(cooldown: CommentSendCooldown()) != nil)
    }

    @Test func dockSlotModalFlagPreventsKeyboardHideCollapse() {
        let dockSlot = CommentComposerDockSlot()
        #expect(UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
            isExpanded: true, isSending: false, isPresentingAuxiliarySheet: dockSlot.isPresentingModalPicker
        ))
        dockSlot.isPresentingModalPicker = true
        #expect(!UnifiedComposerDismissPolicy.shouldCollapseOnKeyboardHide(
            isExpanded: true, isSending: false, isPresentingAuxiliarySheet: dockSlot.isPresentingModalPicker
        ))
    }

    private func findSubview<V: UIView>(in view: UIView, ofType type: V.Type, matching: (V) -> Bool = { _ in true }) -> V? {
        if let target = view as? V, matching(target) { return target }
        for child in view.subviews {
            if let target = findSubview(in: child, ofType: type, matching: matching) { return target }
        }
        return nil
    }


    @Test func committedThreadExitInvalidatesAndNotifiesOnce() {
        let session = CommentThreadNavigationSession()
        var exitCount = 0
        session.setExitHandler { exitCount += 1 }
        #expect(session.isActive)
        session.end()
        session.end()
        #expect(!session.isActive)
        #expect(exitCount == 1)
    }
}


@Observable
private final class CommentDrawerFixture {
    var isLoading = true
    var moreCount = 0
}

private struct CommentDrawerFixtureView: View {
    let presentation: CommentZoomPresentation
    let fixture: CommentDrawerFixture
    let comments: [CommentResult.CommentItem]

    var body: some View {
        let rows: [UIKitCommentFeedItem] = fixture.isLoading ? [] : comments.map { comment in
            UIKitCommentFeedItem(comment: comment, nativeRow: {
                CommentRowView(comment: comment, bypassContentFilter: true)
            })
        }
        let footer: @MainActor @Sendable () -> UIView = { makeFooter() }
        return VStack(spacing: 0) {
            CommentSheetListHeader(total: comments.count, sortSelection: .latest, anchors: presentation.anchors,
                                   onSelectSort: { _ in }, onClose: { presentation.isPresented = false })
            UIKitCommentFeedCollectionView(
                items: rows,
                nativeFooter: fixture.isLoading ? nil : footer,
                skeletonCount: fixture.isLoading ? 6 : 0,
                showsItemDividers: true,
                dividerLeadingInset: 48
            )
        }
    }

    private func makeFooter() -> UIView {
        CommentLoadFeedbackView(feedback: .init(), isLoading: false, isEmpty: false,
                                hasMore: true, showsMoreButton: true,
                                retry: { fixture.moreCount += 1 }).makeView()
    }
}

@MainActor
private final class FrameTrace: NSObject {
    private let sample: () -> Void
    private var link: CADisplayLink?

    init(_ sample: @escaping () -> Void) { self.sample = sample }

    func start() {
        let link = CADisplayLink(target: self, selector: #selector(tick))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick() { sample() }
}

@MainActor
private final class PreviewExitOrigin: ImagePreviewOriginProvider {
    private let tile: UIImageView
    private let cropped: Bool

    init(tile: UIImageView, cropped: Bool) {
        self.tile = tile
        self.cropped = cropped
    }

    func resolveSource(generation: UUID, urls: [URL], index: Int, in window: UIWindow) -> ImagePreviewSourceSnapshot? {
        let rect = tile.convert(tile.bounds, to: window)
        return ImagePreviewSourceSnapshot(frameInWindow: rect, visibleFrameInWindow: rect, cornerRadius: 0,
                                          cornerCurve: .continuous, topAligned: false, pixelSize: tile.image?.size,
                                          thumbnailImage: tile.image, sourceUsesAspectFill: cropped, sourceView: tile)
    }

    func pixelSize(generation: UUID, urls: [URL], index: Int) -> CGSize? { tile.image?.size }
}
