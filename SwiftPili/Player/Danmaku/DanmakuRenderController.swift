import QuartzCore
import UIKit

@MainActor
protocol DanmakuTimelineSink: AnyObject {
    func applyTiming(_ timing: DanmakuClockSync.LayerTiming, mediaTime: TimeInterval)
    func resync(mediaTime: TimeInterval, rate: Float, isPlaying: Bool)
    func seeked(to mediaTime: TimeInterval)
    func admit(_ items: [DanmakuElem], laneHeight: CGFloat)
    func reclaimFinished(at mediaTime: TimeInterval)
    func teardown()
    func syncMask(_ segments: [Int: DanmakuMaskSegment])
    func clearMask()
}

@MainActor
final class DanmakuRenderController: DanmakuTimelineSink {
    static let poolCapacity = 700

    private static let disabledLayerActions: [String: CAAction] = [
        "position": NSNull(),
        "bounds": NSNull(),
        "frame": NSNull(),
        "opacity": NSNull(),
        "contents": NSNull(),
        "transform": NSNull(),
        "sublayers": NSNull(),
        "onOrderIn": NSNull(),
        "onOrderOut": NSNull(),
    ]
    private static let linearTiming = CAMediaTimingFunction(name: .linear)

    nonisolated static func animationIsLive(
        progress: TimeInterval, lifetime: TimeInterval, at mediaTime: TimeInterval
    ) -> Bool {
        guard progress.isFinite, lifetime.isFinite, mediaTime.isFinite, lifetime >= 0 else {
            return false
        }
        return progress + lifetime > mediaTime
    }

    let container = CALayer()
    private(set) lazy var mask = DanmakuMaskRenderer(
        container: container,
        enabled: DanmakuRenderPreferences.smartMaskEnabled()
    )
    private var pool: [CALayer] = []
    private var live: [Int64: LiveBullet] = [:]
    private var earliestLiveEnd: TimeInterval = .infinity
    private struct PendingBullet {
        let ticket: UInt64
        let isSelfSent: Bool
        let elem: DanmakuElem
    }
    private var pending: [Int64: PendingBullet] = [:]
    private var nextAdmissionTicket: UInt64 = 0
    private var clockMediaTime: TimeInterval = 0
    private var appliedTiming: DanmakuClockSync.LayerTiming?
    private var lastPushedClock: (generation: UInt64, mediaTime: TimeInterval, scrollLifetime: TimeInterval, fixedLifetime: TimeInterval)?
    private var allocator: DanmakuTrackLayout.Allocator
    typealias Rasterize = (
        DanmakuTextRasterizer.Key,
        @escaping @Sendable (CGFloat) -> Bool,
        @escaping @Sendable (DanmakuTextRasterizer.Image?) -> Void
    ) -> Void

    private let rasterize: Rasterize
    private let canDisplay: @MainActor () -> Bool
    private let rasterWork = DanmakuRasterWorkState()
    private var metrics: DanmakuTrackLayout.Metrics
    private var appliedViewport: CGSize
    private var appliedPicture: CGRect
    private var generation: UInt64 = 0
    private(set) var displayScale: CGFloat

    private static var fallbackDisplayScale: CGFloat {
        let scale = AppWindowMetrics.current?.windowScene?.screen.scale ?? 0
        return scale > 0 ? scale : 2
    }

    init(
        viewport: CGSize = CGSize(width: 1, height: 1),
        laneCount: Int = 8,
        displayScale: CGFloat? = nil,
        rasterize: Rasterize? = nil,
        canDisplay: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .active }
    ) {
        let resolvedScale = max(displayScale ?? Self.fallbackDisplayScale, 1)
        self.displayScale = resolvedScale
        self.canDisplay = canDisplay
        let rasterizer = DanmakuTextRasterizer.shared
        self.rasterize = rasterize ?? { key, canRender, completion in
            rasterizer.image(for: key, canRender: canRender, completion: completion)
        }
        let size = CGSize(width: max(viewport.width, 1), height: max(viewport.height, 1))
        appliedViewport = size
        appliedPicture = CGRect(origin: .zero, size: size)
        metrics = DanmakuTrackLayout.Metrics(
            width: Double(size.width),
            laneCount: laneCount
        )
        allocator = DanmakuTrackLayout.Allocator(metrics: metrics)
        updateRasterClock(0)
        container.masksToBounds = true
        container.contentsScale = resolvedScale
        container.actions = Self.disabledLayerActions
        pool.reserveCapacity(min(64, Self.poolCapacity))
    }

    private func acquireLayer() -> CALayer? {
        if let layer = pool.popLast() { return layer }
        guard live.count < Self.poolCapacity else { return nil }
        let layer = CALayer()
        layer.contentsScale = displayScale
        layer.actions = Self.disabledLayerActions
        return layer
    }

    func setDisplayScale(_ scale: CGFloat) {
        let normalized = scale.isFinite && scale > 0 ? scale : Self.fallbackDisplayScale
        guard abs(normalized - displayScale) > 0.001 else { return }
        displayScale = normalized
        container.contentsScale = normalized
        for layer in pool {
            layer.contentsScale = normalized
        }
        for bullet in live.values {
            bullet.layer.contentsScale = normalized
        }
    }

    private struct AdvancedMotionSnapshot {
        let start: CGPoint
        let end: CGPoint
        let moveDuration: TimeInterval
        let transform: CATransform3D
    }

    private struct LiveBullet {
        let elem: DanmakuElem
        let displayText: String
        let layer: CALayer
        let kind: DanmakuRenderKind
        let beginTime: TimeInterval
        let endsAt: TimeInterval
        let isSelfSent: Bool
        let lane: Int?
        let bulletWidth: CGFloat
        let bulletHeight: CGFloat
        let advancedMotion: AdvancedMotionSnapshot?
    }

    var liveBulletCount: Int { live.count }

    private(set) var presentation: DanmakuPresentation = .inline

    @discardableResult
    func resize(
        viewport: CGSize,
        picture: CGRect? = nil,
        presentation: DanmakuPresentation,
        preferences: DanmakuRenderPreferences,
        maskFit: VideoScaleMode = .fit,
        force: Bool = false
    ) -> Bool {
        let size = CGSize(width: max(viewport.width, 1), height: max(viewport.height, 1))
        let next = preferences.trackMetrics(
            width: Double(size.width),
            height: Double(size.height),
            presentation: presentation
        )
        defer { mask.setGeometry(bounds: CGRect(origin: .zero, size: size), fit: maskFit) }
        appliedPicture = Self.usablePicture(picture, in: size)
        let sameViewport = abs(appliedViewport.width - size.width) < 0.5
            && abs(appliedViewport.height - size.height) < 0.5
        let presentationChanged = self.presentation != presentation
        if !force, !presentationChanged, sameViewport {
            if appliedViewport != size {
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                container.frame = CGRect(origin: .zero, size: size)
                CATransaction.commit()
            }
            retarget(next)
            return false
        }
        appliedViewport = size
        self.presentation = presentation
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.frame = CGRect(origin: .zero, size: size)
        CATransaction.commit()
        if !force, !presentationChanged {
            DanmakuTapCoordinator.shared.dismissIfBound(to: self, allowPlaybackResume: false)
            retarget(next)
            repositionLiveLanedBullets()
            return false
        }
        DanmakuTapCoordinator.shared.dismissIfBound(to: self, allowPlaybackResume: false)
        metrics = next
        allocator.apply(metrics)
        invalidateRasterWork()
        reclaimAll()
        return true
    }

    func retargetLayout(preferences: DanmakuRenderPreferences) {
        retarget(preferences.trackMetrics(
            width: Double(appliedViewport.width),
            height: Double(appliedViewport.height),
            presentation: presentation
        ))
    }

    private static func usablePicture(_ picture: CGRect?, in size: CGSize) -> CGRect {
        guard let picture, picture.width.isFinite, picture.height.isFinite,
              picture.minX.isFinite, picture.minY.isFinite,
              picture.width > 0, picture.height > 0
        else { return CGRect(origin: .zero, size: size) }
        return picture
    }

    private func retarget(_ next: DanmakuTrackLayout.Metrics) {
        guard next != metrics else { return }
        metrics = next
        allocator.retarget(next)
        updateRasterClock(clockMediaTime)
    }

    func setContainerOpacity(_ opacity: Double) {
        let unit = opacity.isFinite ? min(1, max(0, opacity)) : 1
        let next = Float(unit)
        if container.opacity != next {
            container.opacity = next
        }
    }

    func admit(_ items: [DanmakuElem], laneHeight _: CGFloat) {
        guard !items.isEmpty else { return }
        let viewport = container.bounds.size
        guard viewport.width.isFinite, viewport.height.isFinite,
              viewport.width > 0, viewport.height > 0 else {
            return
        }
        let preferences = DanmakuRenderPreferences.load()
        setContainerOpacity(preferences.opacity)
        let pictureHeight = appliedPicture.height
        let advancedGate = CGFloat(preferences.laneHeight(presentation: presentation))
        let fontScale = preferences.fontScale(for: presentation)
        var alreadySorted = true
        if items.count > 1 {
            var prev = items[0].progress
            for index in 1 ..< items.count {
                let next = items[index].progress
                if next < prev {
                    alreadySorted = false
                    break
                }
                prev = next
            }
        }
        let ordered = alreadySorted ? items : items.sorted { $0.progress < $1.progress }
        for item in ordered {
            if let existing = live[item.id], !item.isSelfSent || existing.isSelfSent {
                continue
            }
            guard preferences.admitsElement(item) else { continue }
            switch item.renderKind {
            case .unsupported:
                continue
            case .advanced:
                admitAdvanced(
                    item,
                    laneHeight: advancedGate,
                    fontScale: fontScale,
                    pictureHeight: pictureHeight,
                    preferences: preferences
                )
            case .scroll, .top, .bottom, .reverse:
                admitLaned(item, fontScale: fontScale)
            }
        }
    }

    private func admitLaned(_ item: DanmakuElem, fontScale: Double) {
        let lifetime: TimeInterval = switch item.renderKind {
        case .scroll, .reverse: metrics.scrollLifetime
        case .top, .bottom: metrics.fixedLifetime
        case .advanced, .unsupported: 0
        }
        guard Self.animationIsLive(progress: item.progress, lifetime: lifetime, at: clockMediaTime) else {
            return
        }
        guard let admissionTicket = claimRaster(for: item) else { return }
        let key = DanmakuTextRasterizer.Key(
            text: item.content,
            fontSize: item.fontSize,
            colorRGB: item.color,
            hasStroke: true,
            scale: displayScale,
            fontScale: CGFloat(fontScale),
            presentation: presentation,
            selfSentFrame: item.isSelfSent
        )
        let itemID = item.id
        let progress = item.progress
        let kind = item.renderKind
        let selfSent = item.isSelfSent
        let ticket = generation
        let work = rasterWork
        let surfaceWidth = Double(container.bounds.width)
        rasterize(key, { width in
            work.accepts(generation: ticket, id: itemID, ticket: admissionTicket) { timing in
                let lifetime = (kind == .scroll || kind == .reverse)
                    ? timing.scrollLifetime : timing.fixedLifetime
                let entry = Self.entryTime(
                    progress: progress, kind: kind, selfSent: selfSent,
                    surfaceWidth: surfaceWidth, bulletWidth: Double(width),
                    scrollLifetime: lifetime
                )
                return Self.animationIsLive(progress: entry, lifetime: lifetime, at: timing.mediaTime)
            }
        }, { [weak self] image in
            Task { @MainActor in
                guard let self, self.generation == ticket,
                      self.pending[itemID]?.ticket == admissionTicket else { return }
                self.pending.removeValue(forKey: itemID)
                self.rasterWork.finish(id: itemID, ticket: admissionTicket)
                guard let image, self.canDisplay() else { return }
                self.place(
                    item: item,
                    image: image
                )
            }
        })
    }

    private func admitAdvanced(
        _ item: DanmakuElem,
        laneHeight: CGFloat,
        fontScale: Double,
        pictureHeight: CGFloat,
        preferences: DanmakuRenderPreferences
    ) {
        guard let admissionTicket = claimRaster(for: item) else { return }
        let itemID = item.id
        let content = item.content
        let progress = item.progress
        let fontSize = item.fontSize
        let color = item.color
        let scale = displayScale
        let ticket = generation
        let work = rasterWork
        let viewport = DanmakuAdvancedPlacement.Viewport(
            width: Double(appliedPicture.width), height: Double(appliedPicture.height)
        )
        Task.detached(priority: .userInitiated) { [weak self] in
            let script = DanmakuAdvancedScript.parse(content)
            let admittedScript: DanmakuAdvancedScript? = script.flatMap { parsed in
                guard !preferences.blocks(parsed.text) else { return nil }
                let placed = DanmakuAdvancedPlacement.place(parsed, viewport: viewport)
                let live = work.accepts(generation: ticket, id: itemID, ticket: admissionTicket) { timing in
                    Self.animationIsLive(
                        progress: progress, lifetime: placed.lifetimeSeconds, at: timing.mediaTime
                    )
                }
                return live ? parsed : nil
            }
            await MainActor.run {
                guard let self, self.generation == ticket,
                      self.pending[itemID]?.ticket == admissionTicket else { return }
                guard let script = admittedScript else {
                    self.pending.removeValue(forKey: itemID)
                    self.rasterWork.finish(id: itemID, ticket: admissionTicket)
                    return
                }
                let placed = DanmakuAdvancedPlacement.place(script, viewport: viewport)
                let key = DanmakuTextRasterizer.Key(
                    text: script.text,
                    fontSize: fontSize,
                    colorRGB: color,
                    hasStroke: DanmakuAdvancedStroke.isEnabled(script.stroke),
                    scale: scale,
                    fontPostScriptName: DanmakuAdvancedFontMapping.postScriptName(for: script.fontName),
                    fontScale: CGFloat(fontScale),
                    pictureHeight: pictureHeight
                )
                self.rasterize(key, { _ in
                    work.accepts(generation: ticket, id: itemID, ticket: admissionTicket) { timing in
                        Self.animationIsLive(
                            progress: progress, lifetime: placed.lifetimeSeconds, at: timing.mediaTime
                        )
                    }
                }, { [weak self] image in
                    Task { @MainActor in
                        guard let self, self.generation == ticket,
                              self.pending[itemID]?.ticket == admissionTicket else { return }
                        self.pending.removeValue(forKey: itemID)
                        self.rasterWork.finish(id: itemID, ticket: admissionTicket)
                        guard let image, self.canDisplay() else { return }
                        self.placeAdvanced(
                            item: item,
                            script: script,
                            image: image,
                            laneHeight: laneHeight
                        )
                    }
                })
            }
        }
    }

    func applyTiming(_ timing: DanmakuClockSync.LayerTiming, mediaTime: TimeInterval) {
        appliedTiming = timing
        updateRasterClock(mediaTime)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        if timing.speed > 0, container.speed == 0 {
            container.timeOffset = 0
            container.beginTime = 0
        }
        container.speed = Float(timing.speed)
        container.timeOffset = timing.timeOffset
        container.beginTime = timing.beginTime
    }

    func resync(mediaTime: TimeInterval, rate: Float, isPlaying: Bool) {
        let timing = DanmakuClockSync.timing(
            mediaTime: mediaTime,
            rate: Double(rate),
            isPlaying: isPlaying,
            hostTime: CACurrentMediaTime()
        )
        applyTiming(timing, mediaTime: mediaTime)
    }

    func seeked(to mediaTime: TimeInterval) {
        DanmakuTapCoordinator.shared.dismissIfBound(to: self, allowPlaybackResume: false)
        updateRasterClock(mediaTime)
        invalidateRasterWork()
        allocator.reset()
        reclaimAll()
        resync(mediaTime: mediaTime, rate: Float(container.speed), isPlaying: container.speed > 0)
    }

    func reclaimFinished(at mediaTime: TimeInterval) {
        updateRasterClock(mediaTime)
        guard !live.isEmpty, mediaTime >= earliestLiveEnd else { return }
        var finished: [Int64] = []
        var nextEarliest = TimeInterval.infinity
        for (id, bullet) in live {
            if bullet.endsAt <= mediaTime {
                finished.append(id)
            } else if bullet.endsAt < nextEarliest {
                nextEarliest = bullet.endsAt
            }
        }
        earliestLiveEnd = nextEarliest
        for id in finished {
            guard let bullet = live.removeValue(forKey: id) else { continue }
            recycle(bullet.layer)
        }
    }

    private func claimRaster(for item: DanmakuElem) -> UInt64? {
        if let existing = pending[item.id], !item.isSelfSent || existing.isSelfSent {
            return nil
        }
        nextAdmissionTicket &+= 1
        let ticket = nextAdmissionTicket
        pending[item.id] = PendingBullet(ticket: ticket, isSelfSent: item.isSelfSent, elem: item)
        rasterWork.claim(id: item.id, ticket: ticket)
        return ticket
    }

    private func updateRasterClock(_ mediaTime: TimeInterval) {
        clockMediaTime = mediaTime
        allocator.reclaimFinished(at: mediaTime)
        let scrollLifetime = metrics.scrollLifetime
        let fixedLifetime = metrics.fixedLifetime
        if let pushed = lastPushedClock,
           pushed.generation == generation,
           pushed.mediaTime == mediaTime,
           pushed.scrollLifetime == scrollLifetime,
           pushed.fixedLifetime == fixedLifetime {
            return
        }
        lastPushedClock = (generation, mediaTime, scrollLifetime, fixedLifetime)
        rasterWork.update(
            generation: generation, mediaTime: mediaTime,
            scrollLifetime: scrollLifetime, fixedLifetime: fixedLifetime
        )
    }

    private func invalidateRasterWork() {
        generation &+= 1
        pending.removeAll()
        lastPushedClock = (generation, clockMediaTime, metrics.scrollLifetime, metrics.fixedLifetime)
        rasterWork.update(
            generation: generation, mediaTime: clockMediaTime,
            scrollLifetime: metrics.scrollLifetime, fixedLifetime: metrics.fixedLifetime
        )
    }

    func teardown() {
        DanmakuTapCoordinator.shared.dismissIfBound(to: self, allowPlaybackResume: false)
        invalidateRasterWork()
        reclaimAll()
        allocator.reset()
        mask.clear()
        appliedTiming = nil
    }

    func currentHitRect(forIdentityKey identityKey: String) -> CGRect? {
        guard !identityKey.isEmpty, !live.isEmpty else { return nil }
        let bounds = container.bounds
        guard bounds.width > 0, bounds.height > 0 else { return nil }

        var byLayer: [ObjectIdentifier: LiveBullet] = [:]
        byLayer.reserveCapacity(live.count)
        for bullet in live.values {
            byLayer[ObjectIdentifier(bullet.layer)] = bullet
        }

        let localTime = currentAnalyticalMediaTime()
        let isPaused = appliedTiming?.speed == 0 || container.speed == 0
        let sublayers = container.sublayers ?? []

        for layer in sublayers.reversed() {
            guard let bullet = byLayer[ObjectIdentifier(layer)],
                  bullet.elem.identityKey == identityKey else {
                continue
            }
            if let rect = currentVisibleRect(for: bullet, localTime: localTime, isPaused: isPaused, bounds: bounds) {
                return rect
            }
        }

        for bullet in live.values where bullet.elem.identityKey == identityKey {
            if let rect = currentVisibleRect(for: bullet, localTime: localTime, isPaused: isPaused, bounds: bounds) {
                return rect
            }
        }
        return nil
    }

    private func currentVisibleRect(
        for bullet: LiveBullet,
        localTime: TimeInterval,
        isPaused: Bool,
        bounds: CGRect
    ) -> CGRect? {
        if !isPaused || bullet.kind == .advanced,
           let presentation = bullet.layer.presentation(),
           !presentation.isHidden,
           presentation.opacity > 0.01 {
            let frame = presentation.frame
            if frame.width > 0, frame.height > 0,
               frame.origin.x.isFinite, frame.origin.y.isFinite,
               frame.intersects(bounds) {
                return frame
            }
        }

        guard localTime >= bullet.beginTime - 0.15, localTime <= bullet.endsAt + 0.15 else {
            return nil
        }
        guard let center = analyticalCenter(for: bullet, at: localTime) else {
            return nil
        }
        let size = CGSize(width: bullet.bulletWidth, height: bullet.bulletHeight)
        guard size.width > 0, size.height > 0 else { return nil }
        let frame = CGRect(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        )
        return frame.intersects(bounds) ? frame : nil
    }

    func hitTestBullet(at pointInContainer: CGPoint) -> HitDanmakuBullet? {
        guard pointInContainer.x.isFinite, pointInContainer.y.isFinite, !live.isEmpty else {
            return nil
        }
        var byLayer: [ObjectIdentifier: LiveBullet] = [:]
        byLayer.reserveCapacity(live.count)
        for bullet in live.values {
            byLayer[ObjectIdentifier(bullet.layer)] = bullet
        }

        let sublayers = container.sublayers ?? []
        let localTime = currentAnalyticalMediaTime()
        let containerPresentation = container.presentation()

        for layer in sublayers.reversed() {
            guard let bullet = byLayer[ObjectIdentifier(layer)] else { continue }
            guard !bullet.displayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            if let anchorRect = hitRect(
                for: bullet,
                pointInContainer: pointInContainer,
                localTime: localTime,
                containerPresentation: containerPresentation
            ) {
                return HitDanmakuBullet(
                    elem: bullet.elem,
                    displayText: bullet.displayText,
                    anchorRectInOverlay: anchorRect
                )
            }
        }
        return nil
    }

    func removeMatching(_ predicate: (DanmakuElem) -> Bool) {
        if !pending.isEmpty {
            var cancelledPending: [(Int64, UInt64)] = []
            for (id, entry) in pending where predicate(entry.elem) {
                cancelledPending.append((id, entry.ticket))
            }
            for (id, ticket) in cancelledPending {
                pending.removeValue(forKey: id)
                rasterWork.finish(id: id, ticket: ticket)
            }
        }
        guard !live.isEmpty else { return }
        var removedIDs: [Int64] = []
        var nextEarliest = TimeInterval.infinity
        for (id, bullet) in live {
            if predicate(bullet.elem) {
                removedIDs.append(id)
            } else if bullet.endsAt < nextEarliest {
                nextEarliest = bullet.endsAt
            }
        }
        guard !removedIDs.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for id in removedIDs {
            guard let bullet = live.removeValue(forKey: id) else { continue }
            recycle(bullet.layer)
        }
        CATransaction.commit()
        earliestLiveEnd = nextEarliest
    }

    func syncMask(_ segments: [Int: DanmakuMaskSegment]) {
        mask.sync(segments)
    }

    func clearMask() {
        mask.clear()
    }
}

extension DanmakuRenderController {
    private func place(
        item: DanmakuElem,
        image: DanmakuTextRasterizer.Image
    ) {
        let id = item.id
        let progress = item.progress
        let kind = item.renderKind
        let selfSent = item.isSelfSent
        let lifetime: TimeInterval
        switch kind {
        case .scroll, .reverse:
            lifetime = metrics.scrollLifetime
        case .top, .bottom:
            lifetime = metrics.fixedLifetime
        case .advanced, .unsupported:
            return
        }
        let entry = Self.entryTime(
            progress: progress,
            kind: kind,
            selfSent: selfSent,
            surfaceWidth: Double(container.bounds.width),
            bulletWidth: Double(image.width),
            scrollLifetime: lifetime
        )
        let endsAt = entry + lifetime
        guard endsAt > clockMediaTime else { return }
        guard replaceOrdinaryLiveCopy(id: id, withSelfSent: selfSent),
              let layer = acquireLayer() else { return }
        let placement = allocator.place(
            DanmakuTrackLayout.Request(
                kind: kind,
                entry: entry,
                width: Double(image.width),
                height: Double(image.height),
                forced: selfSent
            )
        )
        guard case .lane(let lane) = placement,
              let band = metrics.band(kind: kind, lane: lane) else {
            pool.append(layer)
            return
        }
        let centerY = CGFloat((band.top + band.bottom) / 2)
        let x = Self.initialX(kind: kind, width: image.width, bounds: container.bounds)
        layer.bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        layer.contentsScale = image.scale
        layer.contents = image.contents
        layer.position = CGPoint(x: x, y: centerY)
        container.addSublayer(layer)
        live[id] = LiveBullet(
            elem: item,
            displayText: item.content,
            layer: layer,
            kind: kind,
            beginTime: entry,
            endsAt: endsAt,
            isSelfSent: selfSent,
            lane: lane,
            bulletWidth: image.width,
            bulletHeight: image.height,
            advancedMotion: nil
        )
        if endsAt < earliestLiveEnd { earliestLiveEnd = endsAt }
        attachMotion(layer, kind: kind, beginTime: entry, width: image.width, lifetime: lifetime)
    }

    private static func initialX(kind: DanmakuRenderKind, width: CGFloat, bounds: CGRect) -> CGFloat {
        switch kind {
        case .top, .bottom, .advanced, .unsupported:
            bounds.midX
        case .reverse:
            -width / 2
        case .scroll:
            bounds.width + width / 2
        }
    }

    private func repositionLiveLanedBullets() {
        guard !live.isEmpty else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        var dropped: [Int64] = []
        for (id, bullet) in live {
            guard bullet.kind != .advanced, bullet.kind != .unsupported else { continue }
            guard let lane = bullet.lane,
                  lane < metrics.laneCount,
                  let band = metrics.band(kind: bullet.kind, lane: lane) else {
                dropped.append(id)
                continue
            }
            let lifetime: TimeInterval = (bullet.kind == .scroll || bullet.kind == .reverse)
                ? metrics.scrollLifetime
                : metrics.fixedLifetime
            let centerY = CGFloat((band.top + band.bottom) / 2)
            bullet.layer.position = CGPoint(
                x: Self.initialX(kind: bullet.kind, width: bullet.bulletWidth, bounds: container.bounds),
                y: centerY
            )
            bullet.layer.removeAnimation(forKey: "danmaku")
            attachMotion(
                bullet.layer,
                kind: bullet.kind,
                beginTime: bullet.beginTime,
                width: bullet.bulletWidth,
                lifetime: lifetime
            )
        }
        for id in dropped {
            if let bullet = live.removeValue(forKey: id) {
                recycle(bullet.layer)
            }
        }
    }

    nonisolated static func entryTime(
        progress: TimeInterval,
        kind: DanmakuRenderKind,
        selfSent: Bool,
        surfaceWidth: Double,
        bulletWidth: Double,
        scrollLifetime: TimeInterval
    ) -> TimeInterval {
        guard selfSent, kind == .scroll else { return progress }
        let width = max(0, bulletWidth)
        let speed = (max(1, surfaceWidth) + width) / max(0.001, scrollLifetime)
        return progress - width / speed
    }

    private func attachMotion(
        _ layer: CALayer,
        kind: DanmakuRenderKind,
        beginTime: TimeInterval,
        width: CGFloat,
        lifetime: TimeInterval
    ) {
        let animation = CABasicAnimation(keyPath: "position")
        let y = layer.position.y
        switch kind {
        case .scroll, .reverse:
            let startX = container.bounds.width + width / 2
            let endX = -width / 2
            let from = kind == .reverse ? endX : startX
            let to = kind == .reverse ? startX : endX
            animation.fromValue = CGPoint(x: from, y: y)
            animation.toValue = CGPoint(x: to, y: y)
        case .top, .bottom:
            animation.fromValue = layer.position
            animation.toValue = layer.position
        case .advanced, .unsupported:
            return
        }
        animation.duration = lifetime
        animation.beginTime = beginTime
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards
        animation.timingFunction = Self.linearTiming
        layer.add(animation, forKey: "danmaku")
    }

    private func reclaimAll() {
        for bullet in live.values {
            recycle(bullet.layer)
        }
        live.removeAll()
        earliestLiveEnd = .infinity
    }

    private func placeAdvanced(
        item: DanmakuElem,
        script: DanmakuAdvancedScript,
        image: DanmakuTextRasterizer.Image,
        laneHeight: CGFloat
    ) {
        let id = item.id
        let progress = item.progress
        let selfSent = item.isSelfSent
        guard laneHeight.isFinite, laneHeight > 0 else { return }
        let placed = DanmakuAdvancedPlacement.place(
            script,
            viewport: DanmakuAdvancedPlacement.Viewport(
                width: Double(appliedPicture.width),
                height: Double(appliedPicture.height)
            )
        )
        let endsAt = progress + placed.lifetimeSeconds
        guard endsAt > clockMediaTime else { return }
        guard replaceOrdinaryLiveCopy(id: id, withSelfSent: selfSent),
              let layer = acquireLayer() else { return }
        let origin = appliedPicture.origin
        let start = DanmakuAdvancedMotion.center(placed.start, image: image).offset(by: origin)
        let end = DanmakuAdvancedMotion.center(placed.end, image: image).offset(by: origin)
        layer.bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        layer.contentsScale = image.scale
        layer.contents = image.contents
        layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        layer.position = start
        layer.opacity = Float(placed.alphaFrom)
        let transform = DanmakuAdvancedMotion.transform(rotZ: placed.rotZ, rotY: placed.rotY)
        layer.transform = transform
        for animation in DanmakuAdvancedMotion.animations(
            progress: progress,
            placed: placed,
            start: start,
            end: end
        ) {
            layer.add(animation, forKey: animation.keyPath)
        }
        container.addSublayer(layer)
        live[id] = LiveBullet(
            elem: item,
            displayText: script.text,
            layer: layer,
            kind: .advanced,
            beginTime: progress,
            endsAt: endsAt,
            isSelfSent: selfSent,
            lane: nil,
            bulletWidth: image.width,
            bulletHeight: image.height,
            advancedMotion: AdvancedMotionSnapshot(
                start: start,
                end: end,
                moveDuration: placed.moveDurationSeconds,
                transform: transform
            )
        )
        if endsAt < earliestLiveEnd { earliestLiveEnd = endsAt }
    }

    private static let hitExpandDX: CGFloat = -4
    private static let hitExpandDY: CGFloat = -6

    private func currentAnalyticalMediaTime(hostTime: TimeInterval = CACurrentMediaTime()) -> TimeInterval {
        if let appliedTiming {
            let local = DanmakuClockSync.localTime(under: appliedTiming, atHostTime: hostTime)
            if local.isFinite { return local }
        }
        return clockMediaTime
    }

    private func hitRect(
        for bullet: LiveBullet,
        pointInContainer: CGPoint,
        localTime: TimeInterval,
        containerPresentation: CALayer?
    ) -> CGRect? {
        if let presentation = bullet.layer.presentation() {
            guard !presentation.isHidden, presentation.opacity > 0.01 else { return nil }
            if localTime < bullet.beginTime - 0.15 || localTime > bullet.endsAt + 0.15 {
                return nil
            }
            let frame = presentation.frame
            guard frame.width > 0, frame.height > 0,
                  frame.origin.x.isFinite, frame.origin.y.isFinite else {
                return nil
            }
            if bullet.kind == .advanced, !CATransform3DIsIdentity(presentation.transform) {
                let sourceLayer = containerPresentation ?? container
                let localPoint = presentation.convert(pointInContainer, from: sourceLayer)
                let expandedBounds = presentation.bounds.insetBy(dx: Self.hitExpandDX, dy: Self.hitExpandDY)
                return expandedBounds.contains(localPoint) ? frame : nil
            }
            let expandedFrame = frame.insetBy(dx: Self.hitExpandDX, dy: Self.hitExpandDY)
            return expandedFrame.contains(pointInContainer) ? frame : nil
        }

        guard localTime >= bullet.beginTime, localTime <= bullet.endsAt else { return nil }
        guard let center = analyticalCenter(for: bullet, at: localTime) else { return nil }
        let size = CGSize(width: bullet.bulletWidth, height: bullet.bulletHeight)
        guard size.width > 0, size.height > 0 else { return nil }
        let frame = CGRect(
            x: center.x - size.width / 2,
            y: center.y - size.height / 2,
            width: size.width,
            height: size.height
        )
        if bullet.kind == .advanced,
           let adv = bullet.advancedMotion,
           !CATransform3DIsIdentity(adv.transform) {
            let localPoint = Self.inverseProjectedLocalPoint(
                pointInContainer,
                center: center,
                size: size,
                transform: adv.transform
            )
            let expandedBounds = CGRect(origin: .zero, size: size)
                .insetBy(dx: Self.hitExpandDX, dy: Self.hitExpandDY)
            return expandedBounds.contains(localPoint) ? frame : nil
        }
        let expandedFrame = frame.insetBy(dx: Self.hitExpandDX, dy: Self.hitExpandDY)
        return expandedFrame.contains(pointInContainer) ? frame : nil
    }

    private func analyticalCenter(for bullet: LiveBullet, at localTime: TimeInterval) -> CGPoint? {
        let elapsed = localTime - bullet.beginTime
        switch bullet.kind {
        case .scroll, .reverse:
            let duration = max(0.001, bullet.endsAt - bullet.beginTime)
            let fraction = min(1, max(0, elapsed / duration))
            let startX = container.bounds.width + bullet.bulletWidth / 2
            let endX = -bullet.bulletWidth / 2
            let fromX = bullet.kind == .reverse ? endX : startX
            let toX = bullet.kind == .reverse ? startX : endX
            let x = fromX + (toX - fromX) * CGFloat(fraction)
            return CGPoint(x: x, y: bullet.layer.position.y)
        case .top, .bottom:
            return bullet.layer.position
        case .advanced:
            guard let adv = bullet.advancedMotion else { return bullet.layer.position }
            guard adv.moveDuration > 0 else { return adv.start }
            let fraction = min(1, max(0, elapsed / adv.moveDuration))
            let x = adv.start.x + (adv.end.x - adv.start.x) * CGFloat(fraction)
            let y = adv.start.y + (adv.end.y - adv.start.y) * CGFloat(fraction)
            return CGPoint(x: x, y: y)
        case .unsupported:
            return nil
        }
    }

    private static func inverseProjectedLocalPoint(
        _ pointInContainer: CGPoint,
        center: CGPoint,
        size: CGSize,
        transform: CATransform3D
    ) -> CGPoint {
        let dx = pointInContainer.x - center.x
        let dy = pointInContainer.y - center.y
        let affine = CGAffineTransform(
            a: transform.m11,
            b: transform.m12,
            c: transform.m21,
            d: transform.m22,
            tx: 0,
            ty: 0
        )
        let determinant = affine.a * affine.d - affine.b * affine.c
        guard abs(determinant) > 1e-6 else {
            return CGPoint(x: dx + size.width / 2, y: dy + size.height / 2)
        }
        let localOffset = CGPoint(x: dx, y: dy).applying(affine.inverted())
        return CGPoint(x: localOffset.x + size.width / 2, y: localOffset.y + size.height / 2)
    }

    private func replaceOrdinaryLiveCopy(id: Int64, withSelfSent selfSent: Bool) -> Bool {
        guard let existing = live[id] else { return true }
        guard selfSent, !existing.isSelfSent else { return false }
        live.removeValue(forKey: id)
        recycle(existing.layer)
        return true
    }

    private func recycle(_ layer: CALayer) {
        layer.removeAllAnimations()
        layer.removeFromSuperlayer()
        layer.contents = nil
        layer.transform = CATransform3DIdentity
        layer.opacity = 1
        pool.append(layer)
    }
}

@MainActor
private enum DanmakuAdvancedMotion {
    static let perspectiveM34: CGFloat = CGFloat(-1) / CGFloat(500)
    private static let linearTiming = CAMediaTimingFunction(name: .linear)

    static func center(
        _ point: DanmakuAdvancedPlacement.Point,
        image: DanmakuTextRasterizer.Image
    ) -> CGPoint {
        CGPoint(
            x: CGFloat(point.left) + image.width / 2,
            y: CGFloat(point.top) + image.height / 2
        )
    }

    static func transform(rotZ: Double, rotY: Double) -> CATransform3D {
        var transform = CATransform3DIdentity
        transform.m34 = perspectiveM34
        transform = CATransform3DRotate(transform, radians(rotZ), 0, 0, 1)
        transform = CATransform3DRotate(transform, radians(rotY), 0, 1, 0)
        return transform
    }

    static func animations(
        progress: TimeInterval,
        placed: DanmakuAdvancedPlacement,
        start: CGPoint,
        end: CGPoint
    ) -> [CABasicAnimation] {
        var animations: [CABasicAnimation] = []
        if placed.moveDurationSeconds > 0 {
            animations.append(animation(
                keyPath: "position",
                from: start,
                destination: end,
                duration: placed.moveDurationSeconds,
                beginTime: progress
            ))
        }
        if placed.lifetimeSeconds > 0 {
            animations.append(animation(
                keyPath: "opacity",
                from: NSNumber(value: Float(placed.alphaFrom)),
                destination: NSNumber(value: Float(placed.alphaTo)),
                duration: placed.lifetimeSeconds,
                beginTime: progress
            ))
        }
        return animations
    }

    private static func radians(_ degrees: Double) -> CGFloat {
        CGFloat(degrees * Double.pi / Double(180))
    }

    private static func animation(
        keyPath: String,
        from: Any,
        destination: Any,
        duration: TimeInterval,
        beginTime: TimeInterval
    ) -> CABasicAnimation {
        let animation = CABasicAnimation(keyPath: keyPath)
        animation.fromValue = from
        animation.toValue = destination
        animation.duration = duration
        animation.beginTime = beginTime
        animation.isRemovedOnCompletion = false
        animation.fillMode = .forwards
        animation.timingFunction = linearTiming
        return animation
    }
}

private extension CGPoint {
    func offset(by origin: CGPoint) -> CGPoint {
        CGPoint(x: x + origin.x, y: y + origin.y)
    }
}

private final class DanmakuRasterWorkState: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var pending: [Int64: UInt64] = [:]
    struct Timing {
        let mediaTime: TimeInterval
        let scrollLifetime: TimeInterval
        let fixedLifetime: TimeInterval
    }
    private var timing = Timing(mediaTime: 0, scrollLifetime: 8, fixedLifetime: 4)

    func update(
        generation: UInt64, mediaTime: TimeInterval,
        scrollLifetime: TimeInterval, fixedLifetime: TimeInterval
    ) {
        lock.lock()
        if self.generation != generation { pending.removeAll() }
        self.generation = generation
        timing = Timing(
            mediaTime: mediaTime, scrollLifetime: scrollLifetime, fixedLifetime: fixedLifetime
        )
        lock.unlock()
    }

    func claim(id: Int64, ticket: UInt64) {
        lock.lock()
        pending[id] = ticket
        lock.unlock()
    }

    func finish(id: Int64, ticket: UInt64) {
        lock.lock()
        if pending[id] == ticket { pending.removeValue(forKey: id) }
        lock.unlock()
    }

    func accepts(generation: UInt64, id: Int64, ticket: UInt64, isLive: (Timing) -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == self.generation && pending[id] == ticket && isLive(timing)
    }
}
