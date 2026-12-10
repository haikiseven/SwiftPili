import Observation
import SwiftUI
import UIKit

@MainActor
protocol CommentZoomDismissalHost: AnyObject {
    func dismissThenPerform(_ action: @escaping @MainActor () -> Void)
    func cancelPendingAction()
}

@MainActor
@Observable
final class CommentZoomPresentation {
    var isPresented = false
    @ObservationIgnored let anchors = CommentZoomAnchors()
    @ObservationIgnored private weak var dismissalHost: (any CommentZoomDismissalHost)?

    func dismissThenPerform(_ action: @escaping @MainActor () -> Void) {
        isPresented = false
        if let dismissalHost {
            dismissalHost.dismissThenPerform(action)
        } else {
            action()
        }
    }

    func cancelPendingAction() { dismissalHost?.cancelPendingAction() }

    func attach(_ host: any CommentZoomDismissalHost) {
        dismissalHost = host
    }

    func detach(_ host: any CommentZoomDismissalHost) {
        if dismissalHost === host { dismissalHost = nil }
    }
}

@MainActor
final class CommentZoomAnchors {
    weak var source: UIView?
    weak var header: UIView?
    weak var closeControl: UIView?
    weak var backControl: UIView?
    weak var sortControl: UIView?
    var sourceProvider: (@MainActor () -> UIView?)?
    var crossDissolvesWithoutSource = false

    func setRegion(_ view: UIView, for role: CommentZoomRegion.Role) {
        switch role {
        case .header: header = view
        case .closeControl: closeControl = view
        case .backControl: backControl = view
        case .sortControl: sortControl = view
        }
    }

    var transitionSource: UIView? {
        if let sourceProvider { return sourceProvider() }
        return source
    }

    func isDismissalOrigin(globalPoint: CGPoint) -> Bool {
        guard let header, let window = header.window else { return false }
        return isDismissalOrigin(globalPoint, in: window)
    }

    func isDismissalOrigin(_ point: CGPoint, in view: UIView) -> Bool {
        guard let header, header.window === view.window,
              header.convert(header.bounds, to: view).contains(point) else { return false }
        if let closeControl, closeControl.window === view.window,
           closeControl.convert(closeControl.bounds, to: view).contains(point) { return false }
        if let backControl, backControl.window === view.window,
           backControl.convert(backControl.bounds, to: view).contains(point) { return false }
        if let sortControl, sortControl.window === view.window,
           sortControl.convert(sortControl.bounds, to: view).contains(point) { return false }
        return true
    }
}

struct CommentZoomSource<Content: View>: View {
    let anchors: CommentZoomAnchors
    let content: Content

    init(anchors: CommentZoomAnchors, @ViewBuilder content: () -> Content) {
        self.anchors = anchors
        self.content = content()
    }

    var body: some View {
        content
    }
}

struct CommentZoomRegion: UIViewRepresentable {
    enum Role { case header, closeControl, backControl, sortControl }
    let anchors: CommentZoomAnchors
    let role: Role

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        register(view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { register(view) }

    private func register(_ view: UIView) {
        anchors.setRegion(view, for: role)
    }
}

struct CommentZoomContainer<Destination: View>: View {
    @State private var hasMountedHost = false

    let presentation: CommentZoomPresentation
    let destination: () -> Destination
    let onPresentationChanged: (Bool) -> Void
    let allowsInteractiveDismissal: Bool
    let onDismissed: () -> Void

    init(
        presentation: CommentZoomPresentation,
        @ViewBuilder destination: @escaping () -> Destination,
        onPresentationChanged: @escaping (Bool) -> Void,
        allowsInteractiveDismissal: Bool = true,
        onDismissed: @escaping () -> Void = {}
    ) {
        self.presentation = presentation
        self.destination = destination
        self.onPresentationChanged = onPresentationChanged
        self.allowsInteractiveDismissal = allowsInteractiveDismissal
        self.onDismissed = onDismissed
    }

    var body: some View {
        let isPresented = presentation.isPresented
        Group {
            if hasMountedHost || isPresented {
                CommentZoomMountedHost(
                    presentation: presentation,
                    isPresented: isPresented,
                    destination: destination,
                    onPresentationChanged: onPresentationChanged,
                    allowsInteractiveDismissal: allowsInteractiveDismissal,
                    onDismissed: onDismissed
                )
            } else {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onChange(of: isPresented, initial: true) { _, presented in
            if presented && !hasMountedHost {
                hasMountedHost = true
            }
        }
    }
}

private struct CommentZoomMountedHost<Destination: View>: View {
    @AppMotion private var motion
    @Environment(AppCoordinator.self) private var coordinator: AppCoordinator?
    @Environment(\.appNoticeCenter) private var noticeCenter
    @Environment(\.appSceneID) private var appSceneID
    @Environment(\.appSurface) private var appSurface
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.contentLinkContext) private var contentLinkContext
    @Environment(\.openURL) private var openURL

    let presentation: CommentZoomPresentation
    let isPresented: Bool
    let destination: () -> Destination
    let onPresentationChanged: (Bool) -> Void
    let allowsInteractiveDismissal: Bool
    let onDismissed: () -> Void

    var body: some View {
        CommentDrawerPresenter(
            presentation: presentation,
            isPresented: isPresented,
            rootViewBuilder: {
                CommentDrawerRoot(
                    coordinator: coordinator,
                    noticeCenter: noticeCenter,
                    appSceneID: appSceneID,
                    appSurface: appSurface,
                    colorScheme: colorScheme,
                    contentLinkContext: contentLinkContext,
                    openURL: openURL,
                    destination: destination()
                )
            },
            allowsInteractiveDismissal: allowsInteractiveDismissal,
            reducesMotion: motion.reducesGeometry,
            interfaceStyle: colorScheme == .dark ? .dark : .light,
            onPresentationChanged: onPresentationChanged,
            onDismissed: onDismissed
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea(.container, edges: .bottom)
        .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

struct CommentDrawerRoot<Destination: View>: View {
    let coordinator: AppCoordinator?
    let noticeCenter: AppNoticeCenter?
    let appSceneID: UUID?
    let appSurface: AppSurface
    let colorScheme: ColorScheme
    let contentLinkContext: ContentLinkContext?
    let openURL: OpenURLAction
    let destination: Destination

    var body: some View {
        destination
            .appNoticeOverlay(bottomPadding: 64)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea(.container, edges: .bottom)
            .ignoresSafeArea(.keyboard, edges: .bottom)
            .environment(coordinator)
            .environment(noticeCenter)
            .environment(\.appNoticeCenter, noticeCenter)
            .environment(\.appSceneID, appSceneID)
            .environment(\.appSurface, appSurface)
            .environment(\.colorScheme, colorScheme)
            .environment(\.contentLinkContext, contentLinkContext)
            .environment(\.openURL, openURL)
    }
}

@MainActor
final class CommentZoomTouchOrigin: UIGestureRecognizer {
    private weak var anchors: CommentZoomAnchors?
    private weak var initialEvent: UIEvent?
    private weak var initialTouch: UITouch?
    private var beganInHeader = false

    var permitsDismissal: Bool {
        guard beganInHeader, let initialEvent, let initialTouch, let view,
              initialTouch.window === view.window,
              let touches = initialEvent.allTouches else { return false }
        let active = touches.filter { $0.phase == .began || $0.phase == .moved || $0.phase == .stationary }
        return active.count == 1 && active.first === initialTouch
    }

    init(anchors: CommentZoomAnchors) {
        self.anchors = anchors
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        initialEvent = event
        initialTouch = touches.first
        beganInHeader = if let touch = touches.first, let view, touches.count == 1 {
            anchors?.isDismissalOrigin(touch.location(in: view), in: view) == true
        } else { false }
        state = .failed
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

struct CommentZoomContentSurface: View {
    var body: some View {
        Color(uiColor: .secondarySystemGroupedBackground)
    }
}
