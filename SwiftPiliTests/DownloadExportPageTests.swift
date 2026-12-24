import Foundation
import Testing
import UIKit
import UniformTypeIdentifiers
@testable import SwiftPili

@MainActor
struct DownloadExportPageTests {
	private let h264 = ExportRecipe(codec: .h264, resolution: .hd720, color: .sdr)
	private let hdr = ExportRecipe(codec: .hevc, resolution: .uhd4K, color: .sourceHDR)
	private let hevc = ExportRecipe(codec: .hevc, resolution: .hd1080, color: .sdr)

	private func inventory(_ recipes: [ExportRecipe], original: Bool = false, audio: Bool = true) -> ExportMediaInventory {
		ExportMediaInventory(
			width: 3840, height: 2160, duration: 30, videoCodec: "HEVC", audioCodec: audio ? "AAC" : nil,
			hdr: true, dolbyVisionProfile: 8, recipes: recipes, canRemuxOriginal: original, estimatedOutputBytes: nil
		)
	}

	@Test func unpreparedFormCannotStart() {
		let form = DownloadExportPageState(filename: "Track")
		#expect(form.options == nil)
		#expect(form.modes.isEmpty)
	}

	@Test func originalAndAudioOnlyIgnoreTranscodeMute() throws {
		var form = DownloadExportPageState(filename: "Edited.mov")
		form.prepare(inventory([hdr], original: true))
		#expect(form.modes == [.original, .transcode, .audioOnly])
		#expect(form.mode == .original)
		form.mode = .transcode
		form.includeAudio = false
		#expect(form.options?.includeAudio == false)
		form.mode = .original
		#expect(form.options?.includeAudio == true)
		form.mode = .audioOnly
		let options = try #require(form.options)
		#expect(options.sanitizedFilename == "Edited.m4a")
		#expect(options.includeAudio)
		form.filename = "   \n"
		#expect(form.options == nil)
	}

	@Test func codecAndColorReconcileOnlyToAvailableRecipes() {
		var form = DownloadExportPageState(filename: "Video")
		form.prepare(inventory([hdr, hevc, h264, h264], audio: false))
		#expect(form.modes == [.transcode])
		#expect(form.codecs == [.h264, .hevc])
		#expect(form.colors == [.sdr, .sourceHDR])
		#expect(form.resolutions == [.uhd4K])
		#expect(form.options?.includeAudio == false)
		form.codec = .h264
		#expect(form.options == nil)
		form.reconcileRecipe()
		#expect(form.colors == [.sdr])
		#expect(form.resolution == .hd720)
		form.codec = .hevc
		form.reconcileRecipe()
		#expect(form.resolution == .hd1080)
		form.color = .sourceHDR
		form.reconcileRecipe()
		#expect(form.options?.resolution == .uhd4K)
		form.mode = .audioOnly
		#expect(form.options == nil)
	}

	@Test func noVideoRecipeAllowsOnlySupportedModes() {
		var form = DownloadExportPageState(filename: "Track")
		form.prepare(inventory([]))
		#expect(form.modes == [.audioOnly])
		#expect(form.options?.mode == .audioOnly)
		form.prepare(inventory([], original: true, audio: false))
		#expect(form.modes == [.original])
		#expect(form.options?.includeAudio == false)
		form.prepare(inventory([], audio: false))
		#expect(form.modes.isEmpty)
		#expect(form.options == nil)
	}

	@Test func progressAndCancellationErrorsAreFiltered() {
		var job = ExportJobView(id: UUID(), title: "Clip", state: .exporting)
		for value in [Double.nan, .infinity, -.infinity] {
			job.progress = value
			#expect(DownloadExportJobStatus(job: job, active: true).progress == nil)
		}
		job.progress = -1
		#expect(DownloadExportJobStatus(job: job, active: true).progress == 0)
		job.progress = 1.5
		#expect(DownloadExportJobStatus(job: job, active: true).progress == 1)
		job.state = .cancelled
		job.error = ExportFailure.cancelled.errorDescription
		let cancelled = DownloadExportJobStatus(job: job, active: false)
		#expect(cancelled.progress == nil)
		#expect(cancelled.error == nil)
		job.error = "Other failure"
		#expect(DownloadExportJobStatus(job: job, active: false).error == job.error)
	}

	@Test func filePickerSettlesOnlyOnceForPickAndCancellation() {
		let file = URL(fileURLWithPath: "/tmp/offline.mp4")
		let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.movie])
		var results: [URL?] = []
		let picked = DownloadExportFilePicker(fileURL: file) { results.append($0) }.makeCoordinator()
		picked.documentPicker(picker, didPickDocumentsAt: [file])
		picked.documentPickerWasCancelled(picker)
		let cancelled = DownloadExportFilePicker(fileURL: file) { results.append($0) }.makeCoordinator()
		cancelled.documentPickerWasCancelled(picker)
		cancelled.documentPicker(picker, didPickDocumentsAt: [file])
		#expect(results == [file, nil])
	}

	@Test func failedJobRetriesExactSubmissionAndRejectsStaleActions() async throws {
		let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let video = root.appendingPathComponent("video.m4s")
		try Data([1]).write(to: video)
		let source = DownloadExportSource(downloadID: "local", title: "Sample", videoURL: video, audioURL: nil)
		let info = inventory([h264], audio: false)
		let backend = RetryBackend(inventory: info)
		let exports = DownloadExportCoordinator(rootDirectory: root.appendingPathComponent("exports"), photoSaver: { _ in })
		exports.configure(native: backend)
		let session = DownloadExportPageSession(exports: exports)
		var form = DownloadExportPageState(filename: "Custom title")
		form.prepare(try await exports.prepare(source: source))
		let options = try #require(form.options)
		try await session.start(source: source, options: options)
		try await waitForIdle(exports)
		let failed = try #require(exports.activeJob)
		#expect(failed.state == .failed)
		#expect(session.canRetry(failed.id))
		try await session.retry(UUID())
		#expect(exports.activeJob == failed)
		try await session.retry(failed.id)
		try await waitForIdle(exports)
		#expect(!session.canRetry(failed.id))
		#expect(await backend.submissions == [options, options])
		let artifact = try #require(exports.artifacts.first)
		#expect(artifact.filename == "Custom title.mp4")
		let page = DownloadExportPageProgress(session: session) { _ in Issue.record("Unexpected save") }
		page.render(.current(exports))
		let save = try #require(buttons(in: page.view).first { $0.menu != nil })
		#expect(save.menu?.children.count == 3)
		let size = page.view.systemLayoutSizeFitting(CGSize(width: 320, height: 0),
			withHorizontalFittingPriority: .required, verticalFittingPriority: .fittingSizeLevel)
		#expect(size.height > 36)
		exports.completeExternalSave(id: artifact.id)
		#expect(exports.artifacts.isEmpty)
	}

	@Test func exportProgressOnlyInvalidatesStructureWhenThePresentationChanges() {
		var job = ExportJobView(id: UUID(), title: "Clip", state: .exporting, progress: 0.12)
		func snapshot() -> DownloadExportPageProgress.Snapshot {
			.init(status: .init(job: job, active: true), artifacts: [], savingID: nil)
		}
		let first = snapshot()
		job.progress = 0.71
		#expect(snapshot() != first)
		#expect(snapshot().structure == first.structure)
		job.progress = nil
		#expect(snapshot().structure != first.structure)
		job.state = .stopping
		#expect(snapshot().structure != first.structure)
	}

	@Test func audioMenuAndProgressUpdatesPreserveSaveControl() throws {
		let artifact = ExportArtifact(id: UUID(), title: "Music", filename: "Track.M4A",
			fileURL: URL(fileURLWithPath: "/tmp/Track.M4A"), fileSizeBytes: 120)
		let page = DownloadExportPageProgress(session: .init(exports: .init())) { _ in Issue.record("Unexpected save") }
		var job = ExportJobView(id: UUID(), title: "Clip", state: .exporting, progress: 0.1)
		page.render(.init(status: .init(job: job, active: true), artifacts: [artifact], savingID: nil))
		let save = try #require(buttons(in: page.view).first { $0.menu != nil })
		let titles = save.menu?.children.map(\.title)
		#expect(titles == [String(localized: "Save to Files"), String(localized: "Share…")])
		job.progress = 0.9
		page.render(.init(status: .init(job: job, active: true), artifacts: [artifact], savingID: nil))
		#expect(buttons(in: page.view).contains { $0 === save })
		page.render(.init(status: nil, artifacts: [artifact], savingID: artifact.id))
		#expect(buttons(in: page.view).first { $0.menu != nil }?.isEnabled == false)
	}

	@Test func cancelButtonStopsJobAndReleasesSource() async throws {
		let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
		try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
		defer { try? FileManager.default.removeItem(at: root) }
		let video = root.appendingPathComponent("video.m4s")
		try Data([1]).write(to: video)
		let source = DownloadExportSource(downloadID: "cancel", title: "Sample", videoURL: video, audioURL: nil)
		let info = inventory([h264], audio: false)
		let exports = DownloadExportCoordinator(rootDirectory: root.appendingPathComponent("exports"))
		exports.configure(native: RetryBackend(inventory: info, waitForCancel: true))
		let session = DownloadExportPageSession(exports: exports)
		var form = DownloadExportPageState(filename: "Clip")
		form.prepare(info)
		let options = try #require(form.options)
		try await session.start(source: source, options: options)
		defer { exports.cancel() }
		let page = DownloadExportPageProgress(session: session) { _ in Issue.record("Unexpected save") }
		page.render(.current(exports))
		let cancel = try #require(buttons(in: page.view).first { $0.accessibilityLabel == String(localized: "Cancel") })
		cancel.sendActions(for: .primaryActionTriggered)
		#expect(exports.activeJob?.state == .stopping)
		page.render(.current(exports))
		#expect(buttons(in: page.view).first?.isEnabled == false)
		try await waitForIdle(exports)
		#expect(!exports.sourceIsLocked(downloadID: source.downloadID))
		#expect(exports.activeJob == nil)
		#expect(exports.artifacts.isEmpty)
	}

	private func buttons(in view: UIView) -> [UIButton] {
		if let button = view as? UIButton { return [button] }
		return view.subviews.flatMap { buttons(in: $0) }
	}

	private func waitForIdle(_ exports: DownloadExportCoordinator) async throws {
		let deadline = ContinuousClock.now + .seconds(5)
		while exports.hasActiveOperation && ContinuousClock.now < deadline {
			try await Task.sleep(for: .milliseconds(10))
		}
		try #require(!exports.hasActiveOperation)
	}
}

private actor RetryBackend: DownloadExportNativeBackend {
	let inventory: ExportMediaInventory
	let waitForCancel: Bool
	private(set) var submissions: [ExportOptions] = []

	init(inventory: ExportMediaInventory, waitForCancel: Bool = false) {
		self.inventory = inventory
		self.waitForCancel = waitForCancel
	}

	func probe(source: DownloadExportSource, cancellation: ExportCancellation) async throws -> ExportMediaInventory {
		if waitForCancel {
			await withCheckedContinuation { continuation in
				cancellation.install { continuation.resume() }
			}
			throw ExportFailure.cancelled
		}
		return inventory
	}

	func execute(
		request: ExportNativeRequest, cancellation: ExportCancellation, progress: @escaping @Sendable (Double) -> Void
	) async throws -> ExportNativeResult {
		submissions.append(request.options)
		if submissions.count == 1 { throw ExportFailure.native("Offline failure") }
		try Data([2]).write(to: request.output)
		return ExportNativeResult(validated: true)
	}
}
