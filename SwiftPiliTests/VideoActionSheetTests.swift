import Foundation
import Testing
import UIKit
import WebKit
@testable import SwiftPili

@MainActor
@Suite("Video favorite and report sheets")
struct VideoActionSheetTests {
	private typealias Folder = FavFolderListResult.FavFolder
	private typealias Metadata = VideoActionSheetFolders.Metadata

	@Test func duplicateFavoriteFolderMetadataKeepsTheLatestEntry() {
		let folders = VideoActionSheetFolders.metadataByID([
			.init(id: 17, title: "Original"), .init(id: 18, title: "Other"),
			.init(id: 17, title: "Renamed", mediaCount: 3)
		])
		#expect(folders.count == 2)
		#expect(folders[17]?.title == "Renamed")
		#expect(folders[17]?.mediaCount == 3)
	}

	private func folder(_ id: Int, _ title: String, count: Int? = nil) -> Folder {
		Folder(id: id, title: title, mediaCount: count, favState: 0)
	}

	private func model(folders: [Folder] = [], selection: Set<Int> = [], aid: Int? = nil,
					   metadata: Metadata = [:], current: @escaping () -> Bool = { true },
					   fetchMetadata: @escaping @MainActor () async -> Metadata? = { nil },
					   cache: @escaping (Metadata) -> Void = { _ in },
					   create: @escaping @MainActor (String, Bool) async throws -> Void = { _, _ in },
					   fetchFolders: @escaping @MainActor (Int) async throws -> [Folder] = { _ in [] }) -> VideoActionSheetFolders {
		VideoActionSheetFolders(folders: folders, selection: selection, aid: aid, metadata: metadata, current: current,
								fetchMetadata: fetchMetadata, cache: cache, create: create, fetchFolders: fetchFolders)
	}

	private final class WindowRoot: UIViewController {
		var ready: (() -> Void)?

		override func viewDidAppear(_ animated: Bool) {
			super.viewDidAppear(animated)
			let callback = ready
			ready = nil
			callback?()
		}
	}

	@Test("Toggles stay local through bridge updates, and Done confirms exactly once before dismissing")
	func selection() async throws {
		let state = model(folders: [folder(1, "First"), folder(2, "Second")], selection: [1])
		let page = VideoActionSheetFavoritesController(model: state)
		let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
		let window = UIWindow(windowScene: scene)
		let host = WindowRoot()
		window.rootViewController = host
		await withCheckedContinuation { continuation in
			host.ready = { continuation.resume() }
			window.isHidden = false
		}
		host.addChild(page)
		page.view.frame = host.view.bounds
		page.beginAppearanceTransition(true, animated: false)
		host.view.addSubview(page.view)
		page.didMove(toParent: host)
		page.endAppearanceTransition()
		defer {
			page.willMove(toParent: nil)
			page.beginAppearanceTransition(false, animated: false)
			page.view.removeFromSuperview()
			page.endAppearanceTransition()
			page.removeFromParent()
			page.tearDown()
			window.isHidden = true
			window.rootViewController = nil
		}
		let table = try #require(page.tableView)
		try #require(table.window === window)
		try #require(!table.bounds.isEmpty)
		table.layoutIfNeeded()
		var events: [String] = []
		page.update(reload: nil, onConfirm: { _ in events.append("old") }, dismiss: { events.append("old dismiss") })
		UIView.performWithoutAnimation {
			page.tableView(table, didSelectRowAt: .init(row: 0, section: 1))
			page.tableView(table, didSelectRowAt: .init(row: 1, section: 1))
			table.layoutIfNeeded()
		}
		#expect(events.isEmpty)
		page.update(reload: nil, onConfirm: { ids in
			#expect(ids == [2])
			events.append("confirm")
		}, dismiss: { events.append("dismiss") })
		let done = try #require(page.navigationItem.rightBarButtonItem?.primaryAction)
		UIButton().sendAction(done)
		UIButton().sendAction(done)
		#expect(events == ["confirm", "dismiss"])
	}

	@Test("Empty lists keep New Folder available; Cancel and stale Done never submit", arguments: [false, true])
	func cancel(stale: Bool) throws {
		var current = true
		let page = VideoActionSheetFavoritesController(model: model(current: { current }))
		page.loadViewIfNeeded()
		let table = try #require(page.tableView)
		#expect(table.numberOfSections == 2)
		#expect(table.separatorStyle == .none)
		let add = IndexPath(row: 0, section: 0)
		let empty = IndexPath(row: 0, section: 1)
		#expect(page.tableView(table, willSelectRowAt: add) == add)
		#expect(page.tableView(table, willSelectRowAt: empty) == nil)
		let cell = page.tableView(table, cellForRowAt: empty)
		let feedback = try #require(cell.contentConfiguration as? UIContentUnavailableConfiguration)
		#expect(feedback.text == String(localized: "No Folders"))
		var dismissals = 0
		page.update(reload: nil, onConfirm: { _ in Issue.record("Unexpected commit") }, dismiss: { dismissals += 1 })
		current = !stale
		let button = stale ? page.navigationItem.rightBarButtonItem : page.navigationItem.leftBarButtonItem
		let action = try #require(button?.primaryAction)
		UIButton().sendAction(action)
		#expect(dismissals == 1)
	}

	@Test func selectingBeforeMetadataArrivesKeepsSelectionAndUpdatesVisiblePrivacy() async throws {
		let scene = try await activeMessageTestScene()
		let window = UIWindow(windowScene: scene)
		let (started, signal) = AsyncStream<Void>.makeStream()
		var pending: CheckedContinuation<Metadata?, Never>?
		let state = model(folders: [folder(1, "Saved")], fetchMetadata: {
			await withCheckedContinuation { pending = $0; signal.yield(()) }
		})
		let page = VideoActionSheetFavoritesController(model: state)
		window.rootViewController = UINavigationController(rootViewController: page)
		window.isHidden = false
		defer { page.tearDown(); window.isHidden = true }
		window.layoutIfNeeded()
		for await _ in started { break }
		let path = IndexPath(row: 0, section: 1)
		page.tableView(page.tableView, didSelectRowAt: path)
		#expect(state.selection == [1])
		let task = state.metadataTask
		pending?.resume(returning: [1: .init(id: 1, title: "Saved", attr: 1)])
		await task?.value
		page.tableView.layoutIfNeeded()
		let cell = try #require(page.tableView.cellForRow(at: path))
		#expect(cell.accessibilityLabel?.contains(String(localized: "Private Folder")) == true)
		#expect(cell.accessibilityTraits.contains(.selected))
	}

	@Test("Private, default, count and checkmark semantics do not leak across reused folder cells")
	func rowReuse() throws {
		let cell = VideoActionSheetFolderCell(style: .default, reuseIdentifier: nil)
		cell.configure(folder(1, "One", count: 15), meta: .init(id: 1, title: "One", attr: 1), selected: true)
		let label = try #require(cell.accessibilityLabel)
		#expect(label.contains(String(localized: "Private Folder")))
		#expect(label.contains(String(localized: "Default")))
		#expect(label.contains(String(format: String(localized: "%lld items"), 15)))
		#expect(cell.accessibilityTraits.contains(.selected))
		cell.configure(folder(1, "One"), meta: .init(id: 1, title: "One", mediaCount: 7), selected: false)
		#expect(cell.accessibilityLabel?.contains(String(format: String(localized: "%lld items"), 7)) == true)
		cell.configure(folder(2, "Two"), meta: nil, selected: false)
		#expect(cell.accessibilityLabel == "Two")
		#expect(!cell.accessibilityTraits.contains(.selected))
	}

	@Test("Create trims the title, locks form dismissal, honors privacy and prefers the portrait reload callback")
	func create() async throws {
		var created: [String] = []
		let rows = [folder(1, "Other"), folder(2, "Existing"), folder(4, "Concurrent"), folder(5, "Other")]
		let state = model(folders: Array(rows.prefix(2)), selection: [2], aid: 71, fetchMetadata: {
			[5: .init(id: 5, title: "Other", attr: 3)]
		}, create: { name, isPrivate in
			created.append(name)
			#expect(isPrivate)
		}, fetchFolders: { _ in Issue.record("Portrait callback must win"); return [] })
		state.reload = { rows }
		var results: [Bool] = []
		let editor = VideoActionSheetCreateController(model: state) { results.append($0) }
		let navigation = UINavigationController(rootViewController: editor)
		editor.loadViewIfNeeded()
		let save = try #require(editor.navigationItem.rightBarButtonItem)
		let action = try #require(save.primaryAction)
		editor.titleField.text = "  \n"
		editor.titleField.sendActions(for: .editingChanged)
		#expect(!save.isEnabled)
		UIButton().sendAction(action)
		#expect(editor.saveTask == nil)
		editor.titleField.text = " Other \n"
		editor.titleField.sendActions(for: .editingChanged)
		editor.privacy.isOn = true
		#expect(save.isEnabled)
		UIButton().sendAction(action)
		UIButton().sendAction(action)
		#expect(navigation.isModalInPresentation)
		#expect(editor.navigationItem.leftBarButtonItem?.isEnabled == false)
		#expect(editor.navigationItem.rightBarButtonItem?.customView is UIActivityIndicatorView)
		await editor.saveTask?.value
		#expect(created == ["Other"] && results == [true])
		#expect(state.folders.map(\.id) == [1, 2, 4, 5])
		#expect(state.selection == [2, 5])
		#expect(state.metadata[5]?.isPrivate == true)
	}

	@Test("Failed creation leaves edits intact; retry refreshes by aid or falls back to sorted metadata", arguments: [false, true])
	func retry(hasAid: Bool) async throws {
		var attempts = 0
		var requested: [Int] = []
		let rows = [folder(1, "Old"), folder(3, "New")]
		let state = model(folders: [rows[0]], selection: [1], aid: hasAid ? 77 : nil, fetchMetadata: {
			[3: .init(id: 3, title: "New"), 1: .init(id: 1, title: "Old")]
		}, create: { _, _ in
			attempts += 1
			if attempts == 1 { throw BiliError.httpError(statusCode: 503) }
		}, fetchFolders: { aid in requested.append(aid); return rows })
		do {
			try await state.createAndSelect(title: "New", isPrivate: false)
			Issue.record("Creation failure was swallowed")
		} catch {
			#expect(error.localizedDescription == BiliError.httpError(statusCode: 503).localizedDescription)
		}
		#expect(!state.isCreating && state.selection == [1] && requested.isEmpty)
		try await state.createAndSelect(title: "New", isPrivate: false)
		#expect(requested == (hasAid ? [77] : []))
		#expect(state.folders.map(\.id) == [1, 3])
		#expect(state.selection == [1, 3])
	}

	@Test("Complete seed skips fetching, and a retired sheet ignores late metadata and never updates the shared cache")
	func lateMetadata() async {
		let old = folder(1, "Old")
		let complete = model(folders: [old], metadata: [1: .init(id: 1, title: "Old")])
		complete.refreshMetadataIfNeeded { Issue.record("Unexpected reload") }
		#expect(complete.metadataTask == nil)
		let (started, signal) = AsyncStream<Void>.makeStream()
		var pending: CheckedContinuation<Metadata?, Never>?
		let state = model(folders: [old], fetchMetadata: {
			await withCheckedContinuation { pending = $0; signal.yield(()) }
		}, cache: { _ in Issue.record("Stale metadata cached") })
		state.refreshMetadataIfNeeded { Issue.record("Stale metadata rendered") }
		let task = state.metadataTask
		for await _ in started { break }
		state.tearDown()
		pending?.resume(returning: [1: .init(id: 1, title: "Late")])
		await task?.value
		#expect(state.metadata.isEmpty)
	}

	@Test("Account change during folder refresh cannot select or publish the other account's folders")
	func changedAccount() async {
		var current = true
		let state = model(folders: [folder(1, "Old")], selection: [1], current: { current }, fetchMetadata: {
			[9: .init(id: 9, title: "New")]
		}, cache: { _ in Issue.record("Unexpected cache write") })
		let other = folder(9, "New")
		state.reload = { current = false; return [other] }
		do {
			try await state.createAndSelect(title: "New", isPrivate: false)
			Issue.record("Stale account accepted")
		} catch { #expect(error is CancellationError) }
		#expect(state.selection == [1] && state.folders.map(\.id) == [1])
		#expect(state.metadata.isEmpty && !state.isCreating)
	}

	@Test("Report uses the official aid-specific page and an ephemeral web view; Close stops a pending load")
	func report() throws {
		let page = VideoActionSheetReportController(aid: 482)
		var completions = 0
		page.onDone = { completions += 1 }
		page.loadViewIfNeeded()
		let web = try #require(page.view as? WKWebView)
		#expect(page.url.absoluteString == "https://www.bilibili.com/appeal/?avid=482")
		#expect(!web.configuration.websiteDataStore.isPersistent)
		#expect(page.title == String(localized: "Report Video"))
		let done = try #require(page.navigationItem.leftBarButtonItem?.primaryAction)
		UIButton().sendAction(done)
		UIButton().sendAction(done)
		#expect(completions == 1 && !web.isLoading)
	}

	@Test("Default favorite folder store isolates accounts and clears cleanly")
	func defaultFavoriteFolderStore() throws {
		let suiteName = "SwiftPili.DefaultFavTests.\(UUID().uuidString)"
		let defaults = try #require(UserDefaults(suiteName: suiteName))
		defer { defaults.removePersistentDomain(forName: suiteName) }

		#expect(DefaultFavoriteFolderStore.current(for: "1001", defaults: defaults) == nil)
		let folderA = DefaultFavoriteFolder(id: 42, title: "Watch Later Picks")
		DefaultFavoriteFolderStore.set(folderA, for: "1001", defaults: defaults)
		#expect(DefaultFavoriteFolderStore.current(for: "1001", defaults: defaults) == folderA)
		#expect(DefaultFavoriteFolderStore.isDefault(folderID: 42, for: "1001", defaults: defaults))
		#expect(DefaultFavoriteFolderStore.current(for: "2002", defaults: defaults) == nil)
		#expect(!DefaultFavoriteFolderStore.isDefault(folderID: 42, for: "2002", defaults: defaults))

		DefaultFavoriteFolderStore.set(nil, for: "1001", defaults: defaults)
		#expect(DefaultFavoriteFolderStore.current(for: "1001", defaults: defaults) == nil)
	}

	@Test("Favorites sheet toggles quick-save default folder, updates footer, and scopes Quick Save badge")
	func defaultFavoriteSheetControls() throws {
		var persisted: [DefaultFavoriteFolder?] = []
		let state = VideoActionSheetFolders(
			folders: [folder(10, "Tech"), folder(20, "Music")],
			selection: [],
			aid: 99,
			metadata: [:],
			defaultFolder: nil,
			saveDefaultFolder: { persisted.append($0) },
			current: { true },
			fetchMetadata: { nil },
			cache: { _ in },
			create: { _, _ in },
			fetchFolders: { _ in [] }
		)
		let page = VideoActionSheetFavoritesController(model: state)
		page.loadViewIfNeeded()
		let table = try #require(page.tableView)

		let unsetFooter = page.tableView(table, titleForFooterInSection: 1)
		#expect(unsetFooter == String(localized: "Swipe or touch and hold a folder to set it as your default quick-save folder."))

		let saved = state.toggleDefaultSaveFolder(folder(20, "Music"))
		#expect(saved == DefaultFavoriteFolder(id: 20, title: "Music"))
		#expect(state.isDefaultSaveFolder(20) && !state.isDefaultSaveFolder(10))

		let setFooter = try #require(page.tableView(table, titleForFooterInSection: 1))
		#expect(setFooter.contains("Music"))

		let swipe = try #require(page.tableView(table, trailingSwipeActionsConfigurationForRowAt: IndexPath(row: 1, section: 1)))
		#expect(swipe.actions.first?.title == String(localized: "Clear Default"))

		let cell = VideoActionSheetFolderCell(style: .default, reuseIdentifier: nil)
		cell.configure(folder(20, "Music"), meta: nil, selected: false, isDefaultSave: true)
		#expect(cell.accessibilityLabel?.contains(String(localized: "Quick Save")) == true)
		cell.configure(folder(10, "Tech"), meta: nil, selected: false, isDefaultSave: false)
		#expect(cell.accessibilityLabel?.contains(String(localized: "Quick Save")) == false)

		let cleared = state.toggleDefaultSaveFolder(folder(20, "Music"))
		#expect(cleared == nil)
		#expect(persisted == [DefaultFavoriteFolder(id: 20, title: "Music"), nil])
	}
}
