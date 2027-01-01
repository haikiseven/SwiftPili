import Foundation

enum SettingsCategory: String, CaseIterable, Identifiable, Hashable, Sendable {
	case appearanceLayout
	case playbackBehavior
	case mediaAudio
	case communityPrivacy
	case networkStorage
	case diagnosticsAbout

	var id: String { rawValue }

	var englishTitle: String {
		switch self {
		case .appearanceLayout: "Appearance & Interaction"
		case .playbackBehavior: "Playback & Controls"
		case .mediaAudio: "Video & Audio"
		case .communityPrivacy: "Filters & Privacy"
		case .networkStorage: "Network, Storage & Devices"
		case .diagnosticsAbout: "Advanced & About"
		}
	}

	var chineseTitle: String {
		switch self {
		case .appearanceLayout: "外观与交互"
		case .playbackBehavior: "播放与控制"
		case .mediaAudio: "画质与音效"
		case .communityPrivacy: "过滤与隐私"
		case .networkStorage: "网络、存储与设备"
		case .diagnosticsAbout: "高级与关于"
		}
	}

	var localizedTitle: String {
		String(localized: String.LocalizationValue(englishTitle))
	}

	var symbol: String {
		switch self {
		case .appearanceLayout: "paintbrush.fill"
		case .playbackBehavior: "play.circle.fill"
		case .mediaAudio: "sparkles.tv.fill"
		case .communityPrivacy: "shield.lefthalf.filled"
		case .networkStorage: "network"
		case .diagnosticsAbout: "wrench.and.screwdriver.fill"
		}
	}
}

enum SettingsSummaryFormatter {
	static let separator = " / "

	static func join(_ parts: [String?]) -> String {
		parts
			.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
			.filter { !$0.isEmpty }
			.joined(separator: separator)
	}
}

struct SettingsSearchEntry: Identifiable, Hashable, Sendable {
	let id: String
	let category: SettingsCategory
	let titleKey: String
	let chineseTitle: String
	let sectionTitleKey: String
	let sectionChineseTitle: String
	let symbol: String
	let keywords: [String]
	let directDetail: SettingsDetail?

	init(
		id: String,
		category: SettingsCategory,
		titleKey: String,
		chineseTitle: String,
		sectionTitleKey: String,
		sectionChineseTitle: String,
		symbol: String,
		keywords: [String],
		directDetail: SettingsDetail? = nil
	) {
		self.id = id
		self.category = category
		self.titleKey = titleKey
		self.chineseTitle = chineseTitle
		self.sectionTitleKey = sectionTitleKey
		self.sectionChineseTitle = sectionChineseTitle
		self.symbol = symbol
		self.keywords = keywords
		self.directDetail = directDetail
	}

	var destination: SettingsHubDestination {
		directDetail.map(SettingsHubDestination.detail) ?? .category(category)
	}

	var localizedTitle: String {
		String(localized: String.LocalizationValue(titleKey))
	}

	var localizedSectionTitle: String {
		String(localized: String.LocalizationValue(sectionTitleKey))
	}

	var categoryBreadcrumb: String {
		SettingsSummaryFormatter.join([category.localizedTitle, localizedSectionTitle])
	}

	var canonicalEnglishPath: String {
		SettingsSummaryFormatter.join([category.englishTitle, sectionTitleKey])
	}

	var canonicalChinesePath: String {
		SettingsSummaryFormatter.join([category.chineseTitle, sectionChineseTitle])
	}
}

enum SettingsSearchCatalog {
	static let allEntries: [SettingsSearchEntry] = appearanceEntries
		+ playbackEntries
		+ mediaAudioEntries
		+ overlayEntries
		+ communityEntries
		+ networkStorageEntries
		+ diagnosticsAboutEntries

	static func entries(in category: SettingsCategory) -> [SettingsSearchEntry] {
		allEntries.filter { $0.category == category }
	}

	static func search(
		_ query: String,
		in entries: [SettingsSearchEntry] = allEntries
	) -> [SettingsSearchEntry] {
		let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
		guard !trimmed.isEmpty else { return [] }

		let tokens = trimmed
			.components(separatedBy: .whitespacesAndNewlines)
			.filter { !$0.isEmpty }
			.map(normalize)
			.filter { !$0.isEmpty }

		guard !tokens.isEmpty else { return [] }

		let indexed: [(offset: Int, score: Int, entry: SettingsSearchEntry)] = entries
			.enumerated()
			.compactMap { index, entry in
				guard let score = matchScore(entry: entry, tokens: tokens) else { return nil }
				return (index, score, entry)
			}

		return indexed
			.sorted { lhs, rhs in
				if lhs.score != rhs.score {
					return lhs.score > rhs.score
				}
				return lhs.offset < rhs.offset
			}
			.map(\.entry)
	}

	private static func matchScore(entry: SettingsSearchEntry, tokens: [String]) -> Int? {
		let titleTargets = [
			normalize(entry.titleKey),
			normalize(entry.chineseTitle),
			normalize(entry.localizedTitle),
		]
		let categoryTargets = [
			normalize(entry.category.englishTitle),
			normalize(entry.category.chineseTitle),
			normalize(entry.sectionTitleKey),
			normalize(entry.sectionChineseTitle),
		]
		let keywordTargets = entry.keywords.map(normalize)

		var totalScore = 0
		for token in tokens {
			let bestTokenScore = bestScore(
				for: token,
				titleTargets: titleTargets,
				keywordTargets: keywordTargets,
				categoryTargets: categoryTargets
			)
			guard bestTokenScore > 0 else { return nil }
			totalScore += bestTokenScore
		}
		return totalScore
	}

	private static func bestScore(
		for token: String,
		titleTargets: [String],
		keywordTargets: [String],
		categoryTargets: [String]
	) -> Int {
		if titleTargets.contains(where: { $0 == token }) {
			return 100
		}
		if titleTargets.contains(where: { $0.hasPrefix(token) }) {
			return 80
		}
		if titleTargets.contains(where: { $0.contains(token) }) {
			return 60
		}
		if keywordTargets.contains(where: { $0 == token }) {
			return 55
		}
		if keywordTargets.contains(where: { $0.hasPrefix(token) }) {
			return 45
		}
		if keywordTargets.contains(where: { $0.contains(token) }) {
			return 35
		}
		if categoryTargets.contains(where: { $0.contains(token) }) {
			return 20
		}
		return 0
	}

	private static func normalize(_ value: String) -> String {
		value
			.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
			.replacingOccurrences(of: "-", with: "")
			.replacingOccurrences(of: "_", with: "")
			.trimmingCharacters(in: .whitespacesAndNewlines)
	}
}

// MARK: - Catalog Entries

private extension SettingsSearchCatalog {
	static let appearanceEntries: [SettingsSearchEntry] = [
		SettingsSearchEntry(
			id: "appearance.mode",
			category: .appearanceLayout,
			titleKey: "Appearance Mode",
			chineseTitle: "外观模式",
			sectionTitleKey: "Theme & Appearance",
			sectionChineseTitle: "主题与外观",
			symbol: "circle.lefthalf.filled",
			keywords: ["appearance", "theme", "dark", "light", "system", "night", "外观", "深色", "浅色", "暗黑", "夜间", "跟随系统", "主题"]
		),
		SettingsSearchEntry(
			id: "appearance.color",
			category: .appearanceLayout,
			titleKey: "Color",
			chineseTitle: "主题色",
			sectionTitleKey: "Theme & Appearance",
			sectionChineseTitle: "主题与外观",
			symbol: "paintpalette",
			keywords: ["color", "accent", "tint", "app icon", "pink", "主题色", "配色", "颜色", "图标"]
		),
		SettingsSearchEntry(
			id: "appearance.detailTransition",
			category: .appearanceLayout,
			titleKey: "Detail Page Transition",
			chineseTitle: "详情页转场",
			sectionTitleKey: "Navigation & Haptics",
			sectionChineseTitle: "导航与触感",
			symbol: "rectangle.portrait.and.arrow.right",
			keywords: ["edge swipe", "zoom", "experimental", "侧滑", "返回", "退出", "缩放", "实验性", "手势"]
		),
		SettingsSearchEntry(
			id: "appearance.fullScreenSwipeBack",
			category: .appearanceLayout,
			titleKey: "Full-Screen Swipe Back",
			chineseTitle: "全屏侧滑返回",
			sectionTitleKey: "Navigation & Haptics",
			sectionChineseTitle: "导航与触感",
			symbol: "hand.draw",
			keywords: ["global back", "swipe back", "gesture", "pop", "全局返回", "全屏返回", "侧滑返回", "手势"]
		),
		SettingsSearchEntry(
			id: "av.hapticFeedback",
			category: .appearanceLayout,
			titleKey: "Haptic Feedback",
			chineseTitle: "交互震动反馈",
			sectionTitleKey: "Navigation & Haptics",
			sectionChineseTitle: "导航与触感",
			symbol: "iphone.radiowaves.left.and.right",
			keywords: ["haptic", "taptic", "vibration", "feedback", "touch", "震动", "震感", "触感", "交互反馈"]
		),
		SettingsSearchEntry(
			id: "appearance.ambient",
			category: .appearanceLayout,
			titleKey: "Ambient Mode",
			chineseTitle: "氛围灯",
			sectionTitleKey: "Theme & Appearance",
			sectionChineseTitle: "主题与外观",
			symbol: "sun.haze",
			keywords: ["ambient", "glow", "immersive", "atmosphere", "氛围灯", "环境光", "沉浸式", "流光"]
		),
		SettingsSearchEntry(
			id: "appearance.homeLayout",
			category: .appearanceLayout,
			titleKey: "Homepage Layout",
			chineseTitle: "首页排布",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "square.grid.2x2",
			keywords: ["home", "layout", "grid", "list", "feed", "column", "首页", "排布", "布局", "网格", "列表", "双列", "单列"]
		),
		SettingsSearchEntry(
			id: "appearance.gridColumns",
			category: .appearanceLayout,
			titleKey: "Grid Columns",
			chineseTitle: "网格列数",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "rectangle.split.3x1",
			keywords: ["columns", "pinch", "live", "grid", "网格", "列数", "捏合", "直播", "布局"]
		),
		SettingsSearchEntry(
			id: "appearance.duoCoverPlayer",
			category: .appearanceLayout,
			titleKey: "Cover Display Player Layout",
			chineseTitle: "外屏播放器布局",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "rectangle.inset.filled.and.person.filled",
			keywords: ["duo", "cover", "inner display", "fold", "status bar", "side rail", "player", "adaptive", "外屏", "内屏", "内屏状态栏", "分栏", "折叠", "状态栏", "播放器", "侧边", "布局", "自适应", "隐藏状态栏", "跟随播放控件", "hide status bar"]
		),
		SettingsSearchEntry(
			id: "appearance.homeHero",
			category: .appearanceLayout,
			titleKey: "Show Large First Video Card",
			chineseTitle: "首页首条视频显示大卡片",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "rectangle.topthird.inset.filled",
			keywords: ["hero", "featured", "推荐", "首张", "大卡片", "大图"]
		),
		SettingsSearchEntry(
			id: "appearance.bottomTabs",
			category: .appearanceLayout,
			titleKey: "Customize Bottom Tabs",
			chineseTitle: "自定义底部导航栏",
			sectionTitleKey: "Navigation & Haptics",
			sectionChineseTitle: "导航与触感",
			symbol: "rectangle.bottomthird.inset.filled",
			keywords: ["bottom bar", "tab bar", "底栏", "底部栏", "底部导航", "标签栏"],
			directDetail: .bottomTabs
		),
		SettingsSearchEntry(
			id: "appearance.homeChannels",
			category: .appearanceLayout,
			titleKey: "Customize Home Channels",
			chineseTitle: "自定义首页频道",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "slider.horizontal.3",
			keywords: ["home", "channel", "tab", "order", "hide", "ranking", "customize", "首页", "频道", "排序", "隐藏", "自定义", "排行榜"]
		),
		SettingsSearchEntry(
			id: "appearance.ipadDetail",
			category: .appearanceLayout,
			titleKey: "iPad Detail Layout",
			chineseTitle: "iPad 详情页默认形态",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "rectangle.split.2x1",
			keywords: ["ipad", "split", "stage", "hero", "tablet", "平板", "分栏", "详情页", "舞台"]
		),
		SettingsSearchEntry(
			id: "appearance.coverAspect",
			category: .appearanceLayout,
			titleKey: "Cover Aspect",
			chineseTitle: "封面比例",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "rectangle.on.rectangle",
			keywords: ["cover", "aspect", "ratio", "16:9", "4:3", "thumbnail", "封面", "比例", "缩略图"]
		),
		SettingsSearchEntry(
			id: "appearance.coverDisplay",
			category: .appearanceLayout,
			titleKey: "Cover Display",
			chineseTitle: "封面显示裁切",
			sectionTitleKey: "Feed & Layout",
			sectionChineseTitle: "首页与封面布局",
			symbol: "aspectratio",
			keywords: ["cover", "crop", "fill", "fit", "entire", "封面", "裁切", "填充", "完整显示"]
		),
		SettingsSearchEntry(
			id: "appearance.shareCardStyle",
			category: .appearanceLayout,
			titleKey: "Share Card Style",
			chineseTitle: "分享卡片默认样式",
			sectionTitleKey: "Share Card",
			sectionChineseTitle: "分享卡片",
			symbol: "rectangle.portrait.on.rectangle.portrait.angled",
			keywords: ["share", "card", "poster", "gif", "export", "light card", "dark glow", "分享", "卡片", "海报", "默认样式", "浅色杂志", "暗色流光", "动图"]
		),
		SettingsSearchEntry(
			id: "appearance.shareCardDesc",
			category: .appearanceLayout,
			titleKey: "Include Intro on Share Card",
			chineseTitle: "分享卡片附带简介",
			sectionTitleKey: "Share Card",
			sectionChineseTitle: "分享卡片",
			symbol: "text.alignleft",
			keywords: ["share", "card", "poster", "description", "intro", "synopsis", "分享", "海报", "简介", "附带简介"]
		),
	]

	static let playbackEntries: [SettingsSearchEntry] = [
		SettingsSearchEntry(
			id: "playback.doubleTapSeek", category: .playbackBehavior,
			titleKey: "Double-Tap to Seek", chineseTitle: "双击快进快退",
			sectionTitleKey: "Playback Gestures", sectionChineseTitle: "播放手势", symbol: "hand.tap",
			keywords: ["double tap", "skip interval", "rewind", "forward", "双击", "快进快退时长", "步长"]
		),
		SettingsSearchEntry(
			id: "playback.resistance", category: .playbackBehavior,
			titleKey: "Seek Bar Resistance", chineseTitle: "进度条拖动阻尼",
			sectionTitleKey: "Playback Gestures", sectionChineseTitle: "播放手势", symbol: "slider.horizontal.3",
			keywords: ["scrubbing", "sensitivity", "damping", "拖动", "灵敏度", "阻尼"]
		),
		SettingsSearchEntry(
			id: "playback.dailyLimit",
			category: .playbackBehavior,
			titleKey: "Daily Limit",
			chineseTitle: "每日观看上限",
			sectionTitleKey: "Watch Time",
			sectionChineseTitle: "观看时长",
			symbol: "hourglass",
			keywords: ["limit", "screen time", "statistics", "break", "上限", "时长", "统计", "防沉迷", "休息"]
		),
		SettingsSearchEntry(
			id: "playback.playbackMemory",
			category: .playbackBehavior,
			titleKey: "Remember Speed",
			chineseTitle: "记忆倍速",
			sectionTitleKey: "Per-Creator Preferences",
			sectionChineseTitle: "按 UP 主和番剧记忆",
			symbol: "person.crop.circle.badge.clock",
			keywords: ["speed", "memory", "creator", "uploader", "series", "quality", "倍速", "记忆", "UP主", "番剧", "画质"]
		),
		SettingsSearchEntry(
			id: "playback.mirrorVideo",
			category: .playbackBehavior,
			titleKey: "Mirror Video",
			chineseTitle: "镜像画面",
			sectionTitleKey: "Practice Tools",
			sectionChineseTitle: "练习工具",
			symbol: "arrow.left.and.right.righttriangle.left.righttriangle.right",
			keywords: ["mirror", "flip", "dance", "practice", "镜像", "翻转", "舞蹈", "练习", "A-B", "循环", "截图"]
		),
		SettingsSearchEntry(
			id: "playback.liveReplay",
			category: .playbackBehavior,
			titleKey: "Keep Recent Live Footage",
			chineseTitle: "直播回看缓冲",
			sectionTitleKey: "Live Replay",
			sectionChineseTitle: "直播回看",
			symbol: "gobackward",
			keywords: ["live", "replay", "rewind", "timeshift", "直播", "回看", "时移", "倒退"]
		),
		SettingsSearchEntry(
			id: "playback.order",
			category: .playbackBehavior,
			titleKey: "When Playback Ends",
			chineseTitle: "播完动作",
			sectionTitleKey: "Playback Behavior",
			sectionChineseTitle: "播放行为",
			symbol: "repeat",
			keywords: ["order", "loop", "repeat", "next", "pause", "播完", "循环", "连播", "自动播放", "暂停"]
		),
		SettingsSearchEntry(
			id: "playback.minimumSpeed",
			category: .playbackBehavior,
			titleKey: "Minimum Speed",
			chineseTitle: "最低倍速",
			sectionTitleKey: "Playback Speed Options",
			sectionChineseTitle: "倍速选项",
			symbol: "tortoise",
			keywords: ["rate", "range", "slow", "0.5", "慢放", "倍速范围", "最小倍速", "倍速下限", "播放速度"]
		),
		SettingsSearchEntry(
			id: "playback.maximumSpeed",
			category: .playbackBehavior,
			titleKey: "Maximum Speed",
			chineseTitle: "最高倍速",
			sectionTitleKey: "Playback Speed Options",
			sectionChineseTitle: "倍速选项",
			symbol: "hare",
			keywords: ["rate", "range", "fast", "3x", "快放", "倍速范围", "最大倍速", "倍速上限", "播放速度"]
		),
		SettingsSearchEntry(
			id: "playback.holdSpeed",
			category: .playbackBehavior,
			titleKey: "Long-Press Speed",
			chineseTitle: "长按倍速",
			sectionTitleKey: "Playback Speed Options",
			sectionChineseTitle: "倍速选项",
			symbol: "forward.fill",
			keywords: ["hold speed", "long press", "长按加速", "长按快进"]
		),
		SettingsSearchEntry(
			id: "playback.reverse",
			category: .playbackBehavior,
			titleKey: "Show Reverse Playback",
			chineseTitle: "显示倒放选项",
			sectionTitleKey: "Playback Speed Options",
			sectionChineseTitle: "倍速选项",
			symbol: "backward",
			keywords: ["backwards", "negative", "倒播", "倒放", "反向播放", "负倍速"]
		),
		SettingsSearchEntry(
			id: "playback.portraitMode",
			category: .playbackBehavior,
			titleKey: "Portrait Video Mode",
			chineseTitle: "竖屏视频打开模式",
			sectionTitleKey: "Playback Behavior",
			sectionChineseTitle: "播放行为",
			symbol: "rectangle.portrait.arrowtriangle.2.outward",
			keywords: ["portrait", "vertical", "shorts", "fullscreen", "竖屏", "全屏", "短视频"]
		),
		SettingsSearchEntry(
			id: "playback.liveImmersiveMode",
			category: .playbackBehavior,
			titleKey: "Live Immersive Mode",
			chineseTitle: "直播沉浸模式",
			sectionTitleKey: "Playback Behavior",
			sectionChineseTitle: "播放行为",
			symbol: "tv.inset.filled",
			keywords: ["live", "immersive", "portrait", "landscape", "split", "直播", "沉浸", "沉浸式", "分栏"]
		),
		SettingsSearchEntry(
			id: "playback.backgroundAudio",
			category: .playbackBehavior,
			titleKey: "Background Audio",
			chineseTitle: "后台音频播放",
			sectionTitleKey: "Background & Windows",
			sectionChineseTitle: "后台与小窗",
			symbol: "speaker.wave.2",
			keywords: ["background", "audio", "lock screen", "后台", "息屏", "听视频", "音频"]
		),
		SettingsSearchEntry(
			id: "playback.pip",
			category: .playbackBehavior,
			titleKey: "Picture in Picture",
			chineseTitle: "画中画",
			sectionTitleKey: "Background & Windows",
			sectionChineseTitle: "后台与小窗",
			symbol: "pip",
			keywords: ["pip", "picture in picture", "floating", "画中画", "悬浮窗"]
		),
		SettingsSearchEntry(
			id: "playback.miniPlayer",
			category: .playbackBehavior,
			titleKey: "In-App Mini Player",
			chineseTitle: "应用内小窗",
			sectionTitleKey: "Background & Windows",
			sectionChineseTitle: "后台与小窗",
			symbol: "rectangle.inset.bottomright.filled",
			keywords: ["mini", "player", "in-app", "floating", "小窗", "迷你播放器", "应用内小窗"]
		),
		SettingsSearchEntry(
			id: "playback.autoPlayOnOpen",
			category: .playbackBehavior,
			titleKey: "Auto-Play on Open",
			chineseTitle: "打开视频自动播放",
			sectionTitleKey: "Playback Behavior",
			sectionChineseTitle: "播放行为",
			symbol: "play.circle",
			keywords: ["autoplay", "auto-play", "auto play", "open", "play", "wifi", "自动播放", "直接播放", "打开视频", "仅 Wi-Fi"]
		),
		SettingsSearchEntry(
			id: "playback.resume",
			category: .playbackBehavior,
			titleKey: "Resume Last Position",
			chineseTitle: "自动续播上次进度",
			sectionTitleKey: "Playback Behavior",
			sectionChineseTitle: "播放行为",
			symbol: "clock.arrow.circlepath",
			keywords: ["resume", "position", "history", "progress", "continue", "续播", "上次进度", "继续播放", "记忆进度"]
		),
		SettingsSearchEntry(
			id: "playback.skipIntro",
			category: .playbackBehavior,
			titleKey: "Skip Anime Intro & Outro",
			chineseTitle: "番剧跳过片头片尾",
			sectionTitleKey: "Playback Behavior",
			sectionChineseTitle: "播放行为",
			symbol: "forward.frame",
			keywords: ["anime", "op", "ed", "intro", "outro", "skip", "番剧", "片头", "片尾", "跳过"]
		),
		SettingsSearchEntry(
			id: "playback.highEnergyBar",
			category: .playbackBehavior,
			titleKey: "High-Energy Progress Bar",
			chineseTitle: "高能进度条",
			sectionTitleKey: "Player Interface",
			sectionChineseTitle: "播放器界面",
			symbol: "waveform.path.ecg",
			keywords: ["high energy", "progress", "seek", "bar", "heatmap", "高能", "进度条", "热力曲线"]
		),
		SettingsSearchEntry(
			id: "playback.loadingDisplay",
			category: .playbackBehavior,
			titleKey: "Loading & Speed Display",
			chineseTitle: "加载与网速显示",
			sectionTitleKey: "Player Interface",
			sectionChineseTitle: "播放器界面",
			symbol: "speedometer",
			keywords: ["loading", "speed", "network", "capsule", "spinner", "buffer", "网速", "加载", "缓冲", "速率", "胶囊"]
		),
		SettingsSearchEntry(
			id: "playback.speedCapsulePersistence",
			category: .playbackBehavior,
			titleKey: "Speed Capsule Visibility",
			chineseTitle: "网速胶囊显示时机",
			sectionTitleKey: "Player Interface",
			sectionChineseTitle: "播放器界面",
			symbol: "capsule.portrait",
			keywords: ["speed", "capsule", "persistent", "pinned", "always", "on demand", "traffic", "网速", "胶囊", "常驻", "全程", "按需", "流量"]
		),
		SettingsSearchEntry(
			id: "playback.aiSummary",
			category: .playbackBehavior,
			titleKey: "AI Video Summary",
			chineseTitle: "AI 视频总结",
			sectionTitleKey: "Player Interface",
			sectionChineseTitle: "播放器界面",
			symbol: "sparkles",
			keywords: ["ai", "summary", "tldr", "outline", "视频总结", "智能总结", "摘要", "人工智能"]
		),
	]

	static let mediaAudioEntries: [SettingsSearchEntry] = [
		SettingsSearchEntry(
			id: "playback.wifiQuality",
			category: .mediaAudio,
			titleKey: "Wi-Fi Quality",
			chineseTitle: "Wi-Fi 默认画质",
			sectionTitleKey: "Default Quality",
			sectionChineseTitle: "默认画质与音质",
			symbol: "wifi",
			keywords: ["wifi", "wi-fi", "quality", "resolution", "1080p", "4k", "8k", "hdr", "dolby", "画质", "清晰度", "分辨率", "默认画质"]
		),
		SettingsSearchEntry(
			id: "playback.cellularQuality",
			category: .mediaAudio,
			titleKey: "Cellular Quality",
			chineseTitle: "移动网络默认画质",
			sectionTitleKey: "Default Quality",
			sectionChineseTitle: "默认画质与音质",
			symbol: "antenna.radiowaves.left.and.right",
			keywords: ["cellular", "4g", "5g", "mobile", "data", "quality", "流量", "蜂窝", "移动网络", "画质", "清晰度"]
		),
		SettingsSearchEntry(
			id: "playback.wifiAudio",
			category: .mediaAudio,
			titleKey: "Wi-Fi Audio Quality",
			chineseTitle: "Wi-Fi 默认音质",
			sectionTitleKey: "Default Quality",
			sectionChineseTitle: "默认画质与音质",
			symbol: "waveform",
			keywords: ["wifi", "audio", "hires", "hi-res", "dolby", "flac", "音质", "无损", "杜比"]
		),
		SettingsSearchEntry(
			id: "playback.cellularAudio",
			category: .mediaAudio,
			titleKey: "Cellular Audio Quality",
			chineseTitle: "移动网络默认音质",
			sectionTitleKey: "Default Quality",
			sectionChineseTitle: "默认画质与音质",
			symbol: "waveform.badge.minus",
			keywords: ["cellular", "audio", "mobile", "data", "音质", "流量", "蜂窝"]
		),
		SettingsSearchEntry(
			id: "network.hardwareDecode",
			category: .mediaAudio,
			titleKey: "Hardware Decoding",
			chineseTitle: "硬件解码",
			sectionTitleKey: "Decoding & Engine",
			sectionChineseTitle: "解码与引擎",
			symbol: "cpu",
			keywords: ["hardware", "decode", "videotoolbox", "gpu", "cpu", "硬解", "硬件解码", "软解", "解码"]
		),
		SettingsSearchEntry(
			id: "network.preferredCodec",
			category: .mediaAudio,
			titleKey: "Preferred Codec",
			chineseTitle: "首选视频编码",
			sectionTitleKey: "Decoding & Engine",
			sectionChineseTitle: "解码与引擎",
			symbol: "film",
			keywords: ["codec", "avc", "h264", "hevc", "h265", "av1", "video", "编码", "视频编码", "首选编码"]
		),
		SettingsSearchEntry(
			id: "network.prewarmDecoder",
			category: .mediaAudio,
			titleKey: "Prewarm Decoder",
			chineseTitle: "解码器预热",
			sectionTitleKey: "Decoding & Engine",
			sectionChineseTitle: "解码与引擎",
			symbol: "bolt.badge.clock",
			keywords: ["prewarm", "decoder", "warmup", "startup", "预热", "解码器", "秒开"]
		),
		SettingsSearchEntry(
			id: "av.volumeBoost",
			category: .mediaAudio,
			titleKey: "Volume Boost",
			chineseTitle: "音量增强",
			sectionTitleKey: "Audio & Video Enhancement",
			sectionChineseTitle: "音效与画质增强",
			symbol: "speaker.wave.3",
			keywords: ["volume", "boost", "gain", "loud", "150%", "200%", "audio", "音量", "音量增强", "增大音量", "放大", "增益"]
		),
		SettingsSearchEntry(
			id: "av.equalizer",
			category: .mediaAudio,
			titleKey: "Equalizer",
			chineseTitle: "音效均衡器",
			sectionTitleKey: "Audio & Video Enhancement",
			sectionChineseTitle: "音效与画质增强",
			symbol: "slider.vertical.3",
			keywords: ["equalizer", "eq", "audio", "bass", "treble", "preamp", "sound", "均衡器", "音效", "低音", "高频", "声音"]
		),
		SettingsSearchEntry(
			id: "av.videoEnhancement",
			category: .mediaAudio,
			titleKey: "Video Enhancement",
			chineseTitle: "视频超分与帧率补帧",
			sectionTitleKey: "Audio & Video Enhancement",
			sectionChineseTitle: "音效与画质增强",
			symbol: "sparkles.tv",
			keywords: ["video enhancement", "super resolution", "metalfx", "sr", "frame interpolation", "frc", "fps", "60fps", "120fps", "upscale", "超分", "超分辨率", "补帧", "插帧", "画质增强", "帧率"]
		),
		SettingsSearchEntry(
			id: "av.dynamicHaptics",
			category: .mediaAudio,
			titleKey: "Dynamic Video Haptics",
			chineseTitle: "动感视频震动",
			sectionTitleKey: "Audio & Video Enhancement",
			sectionChineseTitle: "音效与画质增强",
			symbol: "waveform.path",
			keywords: ["dynamic", "haptic", "vibration", "bass", "rhythm", "动感", "动感震动", "震动", "震感", "视频震动", "触感"]
		),
	]

	static let overlayEntries: [SettingsSearchEntry] = [
		SettingsSearchEntry(
			id: "overlays.danmaku",
			category: .playbackBehavior,
			titleKey: "Danmaku",
			chineseTitle: "弹幕设置",
			sectionTitleKey: "Viewing Experience",
			sectionChineseTitle: "观看体验",
			symbol: "bubble.left.and.text.bubble.right",
			keywords: ["danmaku", "bullet", "comment", "barrage", "opacity", "density", "弹幕", "弹幕设置", "透明度", "字号", "屏蔽弹幕"],
			directDetail: .danmaku
		),
		SettingsSearchEntry(
			id: "overlays.subtitles",
			category: .playbackBehavior,
			titleKey: "Subtitles",
			chineseTitle: "字幕与双语设置",
			sectionTitleKey: "Viewing Experience",
			sectionChineseTitle: "观看体验",
			symbol: "captions.bubble",
			keywords: ["subtitle", "captions", "cc", "bilingual", "translate", "speech", "srt", "vtt", "字幕", "双语", "翻译", "语音字幕", "外挂字幕"],
			directDetail: .subtitles
		),
		SettingsSearchEntry(
			id: "overlays.sponsorBlock",
			category: .playbackBehavior,
			titleKey: "SponsorBlock",
			chineseTitle: "空降助手",
			sectionTitleKey: "Viewing Experience",
			sectionChineseTitle: "观看体验",
			symbol: "shield.lefthalf.filled",
			keywords: ["sponsorblock", "sponsor", "skip", "ad", "segment", "空降", "空降助手", "跳过广告", "恰饭"],
			directDetail: .sponsorBlock
		),
	]

	static let communityEntries: [SettingsSearchEntry] = [
		SettingsSearchEntry(
			id: "community.localFilter",
			category: .communityPrivacy,
			titleKey: "Local Content Filter",
			chineseTitle: "本地内容过滤",
			sectionTitleKey: "Content Filtering",
			sectionChineseTitle: "内容过滤",
			symbol: "line.3.horizontal.decrease.circle",
			keywords: ["filter", "local", "keyword", "hide", "mute", "up", "过滤", "屏蔽词", "关键词", "本地过滤", "隐藏视频"]
		),
		SettingsSearchEntry(
			id: "community.aiCommentFilter",
			category: .communityPrivacy,
			titleKey: "AI Comment Filter",
			chineseTitle: "AI 评论过滤",
			sectionTitleKey: "Content Filtering",
			sectionChineseTitle: "内容过滤",
			symbol: "sparkle.magnifyingglass",
			keywords: ["ai", "comment", "filter", "spam", "bot", "auto", "评论过滤", "智能过滤", "垃圾评论", "人工智能"]
		),
		SettingsSearchEntry(
			id: "community.verifyComments",
			category: .communityPrivacy,
			titleKey: "Verify Posted Comments",
			chineseTitle: "发评自动验评",
			sectionTitleKey: "Comments & Community",
			sectionChineseTitle: "评论与社区",
			symbol: "text.badge.checkmark",
			keywords: ["verify", "comment", "shadowban", "auto", "验评", "评论检测", "被夹", "可见性"]
		),
		SettingsSearchEntry(
			id: "community.commentCheck",
			category: .communityPrivacy,
			titleKey: "Comment Check",
			chineseTitle: "评论状态检测",
			sectionTitleKey: "Comments & Community",
			sectionChineseTitle: "评论与社区",
			symbol: "eye.trianglebadge.exclamationmark",
			keywords: ["comment", "check", "shadowban", "status", "评论检测", "验评", "状态检测", "是否被夹"]
		),
		SettingsSearchEntry(
			id: "community.commentOrnaments",
			category: .communityPrivacy,
			titleKey: "Show Comment Ornaments",
			chineseTitle: "显示评论装扮",
			sectionTitleKey: "Comments & Community",
			sectionChineseTitle: "评论与社区",
			symbol: "sparkles",
			keywords: ["ornament", "decoration", "badge", "fan", "comment", "评论装扮", "装扮", "粉丝勋章", "挂件"]
		),
		SettingsSearchEntry(
			id: "community.commentTranslation",
			category: .communityPrivacy,
			titleKey: "Official Comment Translation",
			chineseTitle: "官方评论翻译",
			sectionTitleKey: "Comment Translation",
			sectionChineseTitle: "评论翻译",
			symbol: "translate",
			keywords: ["translate", "translation", "comment", "foreign", "bilingual", "翻译", "评论翻译", "外语", "双语"]
		),
		SettingsSearchEntry(
			id: "community.commentTranslationDisplay",
			category: .communityPrivacy,
			titleKey: "Translation Display",
			chineseTitle: "译文显示方式",
			sectionTitleKey: "Comment Translation",
			sectionChineseTitle: "评论翻译",
			symbol: "text.below.photo",
			keywords: ["bilingual", "replace", "original", "translation", "双语对照", "替换原文", "译文"]
		),
		SettingsSearchEntry(
			id: "community.commentTranslationLanguage",
			category: .communityPrivacy,
			titleKey: "Translate To",
			chineseTitle: "目标语言",
			sectionTitleKey: "Comment Translation",
			sectionChineseTitle: "评论翻译",
			symbol: "globe",
			keywords: ["language", "target", "translate", "语言", "目标语言", "繁体", "英文", "日文"]
		),
		SettingsSearchEntry(
			id: "community.commentTranslationAuto",
			category: .communityPrivacy,
			titleKey: "Auto-Translate Foreign Comments",
			chineseTitle: "自动翻译外语评论",
			sectionTitleKey: "Comment Translation",
			sectionChineseTitle: "评论翻译",
			symbol: "wand.and.stars",
			keywords: ["auto", "translate", "foreign", "自动翻译", "外语评论"]
		),
		SettingsSearchEntry(
			id: "community.blocking",
			category: .communityPrivacy,
			titleKey: "Enable Blocking",
			chineseTitle: "启用黑名单",
			sectionTitleKey: "Privacy & Safety",
			sectionChineseTitle: "隐私与安全",
			symbol: "hand.raised",
			keywords: ["block", "blacklist", "mute", "ban", "黑名单", "屏蔽", "拉黑"]
		),
		SettingsSearchEntry(
			id: "community.blockedUsers",
			category: .communityPrivacy,
			titleKey: "Blocked Users",
			chineseTitle: "黑名单管理",
			sectionTitleKey: "Privacy & Safety",
			sectionChineseTitle: "隐私与安全",
			symbol: "person.crop.circle.badge.xmark",
			keywords: ["blocked", "users", "blacklist", "manage", "黑名单", "黑名单用户", "已拉黑", "管理"]
		),
		SettingsSearchEntry(
			id: "community.clipboard",
			category: .communityPrivacy,
			titleKey: "Clipboard Link Detection",
			chineseTitle: "剪贴板链接自动识别",
			sectionTitleKey: "Privacy & Safety",
			sectionChineseTitle: "隐私与安全",
			symbol: "doc.on.clipboard",
			keywords: ["clipboard", "paste", "link", "url", "bvid", "privacy", "剪贴板", "粘贴板", "链接识别", "自动识别", "隐私"]
		),
		SettingsSearchEntry(
			id: "community.pauseWatchHistory",
			category: .communityPrivacy,
			titleKey: "Pause Watch History",
			chineseTitle: "无痕观看（暂停观看历史）",
			sectionTitleKey: "Privacy & Safety",
			sectionChineseTitle: "隐私与安全",
			symbol: "eye.slash",
			keywords: ["incognito", "history", "pause", "private", "shadow", "无痕", "暂停历史", "观看历史", "隐私"]
		),
		SettingsSearchEntry(
			id: "community.spotlightIndexing",
			category: .communityPrivacy,
			titleKey: "Spotlight Indexing",
			chineseTitle: "聚焦搜索索引",
			sectionTitleKey: "Privacy & Safety",
			sectionChineseTitle: "隐私与安全",
			symbol: "magnifyingglass.circle",
			keywords: ["spotlight", "search", "index", "handoff", "system", "聚焦", "聚焦搜索", "系统搜索", "索引", "接力"]
		),
	]

	static let networkStorageEntries: [SettingsSearchEntry] = [
		SettingsSearchEntry(
			id: "network.cdn",
			category: .networkStorage,
			titleKey: "CDN Settings",
			chineseTitle: "智能 CDN",
			sectionTitleKey: "Network & Delivery",
			sectionChineseTitle: "网络与传输",
			symbol: "server.rack",
			keywords: ["cdn", "smart cdn", "pcdn", "node", "route", "speed", "mirror", "节点", "测速", "智能CDN", "线路", "屏蔽PCDN"]
		),
		SettingsSearchEntry(
			id: "network.preload",
			category: .networkStorage,
			titleKey: "Preload Strategy",
			chineseTitle: "预加载缓冲策略",
			sectionTitleKey: "Network & Delivery",
			sectionChineseTitle: "网络与传输",
			symbol: "arrow.down.circle.dotted",
			keywords: ["preload", "buffer", "prefetch", "memory", "预加载", "缓冲", "缓冲策略"]
		),
		SettingsSearchEntry(
			id: "network.multiConnection",
			category: .networkStorage,
			titleKey: "Parallel Connections",
			chineseTitle: "多连接并发加速",
			sectionTitleKey: "Network & Delivery",
			sectionChineseTitle: "网络与传输",
			symbol: "arrow.triangle.branch",
			keywords: ["parallel", "multi", "connection", "concurrent", "accelerate", "多线程", "多连接", "并发", "加速"]
		),
		SettingsSearchEntry(
			id: "network.multiConnectionPreset",
			category: .networkStorage,
			titleKey: "Acceleration Level",
			chineseTitle: "加速档位",
			sectionTitleKey: "Network & Delivery",
			sectionChineseTitle: "网络与传输",
			symbol: "speedometer",
			keywords: ["parallel connections", "aggressive", "standard", "gentle", "多线程加速", "多线程连接", "激进", "标准", "温和"]
		),
		SettingsSearchEntry(
			id: "network.multiConnectionCellular",
			category: .networkStorage,
			titleKey: "Use on Cellular",
			chineseTitle: "允许移动网络多连接",
			sectionTitleKey: "Network & Delivery",
			sectionChineseTitle: "网络与传输",
			symbol: "antenna.radiowaves.left.and.right",
			keywords: ["parallel", "multi", "cellular", "4g", "5g", "移动网络", "蜂窝", "流量", "多连接"]
		),
		SettingsSearchEntry(
			id: "network.multiDownloads",
			category: .networkStorage,
			titleKey: "Multi-Connection Downloads",
			chineseTitle: "多连接离线下载",
			sectionTitleKey: "Downloads & Storage",
			sectionChineseTitle: "下载与存储",
			symbol: "arrow.triangle.branch",
			keywords: ["download", "offline", "multi", "parallel", "离线", "下载", "多线程下载", "多连接下载"]
		),
		SettingsSearchEntry(
			id: "network.cellularDownloads",
			category: .networkStorage,
			titleKey: "Download over Cellular",
			chineseTitle: "允许流量下载",
			sectionTitleKey: "Downloads & Storage",
			sectionChineseTitle: "下载与存储",
			symbol: "arrow.down.circle",
			keywords: ["download", "cellular", "mobile", "data", "离线", "流量下载", "蜂窝下载"]
		),
		SettingsSearchEntry(
			id: "network.cachedData",
			category: .networkStorage,
			titleKey: "Cached Data",
			chineseTitle: "已缓存体积",
			sectionTitleKey: "Downloads & Storage",
			sectionChineseTitle: "下载与存储",
			symbol: "internaldrive",
			keywords: ["cache", "disk", "storage", "size", "space", "缓存", "存储", "空间", "体积"]
		),
		SettingsSearchEntry(
			id: "network.maxCacheSize",
			category: .networkStorage,
			titleKey: "Max Cache Size",
			chineseTitle: "缓存上限",
			sectionTitleKey: "Downloads & Storage",
			sectionChineseTitle: "下载与存储",
			symbol: "gauge.with.needle",
			keywords: ["cache", "limit", "max", "storage", "quota", "缓存", "上限", "限制", "存储"]
		),
		SettingsSearchEntry(
			id: "network.clearCache",
			category: .networkStorage,
			titleKey: "Clear Cache",
			chineseTitle: "清理缓存",
			sectionTitleKey: "Downloads & Storage",
			sectionChineseTitle: "下载与存储",
			symbol: "trash",
			keywords: ["clear", "clean", "cache", "delete", "free", "清理", "清除缓存", "释放空间"]
		),
		SettingsSearchEntry(
			id: "network.appleTVCompanion",
			category: .networkStorage,
			titleKey: "Apple TV Companion",
			chineseTitle: "Apple TV 伴侣连接",
			sectionTitleKey: "Apple TV",
			sectionChineseTitle: "Apple TV",
			symbol: "appletv",
			keywords: ["apple tv", "tvos", "companion", "pair", "qr", "lan", "sync", "伴侣", "配对", "扫码", "电视", "局域网", "同步"]
		),
	]

	static let diagnosticsAboutEntries: [SettingsSearchEntry] = [
		SettingsSearchEntry(
			id: "diagnostics.hangReports",
			category: .diagnosticsAbout,
			titleKey: "View App Reports",
			chineseTitle: "应用卡顿报告",
			sectionTitleKey: "Diagnostics",
			sectionChineseTitle: "诊断与日志",
			symbol: "exclamationmark.triangle",
			keywords: ["hang", "freeze", "crash", "report", "diagnostic", "卡顿", "报告", "应用报告", "崩溃", "诊断"]
		),
		SettingsSearchEntry(
			id: "diagnostics.debugLogging",
			category: .diagnosticsAbout,
			titleKey: "Debug Logging",
			chineseTitle: "播放调试日志",
			sectionTitleKey: "Diagnostics",
			sectionChineseTitle: "诊断与日志",
			symbol: "waveform.path.ecg",
			keywords: ["debug", "log", "logging", "trace", "diagnostic", "调试", "日志", "播放日志", "诊断"]
		),
		SettingsSearchEntry(
			id: "diagnostics.experiments",
			category: .diagnosticsAbout,
			titleKey: "Experimental Features",
			chineseTitle: "实验特性",
			sectionTitleKey: "Experiments & Setup",
			sectionChineseTitle: "实验与向导",
			symbol: "flask",
			keywords: ["experimental", "labs", "beta", "http2", "http/2", "probe", "engine", "vod", "live", "实验", "实验特性", "实验功能", "测速", "引擎"]
		),
		SettingsSearchEntry(
			id: "diagnostics.setupWizard",
			category: .diagnosticsAbout,
			titleKey: "Setup Wizard",
			chineseTitle: "初始设置向导",
			sectionTitleKey: "Experiments & Setup",
			sectionChineseTitle: "实验与向导",
			symbol: "wand.and.stars",
			keywords: ["setup", "wizard", "onboarding", "guide", "initial", "向导", "初始设置", "引导"]
		),
		SettingsSearchEntry(
			id: "diagnostics.settingsBackup",
			category: .diagnosticsAbout,
			titleKey: "Settings Backup & Restore",
			chineseTitle: "备份与恢复设置",
			sectionTitleKey: "Experiments & Setup",
			sectionChineseTitle: "实验与向导",
			symbol: "arrow.up.arrow.down.circle",
			keywords: ["backup", "restore", "export", "import", "json", "settings", "sideload", "备份", "恢复", "导出", "导入", "配置", "侧载", "换机"]
		),
		SettingsSearchEntry(
			id: "diagnostics.about",
			category: .diagnosticsAbout,
			titleKey: "About",
			chineseTitle: "关于",
			sectionTitleKey: "About",
			sectionChineseTitle: "关于",
			symbol: "info.circle",
			keywords: [
				"about", "version", "build", "commit", "developer", "piliplus",
				"github", "star", "update", "release", "sidestore", "altstore", "feather", "license", "credits",
				"关于", "版本", "构建号", "开发者", "更新", "检查更新", "侧载", "订阅源", "开源", "致谢", "协议",
			]
		),
	]
}
