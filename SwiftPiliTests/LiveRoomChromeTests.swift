import Foundation
import Testing
import UIKit
@testable import SwiftPili

@MainActor
@Suite("Live room header and playback chrome")
struct LiveRoomChromeTests {
	@Test func unknownStatusClearsReusedLiveBadges() throws {
		let badge = UIKitMediaBadgeView()
		let traits = UITraitCollection(preferredContentSizeCategory: .large)
		for status in [1, 2, 0] {
			let state = LiveRoomStatusPolicy.state(liveStatus: status)
			badge.configureLiveState(state, traitCollection: traits)
			#expect(!badge.isHidden)
			#expect(state.listBadgeText == LiveRoomAvailability.resolve(liveStatus: status).statusText)
			badge.configureLiveState(.unknown(99), traitCollection: traits)
			#expect(badge.isHidden)
		}
		let view = LiveRoomHeaderView()
		let info = try room()
		configure(view, mode: .standard(wide: false), info: info, availability: .live, hasQuality: false)
		for status in [nil, 99] as [Int?] {
			let availability = LiveRoomAvailability.resolve(liveStatus: status)
			#expect(availability.statusText == nil)
			configure(view, mode: .standard(wide: false), info: info, availability: availability, hasQuality: false)
			#expect(view.host.status.isHidden && view.fallback.isHidden)
		}
	}

	private func room(uid: Int = 42, title: String = "Today's broadcast") throws -> LiveRoomInfo {
		let data = try JSONSerialization.data(withJSONObject: [
			"room_id": 100, "uid": uid, "title": title, "online": 123,
			"parent_area_name": "Games", "area_name": "Strategy",
		])
		return try JSONDecoder().decode(LiveRoomInfo.self, from: data)
	}

	private func portrait(_ width: CGFloat, room: Int = 7, accessibility: Bool = false) -> LiveRoomHeaderView.Mode {
		.immersive(roomID: room, width: width, safeArea: .zero, accessibilitySize: accessibility, textScale: 1)
	}

	private func configure(_ view: LiveRoomHeaderView, mode: LiveRoomHeaderView.Mode, info: LiveRoomInfo,
						   availability: LiveRoomAvailability = .live, following: Bool? = nil, busy: Bool = false,
						   hasQuality: Bool = true, current: Int = 400, event: @escaping (String) -> Void = { _ in }) {
		let qualities = [LiveQuality(qn: 400, label: "Blu-ray"), LiveQuality(qn: 150, label: "HD")]
		view.configure(mode: mode, info: info, name: "A long broadcaster name", face: nil, availability: availability,
					   following: following, busy: busy, qualities: hasQuality ? qualities : [], current: current,
					   accent: .systemPink, scale: 2, reduceTransparency: true,
					   actions: .init(back: { event("back") }, profile: { event("profile:\($0)") },
									  follow: { event("follow:\($0)") }, quality: { event("quality:\($0):\($1)") }))
	}

	private func layout(_ view: LiveRoomHeaderView, width: CGFloat) {
		let size = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
		view.frame = CGRect(origin: .zero, size: size)
		view.layoutIfNeeded()
	}

	@Test("The presented menu uses the route ID, preserves selection and retires stale actions")
	func qualityActions() throws {
		let view = LiveRoomHeaderView()
		let info = try room()
		var events: [String] = []
		configure(view, mode: portrait(430), info: info) { events.append($0) }
		let first = try #require(view.quality.menu?.children as? [UIAction])
		#expect(first.map(\.title) == ["Blu-ray", "HD"])
		#expect(first.map(\.state) == [.on, .off])
		view.quality.sendAction(first[0])
		view.quality.sendAction(first[1])
		configure(view, mode: portrait(430, room: 8), info: info, current: 150) { events.append($0) }
		let next = try #require(view.quality.menu?.children as? [UIAction])
		#expect(next.map(\.state) == [.off, .on])
		view.quality.sendAction(first[0])
		view.quality.sendAction(next[0])
		configure(view, mode: portrait(430, room: 8), info: info, hasQuality: false) { events.append($0) }
		#expect(view.quality.isHidden && view.quality.menu == nil)
		view.quality.sendAction(next[0])
		#expect(events == ["quality:7:150", "quality:8:400"])
	}

	@Test("A missing relation, a pending follow, and an invalid UID cannot trigger writes")
	func authorActions() throws {
		let view = LiveRoomHeaderView()
		let info = try room()
		var events: [String] = []
		configure(view, mode: portrait(390), info: info) { events.append($0) }
		#expect(view.follow.isHidden)
		view.back.sendActions(for: .touchUpInside)
		view.host.sendActions(for: .touchUpInside)
		view.follow.sendActions(for: .touchUpInside)
		configure(view, mode: portrait(390), info: info, following: false, busy: true) { events.append($0) }
		#expect(!view.follow.isEnabled && !view.follow.isHidden)
		view.follow.sendActions(for: .touchUpInside)
		configure(view, mode: .standard(wide: true), info: try room(uid: 9), following: true) { events.append($0) }
		#expect(view.follow.accessibilityLabel == String(localized: "Following"))
		view.follow.sendActions(for: .touchUpInside)
		configure(view, mode: .standard(wide: false), info: try room(uid: 0), following: false) { events.append($0) }
		#expect(view.follow.isHidden && !view.host.accessibilityTraits.contains(.button))
		view.host.sendActions(for: .touchUpInside)
		view.follow.sendActions(for: .touchUpInside)
		#expect(events == ["back", "profile:42", "follow:9"])
	}

	@Test("Portrait width and accessibility budgets keep actions separate and collapse the title")
	func headerGeometry() throws {
		let view = LiveRoomHeaderView()
		let info = try room()
		for width: CGFloat in [320, 375, 430] {
			configure(view, mode: portrait(width), info: info, following: false)
			layout(view, width: width - 24)
			#expect(view.back.bounds.width == 44 && view.host.avatar.bounds.width == 30)
			#expect(view.host.frame.maxX < view.follow.frame.minX)
			#expect(view.follow.frame.maxX < view.quality.frame.minX)
			#expect(view.host.metadata.isHidden == (width == 320))
			#expect((view.quality.bounds.width > 44) == (width >= 390))
			#expect(view.title.frame.minX == 52 && view.title.frame.minY == view.host.frame.maxY + 4)
		}
		configure(view, mode: portrait(430, accessibility: true), info: try room(title: ""), availability: .roundPlay)
		layout(view, width: 406)
		#expect(view.host.metadata.isHidden && !view.host.status.isHidden)
		#expect(view.quality.bounds.width == 44 && view.title.isHidden)
		#expect(view.bounds.height == view.host.bounds.height)
	}

	@Test("Standard and wide headers share area levels, not the immersive quality menu")
	func standardHeader() throws {
		let view = LiveRoomHeaderView()
		let info = try room(title: String(repeating: "Broadcast ", count: 15))
		configure(view, mode: .standard(wide: false), info: info, availability: .offline, hasQuality: false)
		layout(view, width: 375)
		#expect(view.title.numberOfLines == 2 && view.title.frame.minX == AppSpacing.l)
		#expect(view.title.bounds.height > view.title.font.lineHeight)
		#expect(view.divider.isHidden && view.host.avatar.bounds.width == 36)
		#expect(view.host.status.isHidden && !view.fallback.isHidden)
		#expect(view.fallback.text == LiveRoomAvailability.offline.statusText)
		let crumb = view.host.breadcrumb
		#expect(crumb.accessibilityLabel == "Games, Strategy" && !crumb.separator.isHidden)
		crumb.configure(parentAreaName: "", areaName: "Strategy")
		#expect(crumb.accessibilityLabel == "Strategy" && crumb.separator.isHidden)
		crumb.configure(parentAreaName: "", areaName: "")
		#expect(crumb.isHidden && !crumb.isAccessibilityElement)
		configure(view, mode: .standard(wide: true), info: info, availability: .roundPlay)
		layout(view, width: 600)
		#expect(view.divider.isHidden && view.host.avatar.bounds.width == 40)
		#expect(view.title.frame.minX == 20 && !view.host.status.isHidden)
		#expect(view.fallback.isHidden && view.quality.menu == nil && view.quality.isHidden)
	}

	@Test("Speed requires the preference and room ownership; playback actions rebind and release")
	func transport() {
		let row = LiveRoomTransportView()
		var stats = PlaybackStats()
		stats.networkSpeed = 1_048_576
		var statsReads = 0
		func readStats() -> PlaybackStats {
			statsReads += 1
			return stats
		}
		var events: [String] = []
		for (owner, enabled) in [(false, true), (true, false), (true, true)] {
			row.configure(playing: enabled, availability: .roundPlay, stats: readStats(), showNetworkSpeed: enabled,
						  isPlayerOwner: owner, reduceTransparency: true, reduceMotion: true,
						  onToggle: { events.append("toggle:\(enabled)") }, onFullscreen: { events.append("full") })
			row.frame = CGRect(x: 0, y: 0, width: 330, height: row.intrinsicContentSize.height)
			row.layoutIfNeeded()
			#expect((row.badge.bounds.width > 0) == (owner && enabled))
			#expect(row.playPause.accessibilityLabel == (enabled ? String(localized: "Pause") : String(localized: "Play")))
		}
		#expect(statsReads == 1)
		#expect(row.playPause.bounds.width == 44 && row.fullscreen.frame.minX == 286)
		#expect(row.hitTest(CGPoint(x: 260, y: 22), with: nil) == nil)
		row.playPause.sendActions(for: .touchUpInside)
		row.fullscreen.sendActions(for: .touchUpInside)
		row.unbind()
		row.playPause.sendActions(for: .touchUpInside)
		row.fullscreen.sendActions(for: .touchUpInside)
		#expect(events == ["toggle:true", "full"])
	}
}
