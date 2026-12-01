import SwiftUI

enum PlayerContainerPresentation: Equatable, Sendable {
    case inlineSafeArea
    case inlineFullBleed(
        hostChromeTop: CGFloat,
        hostChromeBottom: CGFloat,
        hostOwnsTransportRow: Bool
    )
    case fullscreen
}

struct PlayerChromeInsets: Equatable, Sendable {
    let top: CGFloat
    let bottom: CGFloat
    let horizontal: CGFloat

    static let zero = Self(top: 0, bottom: 0, horizontal: 0)

    static let fullscreenBottomFloor: CGFloat = 12
    static let fullscreenHorizontalPadding: CGFloat = 4
    static let fullscreenHorizontalFloor: CGFloat = 24
    static let fullscreenPortraitHorizontalFloor: CGFloat = 16

    static func resolve(
        presentation: PlayerContainerPresentation,
        windowTop: CGFloat,
        windowBottom: CGFloat,
        windowLeft: CGFloat,
        windowRight: CGFloat,
        isPortraitViewport: Bool = false
    ) -> Self {
        switch presentation {
        case .inlineSafeArea:
            return .zero
        case let .inlineFullBleed(hostChromeTop, hostChromeBottom, _):
            return Self(
                top: max(max(0, windowTop), max(0, hostChromeTop)),
                bottom: max(max(0, windowBottom), max(0, hostChromeBottom)),
                horizontal: max(0, max(windowLeft, windowRight))
            )
        case .fullscreen:
            let horizontalFloor = isPortraitViewport
                ? fullscreenPortraitHorizontalFloor
                : fullscreenHorizontalFloor
            return Self(
                top: max(0, windowTop),
                bottom: max(max(0, windowBottom), fullscreenBottomFloor),
                horizontal: max(
                    max(0, max(windowLeft, windowRight)) + fullscreenHorizontalPadding,
                    horizontalFloor
                )
            )
        }
    }
}

enum PlayerTransportPlacement: Equatable, Sendable {
    case playerBottomEdge
    case hostOwned

    static func resolve(presentation: PlayerContainerPresentation) -> Self {
        switch presentation {
        case let .inlineFullBleed(_, _, hostOwnsTransportRow):
            hostOwnsTransportRow ? .hostOwned : .playerBottomEdge
        case .inlineSafeArea, .fullscreen:
            .playerBottomEdge
        }
    }
}

private struct PlayerChromePlatter<S: InsettableShape>: View {
    let shape: S

    var body: some View {
        ZStack {
            shape.fill(.ultraThinMaterial)
            shape.fill(Color.black.opacity(0.22))
        }
        .overlay {
            shape.strokeBorder(.white.opacity(0.14), lineWidth: 0.5)
        }
        .environment(\.colorScheme, .dark)
    }
}

extension View {
    @ViewBuilder
    func playerChromeCapsule(
        horizontal: CGFloat = 12,
        vertical: CGFloat = 6,
        minHeight: CGFloat? = nil
    ) -> some View {
        let base = font(.subheadline.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, horizontal)
            .padding(.vertical, vertical)
            .frame(minHeight: 34)
            .background { PlayerChromePlatter(shape: Capsule()) }
        if let minHeight {
            base
                .frame(minHeight: minHeight)
                .contentShape(Rectangle())
        } else {
            base
        }
    }

    func playerChromeCircle(
        diameter: CGFloat = 34,
        hitSize: CGFloat = 44
    ) -> some View {
        font(.system(size: 15, weight: .semibold))
            .frame(width: diameter, height: diameter)
            .background { PlayerChromePlatter(shape: Circle()) }
            .frame(width: hitSize, height: hitSize)
            .contentShape(Rectangle())
    }
}
