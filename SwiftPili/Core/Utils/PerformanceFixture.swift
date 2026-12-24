import Foundation
import Kingfisher
import UIKit

@MainActor
enum PerformanceFixture {
	static let isEnabled = ProcessInfo.processInfo.arguments.contains("-uikit_perf_fixture")
		&& UserDefaults.standard.bool(forKey: "uikit_perf_fixture")

	static var clearsImageCacheOnLaunch: Bool {
		isEnabled && UserDefaults.standard.bool(forKey: "uikit_perf_clear_cache")
	}

	private static var cachedCoverURLs: [String]?
	private static var preparation: Task<Void, Never>?

	static func prepareLaunchIfNeeded() async {
		guard isEnabled else { return }
		if let preparation { return await preparation.value }
		let task = Task { await prepareCache() }
		preparation = task
		await task.value
	}

	private static func prepareCache() async {
		let cache = ImageCache(name: "swiftpili-perf")
		KingfisherManager.shared.cache = cache
		KingfisherManager.shared.defaultOptions.append(.targetCache(cache))
		if clearsImageCacheOnLaunch {
			cache.clearMemoryCache()
			await withCheckedContinuation { done in
				cache.clearDiskCache { done.resume() }
			}
		}
		_ = coverURLs()
	}

	private static let base58 = Array("123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz")

	static func bvid(for index: Int) -> String {
		var value = max(1, index)
		var chars: [Character] = []
		while value > 0 {
			chars.append(base58[value % base58.count])
			value /= base58.count
		}
		while chars.count < 7 { chars.append("1") }
		return "BV1PF" + String(chars.reversed())
	}

	static func makeHomeViewModel() -> HomeViewModel {
		let covers = coverURLs()
		let store = HomeFeedSnapshotStore(fileURL: FileManager.default.temporaryDirectory
			.appendingPathComponent("swiftpili-perf-home.json"))
		if clearsImageCacheOnLaunch { store.clear() }
		return HomeViewModel(
			fetchRecommendations: { freshIdx, ps in
				let page = max(1, freshIdx)
				let count = max(18, ps)
				let base = (page - 1) * count
				let items: [RecommendResult.RecommendItem] = (0 ..< count).map { offset in
					let idx = base + offset + 1
					let bvid = Self.bvid(for: idx)
					let cover = covers[idx % max(1, covers.count)]
					return RecommendResult.RecommendItem(
						id: 900_000 + idx,
						bvid: bvid,
						title: "Fixture Video #\(idx) — Smooth UIKit Feed Benchmark Card",
						pic: cover,
						pic4By3: nil,
						cover43: nil,
						duration: 180 + (idx % 900),
						owner: .init(mid: 10_000 + (idx % 40), name: "Creator \(idx % 40 + 1)", face: cover),
						stat: .init(view: 12_000 + idx * 317, like: 900 + idx * 19, danmaku: 120 + idx * 3),
						goto: "av",
						uri: nil,
						roomId: nil
					)
				}
				return RecommendResult(item: items)
			},
			snapshotStore: store,
			snapshotAccountScope: { "uikit-perf-fixture" }
		)
	}

	static func populate(_ model: VideoDetailViewModel, id: VideoID) -> Bool {
		guard isEnabled, case .bvid(let bvid) = id, bvid.hasPrefix("BV1PF") else { return false }
		if model.loadedID == id, model.commentsReadyForNavigation { return true }
		let cover = coverURLs()[1]
		let metadata: [String: Any] = [
			"aid": 170001, "bvid": bvid, "cid": 1, "title": "Fixture Video", "desc": "",
			"pic": cover, "duration": 180, "pubdate": 1735000000,
			"owner": ["mid": 10001, "name": "Creator", "face": cover],
			"stat": ["view": 100, "danmaku": 0, "reply": 80, "favorite": 0, "coin": 0, "share": 0, "like": 10]
		]
		guard let data = try? JSONSerialization.data(withJSONObject: metadata),
			  let info = try? JSONDecoder().decode(VideoInfo.self, from: data) else { return false }
		model.loadedID = id
		model.videoInfo = info
		model.currentCid = info.cid
		let source = VideoDetailViewModel.CommentSource(videoID: id, aid: info.aid, generation: model.commentSourceGeneration)
		model.commentMetadataSource = source
		model.commentListReceipt = .init(source: source, sort: model.commentSort, lineage: UUID())
		model.commentsLoadedAid = info.aid
		model.commentsHaveMore = false
		model.comments = makeCommentItems(count: info.stat.reply)
		model.commentTotal = model.comments.count
		return true
	}

	static func makeDynamicsItems(count: Int = 24) -> [DynamicFeedResult.DynamicItem] {
		let covers = coverURLs()
		return (1 ... max(1, count)).map { idx in
			let cover = covers[idx % max(1, covers.count)]
			let json = """
			{
				"id_str": "fixture-dyn-\(idx)",
				"type": "DYNAMIC_TYPE_DRAW",
				"modules": {
					"module_author": {
						"mid": \(20_000 + (idx % 30)),
						"name": "Fixture Author \(idx % 30 + 1)",
						"face": "\(cover)",
						"pub_time": "\(idx)m ago",
						"pub_ts": \(1_735_000_000 - idx * 60)
					},
					"module_dynamic": {
						"desc": {
							"text": "Fixture dynamic post #\(idx) for deterministic UIKit waterfall and scroll benchmarks."
						},
						"major": {
							"type": "MAJOR_TYPE_DRAW",
							"draw": {
								"items": [
									{ "src": "\(cover)", "width": 640, "height": 360 }
								]
							}
						}
					},
					"module_stat": {
						"comment": { "count": \(idx * 2) },
						"forward": { "count": \(idx) },
						"like": { "count": \(idx * 7), "status": false }
					}
				}
			}
			"""
			return try! JSONDecoder().decode(DynamicFeedResult.DynamicItem.self, from: Data(json.utf8))
		}
	}

	static func makeCommentItems(count: Int = 40) -> [CommentResult.CommentItem] {
		let covers = coverURLs()
		return (1 ... max(1, count)).map { idx in
			let cover = covers[idx % max(1, covers.count)]
			let json = """
			{
				"rpid": \(800_000 + idx),
				"oid": 170001,
				"type": 1,
				"mid": \(30_000 + (idx % 50)),
				"root": 0,
				"parent": 0,
				"count": 0,
				"rcount": 0,
				"ctime": \(1_735_000_000 - idx * 30),
				"like": \(idx * 3),
				"action": 0,
				"member": {
					"mid": "\(30_000 + (idx % 50))",
					"uname": "Commenter \(idx % 50 + 1)",
					"avatar": "\(cover)"
				},
				"content": {
					"message": "Deterministic fixture comment #\(idx) checking incremental append, line breaks, and reuse."
				}
			}
			"""
			return try! JSONDecoder().decode(CommentResult.CommentItem.self, from: Data(json.utf8))
		}
	}

	private static func coverURLs() -> [String] {
		if let cachedCoverURLs { return cachedCoverURLs }
		let dir = FileManager.default.temporaryDirectory
			.appendingPathComponent("swiftpili-uikit-perf-covers", isDirectory: true)
		try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		let palette: [(UIColor, UIColor)] = [
			(.systemBlue, .systemIndigo),
			(.systemTeal, .systemCyan),
			(.systemOrange, .systemPink),
			(.systemGreen, .systemMint),
			(.systemPurple, .systemBlue),
			(.systemRed, .systemOrange),
			(.systemIndigo, .systemTeal),
			(.systemYellow, .systemOrange),
			(.systemPink, .systemPurple),
			(.systemCyan, .systemBlue),
			(.systemMint, .systemGreen),
			(.systemBrown, .systemOrange),
		]
		var urls: [String] = []
		let size = CGSize(width: 640, height: 360)
		let format = UIGraphicsImageRendererFormat()
		format.scale = 1
		let renderer = UIGraphicsImageRenderer(size: size, format: format)
		for (index, colors) in palette.enumerated() {
			let file = dir.appendingPathComponent("cover-\(index).png")
			if !FileManager.default.fileExists(atPath: file.path) {
				let data = renderer.pngData { ctx in
					colors.0.setFill()
					ctx.fill(CGRect(origin: .zero, size: size))
					colors.1.setFill()
					ctx.fill(CGRect(x: 0, y: size.height * 0.52, width: size.width, height: size.height * 0.48))
					UIColor.white.withAlphaComponent(0.22).setFill()
					ctx.cgContext.fillEllipse(in: CGRect(x: 44 + CGFloat(index * 18), y: 40, width: 160, height: 160))
				}
				try? data.write(to: file, options: .atomic)
			}
			urls.append(file.absoluteString)
		}
		cachedCoverURLs = urls
		return urls
	}
}
