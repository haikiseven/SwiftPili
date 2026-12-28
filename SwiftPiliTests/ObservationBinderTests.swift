import Observation
import Testing
@testable import SwiftPili

@MainActor
@Suite("ObservationBinder")
struct ObservationBinderTests {
	@Observable
	final class Model {
		var tracked = 0
		var applyOnly = 0
		var a = 0
		var b = 0
		var c = 0
		var d = 0
		var e = 0
	}

	private func settle() async {
		for _ in 0..<4 {
			await Task.yield()
		}
	}

	@Test func appearanceCoalescesSeparateUpdatesAndSkipsUnchangedPages() async {
		let model = Model()
		let binder = ObservationBinder<Int>()
		var reads = 0
		var applied: [Int] = []
		binder.start(derive: {
			reads += 1
			return model.tracked
		}, apply: { value, _ in applied.append(value) })
		binder.defersChanges = true
		binder.defersChanges = false
		#expect(reads == 1)
		binder.defersChanges = true
		model.tracked = 1
		await settle()
		model.tracked = 2
		await settle()
		#expect(reads == 1 && applied == [0])
		binder.defersChanges = false
		await settle()
		#expect(reads == 2 && applied == [0, 2])

		binder.defersChanges = true
		model.tracked = 3
		await settle()
		binder.suspend()
		binder.defersChanges = false
		#expect(applied == [0, 2])
		model.tracked = 4
		binder.resume()
		#expect(applied == [0, 2, 4])
		binder.defersChanges = true
		model.tracked = 5
		await settle()
		binder.stop()
		#expect(applied == [0, 2, 4] && !binder.defersChanges)
	}

	@Test func unchangedSeekMuteDoesNotInvalidatePlayerHUD() async {
		let player = PlayerViewModel.shared
		let initial = player.muteAuthority
		let binder = ObservationBinder<Void>()
		var updates = 0
		defer {
			binder.stop()
			player.muteAuthority = initial
			player.reassertMuteOnActiveBackend()
		}
		player.releaseAllMute()
		binder.start(derive: { _ = player.muteAuthority.holds(.userMute) }, apply: { _, _ in updates += 1 })
		for _ in 0..<3 {
			player.setMute(.seekTravel, false)
			await settle()
		}
		#expect(updates == 1)
		player.setMute(.userMute, true)
		for _ in 0..<30 where updates == 1 { await Task.yield() }
		#expect(updates == 2)
		player.setMute(.seekTravel, true)
		player.setMute(.userMute, false)
		#expect(player.muteAuthority.holds(.seekTravel) && player.muteAuthority.isMuted)
		player.setMute(.seekTravel, false)
		#expect(!player.muteAuthority.isMuted)
	}

	@Test("derive runs inside tracking and apply runs outside tracking")
	func deriveRunsInsideTrackingAndApplyRunsOutsideTracking() async {
		let model = Model()
		let binder = ObservationBinder<Int>()
		var applied: [Int] = []

		binder.start(derive: {
			model.tracked
		}, apply: { value, _ in
			_ = model.applyOnly
			applied.append(value)
		})

		#expect(applied == [0])

		model.applyOnly = 42
		await settle()
		#expect(applied == [0])

		model.tracked = 1
		await settle()
		#expect(applied == [0, 1])
	}

	@Test("equatable snapshot skips redundant apply")
	func equatableSnapshotSkipsRedundantApply() async {
		let model = Model()
		let binder = ObservationBinder<Bool>()
		var applied: [Bool] = []

		binder.start(derive: {
			model.tracked.isMultiple(of: 2)
		}, apply: { isEven, _ in
			applied.append(isEven)
		})

		#expect(applied == [true])

		// 0 -> 2 keeps isEven == true, so apply must be skipped.
		model.tracked = 2
		await settle()
		#expect(applied == [true])

		// 2 -> 3 changes isEven to false, so apply runs once.
		model.tracked = 3
		await settle()
		#expect(applied == [true, false])
	}

	@Test("synchronous mutations coalesce into a single refresh")
	func synchronousMutationsCoalesceIntoSingleRefresh() async {
		let model = Model()
		let binder = ObservationBinder<Int>()
		var applied: [Int] = []

		binder.start(derive: {
			model.a + model.b + model.c + model.d + model.e
		}, apply: { sum, _ in
			applied.append(sum)
		})

		#expect(applied == [0])

		model.a = 1
		model.b = 2
		model.c = 3
		model.d = 4
		model.e = 5
		await settle()

		#expect(applied == [0, 15])
	}

	@Test("suspend pauses tracking and resume reconciles")
	func suspendPausesTrackingAndResumeReconciles() async {
		let model = Model()
		let binder = ObservationBinder<Int>()
		var applied: [Int] = []

		binder.start(derive: {
			model.tracked
		}, apply: { value, _ in
			applied.append(value)
		})

		#expect(applied == [0])

		binder.suspend()
		#expect(!binder.isObserving)

		model.tracked = 10
		model.tracked = 20
		await settle()
		#expect(applied == [0])

		binder.resume()
		#expect(binder.isObserving)
		#expect(applied == [0, 20])
	}

	@Test("stop cancels pending and future updates")
	func stopCancelsPendingAndFutureUpdates() async {
		let model = Model()
		let binder = ObservationBinder<Int>()
		var applied: [Int] = []

		binder.start(derive: {
			model.tracked
		}, apply: { value, _ in
			applied.append(value)
		})

		#expect(applied == [0])

		model.tracked = 1
		binder.stop()
		#expect(!binder.isObserving)

		await settle()
		#expect(applied == [0])

		model.tracked = 2
		await settle()
		#expect(applied == [0])
	}
}
