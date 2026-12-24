import UIKit
import os

/// The frame shown on a newly attached render surface until the renderer proves fresh frames there.
/// Moving the display layer into another container leaves it blank for a moment, which is what made
/// fullscreen, mini player and inline handoffs flash black.
@MainActor
final class PlayerSurfaceStill {
	private var pendingImage: UIImage?
	private var pendingLease: PlayerSurfaceLease?
	private weak var attachment: (any PlayerRenderAttachment)?
	private(set) var renderGeneration: Int?
	private var presentationTrace: OSSignpostID?
	private var expiry: Task<Void, Never>?

	var isMounted: Bool { attachment != nil }
	var hasPendingStill: Bool { pendingImage != nil }

	/// Captured while the outgoing surface still shows the video; shown once `lease` registers its attachment.
	func prepare(_ image: UIImage?, for lease: PlayerSurfaceLease) {
		retire(animated: false)
		pendingImage = image
		pendingLease = image == nil ? nil : lease
	}

	func mount(on attachment: any PlayerRenderAttachment, lease: PlayerSurfaceLease, renderGeneration: Int,
			   contentMode: UIView.ContentMode, timeout: Duration) {
		guard let image = pendingImage, pendingLease == lease else { return }
		pendingImage = nil
		pendingLease = nil
		self.attachment = attachment
		self.renderGeneration = renderGeneration
		presentationTrace = FeedPerformanceSignposts.start("SurfaceStill", stage: .playerHandoff)
		attachment.installSurfaceStill(image, contentMode: contentMode)
		expiry = Task { @MainActor [weak self, weak attachment] in
			try? await Task.sleep(for: timeout)
			guard !Task.isCancelled, let self, let attachment, self.attachment === attachment else { return }
			self.retire(animated: true)
		}
	}

	func consumeProof(renderGeneration: Int) {
		guard attachment != nil, self.renderGeneration == renderGeneration else { return }
		retire(animated: true)
	}

	func detach(from attachment: any PlayerRenderAttachment) {
		guard self.attachment === attachment else { return }
		retire(animated: false)
	}

	/// Seeks and new media make the captured frame wrong, mounted or not.
	func reset() {
		retire(animated: false)
		pendingImage = nil
		pendingLease = nil
	}

	private func retire(animated: Bool) {
		FeedPerformanceSignposts.finish("SurfaceStill", presentationTrace, stage: .playerHandoff)
		presentationTrace = nil
		expiry?.cancel()
		expiry = nil
		attachment?.removeSurfaceStill(animated: animated)
		attachment = nil
		renderGeneration = nil
	}
}

extension PlayerRenderAttachment {
	func installSurfaceStill(_ image: UIImage, contentMode: UIView.ContentMode) {}
	func removeSurfaceStill(animated: Bool) {}
}
