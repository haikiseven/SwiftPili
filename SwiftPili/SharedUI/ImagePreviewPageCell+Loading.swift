import Kingfisher
import ObjectiveC
import UIKit

private enum ImagePreviewFullRequestTokenStorage {
	@MainActor static var key: UInt8 = 0
}

extension ImagePreviewPageCell {
	fileprivate var fullRequestToken: UInt64 {
		get {
			(objc_getAssociatedObject(self, &ImagePreviewFullRequestTokenStorage.key) as? NSNumber)?.uint64Value ?? 0
		}
		set {
			objc_setAssociatedObject(
				self,
				&ImagePreviewFullRequestTokenStorage.key,
				NSNumber(value: newValue),
				.OBJC_ASSOCIATION_COPY_NONATOMIC
			)
		}
	}

	func cancelActiveLoads() {
		// Kingfisher can deliver a cached thumbnail or GIF after cancellation.
		originalDeferred = false
		loadGeneration &+= 1
		fullRequestToken &+= 1
		thumbTask?.cancel()
		thumbTask = nil
		fullTask?.cancel()
		fullTask = nil
		metadataTask?.cancel()
		metadataTask = nil
		imageView.kf.cancelDownloadTask()
	}

	func startLoading(url: URL, generation: UInt64) {
		let canonicalURL = ImagePreviewRasterPolicy.originalURL(for: url)
		if ImagePreviewRasterPolicy.isGIF(canonicalURL) {
			loadGIF(url: canonicalURL, generation: generation)
		} else {
			loadStill(url: canonicalURL, generation: generation)
		}
	}

	func upgradeResolutionForZoomIfNeeded() {
		if originalDeferred, let url = currentURL, scrollView.zoomScale > scrollView.minimumZoomScale + 0.02 {
			originalDeferred = false
			let edge = originalPixelSize.map { ImagePreviewRasterPolicy.zoomedDecodePixelEdge(originalPixelSize: $0) }
				?? lastRequestedPixelEdge
			requestFullStill(url: url, pixelEdge: edge, generation: loadGeneration)
			return
		}
		guard hasFullImage,
			  !hasUpgradedForZoom,
			  let url = currentURL,
			  !ImagePreviewRasterPolicy.isGIF(url),
			  let originalPixels = originalPixelSize else { return }
		let originalMaxEdge = max(originalPixels.width, originalPixels.height)
		guard lastDecodedPixelEdge > 0, lastDecodedPixelEdge < originalMaxEdge * 0.99 else { return }

		let baseMax = max(imageView.bounds.width, imageView.bounds.height)
		guard baseMax.isFinite, baseMax > 0 else { return }
		let displayedMaxEdgePx = baseMax * scrollView.zoomScale * effectiveDisplayScale
		guard displayedMaxEdgePx > lastDecodedPixelEdge * 1.1 else { return }

		let targetEdge = ImagePreviewRasterPolicy.zoomedDecodePixelEdge(originalPixelSize: originalPixels)
		guard targetEdge > lastDecodedPixelEdge * 1.05,
			  targetEdge > lastRequestedPixelEdge * 1.05 else { return }

		hasUpgradedForZoom = true
		requestFullStill(
			url: url,
			pixelEdge: targetEdge,
			generation: loadGeneration,
			isResolutionUpgrade: true
		)
	}

	static func validPixelSize(from size: CGSize?) -> CGSize? {
		guard let size, size.width.isFinite, size.height.isFinite,
			  size.width > 0, size.height > 0 else { return nil }
		return size
	}

	static func validPixelSize(from image: UIImage?) -> CGSize? {
		guard let image else { return nil }
		return ImagePreviewMetadata.pixelDimensions(of: image)
	}

	static func validAspect(from size: CGSize?) -> CGFloat? {
		guard let size = validPixelSize(from: size) else { return nil }
		let ratio = size.width / size.height
		return ratio.isFinite && ratio > 0 ? ratio : nil
	}

	static func validAspect(from image: UIImage?) -> CGFloat? {
		validAspect(from: validPixelSize(from: image))
	}
}

private extension ImagePreviewPageCell {
	func loadGIF(url: URL, generation: UInt64) {
		let options: KingfisherOptionsInfo = [.transition(.none)]
		fullTask = imageView.kf.setImage(with: url, placeholder: imageView.image, options: options) { [weak self] res in
			Task { @MainActor [weak self] in
				guard let self, self.loadGeneration == generation else { return }
				switch res {
				case .success(let value):
					self.hasFullImage = true
					self.spinner.stopAnimating()
					self.errorButton.isHidden = true
					self.imageView.alpha = 1
					if let gifPixels = Self.validPixelSize(from: value.image) {
						self.originalPixelSize = gifPixels
						self.lastDecodedPixelEdge = max(gifPixels.width, gifPixels.height)
						if let aspect = Self.validAspect(from: gifPixels) {
							self.targetMetadataAspect = aspect
							self.applyAspect(aspect, authoritative: true)
						}
					}
					self.updateZoomBoundsForCurrentMetrics()
				case .failure:
					self.fullFailed = true
					self.spinner.stopAnimating()
					if self.imageView.image == nil { self.errorButton.isHidden = false }
				}
			}
		}
	}

	func loadStill(url: URL, generation: UInt64) {
		let viewport = effectiveViewportSize
		let displayScale = effectiveDisplayScale
		let requestAspect = targetMetadataAspect ?? resolvedAspect
		let mode = ImagePreviewRasterPolicy.displayMode(url: url, aspect: requestAspect, viewport: viewport)
		let initialPixelEdge = ImagePreviewRasterPolicy.initialDecodePixelEdge(
			originalPixelSize: originalPixelSize,
			aspect: requestAspect,
			viewport: viewport,
			displayScale: displayScale,
			mode: mode
		)
		lastRequestedPixelEdge = initialPixelEdge

		let thumbURL = ImagePreviewRasterPolicy.thumbnailURL(
			for: url,
			viewportWidth: viewport.width,
			displayScale: displayScale
		)
		originalDeferred = thumbURL != url && mode == .fitted && viewport.width > 1
			&& PlayerViewModel.resolvedDownloadNetworkPath()?.constrained == true
		if originalDeferred {
			Task { @MainActor [weak self] in
				let hit = await KingfisherManager.shared.cache.imageCachedTypeAsync(forKey: url.cacheKey)
				guard let self, self.loadGeneration == generation, self.originalDeferred else { return }
				self.originalDeferred = !hit.cached
				self.loadStill(url: url, thumbnail: thumbURL, edge: initialPixelEdge, generation: generation)
			}
			return
		}
		loadStill(url: url, thumbnail: thumbURL, edge: initialPixelEdge, generation: generation)
	}

	private func loadStill(url: URL, thumbnail thumbURL: URL, edge initialPixelEdge: CGFloat, generation: UInt64) {
		let displayScale = effectiveDisplayScale
		if thumbURL != url, imageView.image == nil || originalDeferred {
			let thumbOpts = ImagePreviewRasterPolicy.stillOptions(
				pixelEdge: initialPixelEdge,
				displayScale: displayScale,
				cacheOriginal: false
			)
			thumbTask = KingfisherManager.shared.retrieveImage(with: thumbURL, options: thumbOpts) { [weak self] res in
				Task { @MainActor [weak self] in
					guard let self, self.loadGeneration == generation, !self.hasFullImage else { return }
					switch res {
					case .success(let value):
						if !self.hasAuthoritativeAspect, let aspect = Self.validAspect(from: value.image) {
							self.applyAspect(aspect, authoritative: false)
						}
						self.installInitialImage(value.image)
						if self.originalDeferred, self.currentDisplayMode == .reading {
							self.originalDeferred = false
							self.requestFullStill(url: url, pixelEdge: initialPixelEdge, generation: generation)
						}
					case .failure:
						if self.originalDeferred { self.fullFailed = true }
						self.thumbFailed = true
						self.updateFailureVisibility()
					}
				}
			}
		} else {
			thumbFailed = true
		}
		if !originalDeferred { requestFullStill(url: url, pixelEdge: initialPixelEdge, generation: generation) }
	}

	func requestFullStill(
		url: URL,
		pixelEdge: CGFloat,
		generation: UInt64,
		isResolutionUpgrade: Bool = false
	) {
		fullTask?.cancel()
		fullRequestToken &+= 1
		let token = fullRequestToken

		let displayScale = effectiveDisplayScale
		let options = ImagePreviewRasterPolicy.stillOptions(
			pixelEdge: pixelEdge,
			displayScale: displayScale,
			cacheOriginal: true
		)
		let parsed = KingfisherParsedOptionsInfo(options)
		lastRequestedPixelEdge = max(lastRequestedPixelEdge, pixelEdge)
		fullTask = KingfisherManager.shared.retrieveImage(with: url, options: options) { [weak self] res in
			Task { @MainActor [weak self] in
				guard let self, self.loadGeneration == generation, self.fullRequestToken == token else { return }
				switch res {
				case .success(let value):
					if isResolutionUpgrade {
						self.commitResolutionUpgrade(value, generation: generation)
						return
					}
					self.commitFullStillResult(value, options: parsed, url: url, generation: generation)
				case .failure:
					guard !isResolutionUpgrade else { return }
					self.fullFailed = true
					self.updateFailureVisibility()
				}
			}
		}
	}

	func commitFullStillResult(
		_ value: RetrieveImageResult, options: KingfisherParsedOptionsInfo, url: URL, generation: UInt64
	) {
		let wasEmpty = imageView.image == nil
		let oldFrame = imageView.frame
		let canAnimate = !wasEmpty && window != nil && !UIAccessibility.isReduceMotionEnabled
			&& scrollView.zoomScale <= 1.01
		hasFullImage = true
		spinner.stopAnimating()
		errorButton.isHidden = true
		if let decodedPixels = Self.validPixelSize(from: value.image) {
			lastDecodedPixelEdge = max(lastDecodedPixelEdge, max(decodedPixels.width, decodedPixels.height))
		}

		if let newAspect = Self.validAspect(from: value.image) ?? targetMetadataAspect {
			applyAspect(newAspect, authoritative: false)
		}
		updateZoomBoundsForCurrentMetrics()
		let newFrame = imageView.frame

		if wasEmpty {
			installInitialImage(value.image)
		} else {
			imageView.alpha = 1
			if canAnimate {
				UIView.transition(
					with: imageView,
					duration: 0.14,
					options: [.transitionCrossDissolve, .allowUserInteraction]
				) {
					self.imageView.image = value.image
				}
				let frameChanged = abs(oldFrame.width - newFrame.width) > 1
					|| abs(oldFrame.height - newFrame.height) > 1
				if frameChanged {
					imageView.frame = oldFrame
					UIView.animate(
						withDuration: 0.18,
						delay: 0,
						options: [.curveEaseOut, .allowUserInteraction]
					) {
						self.imageView.frame = newFrame
					}
				}
			} else {
				imageView.image = value.image
			}
		}
		resolveOriginalMetadata(result: value, options: options, url: url, generation: generation)
	}

	func commitResolutionUpgrade(_ value: RetrieveImageResult, generation: UInt64) {
		guard loadGeneration == generation else { return }
		if let decodedPixels = Self.validPixelSize(from: value.image) {
			let decodedMaxEdge = max(decodedPixels.width, decodedPixels.height)
			guard decodedMaxEdge >= lastDecodedPixelEdge else { return }
			lastDecodedPixelEdge = decodedMaxEdge
		}
		imageView.image = value.image
		imageView.alpha = 1
		upgradeResolutionForZoomIfNeeded()
	}

	func installInitialImage(_ image: UIImage) {
		spinner.stopAnimating()
		errorButton.isHidden = true
		imageView.image = image
		guard imageView.alpha < 0.99 else { return }
		if UIAccessibility.isReduceMotionEnabled {
			imageView.alpha = 1
		} else {
			UIView.animate(withDuration: 0.16, delay: 0, options: .curveEaseOut) {
				self.imageView.alpha = 1
			}
		}
	}

	func resolveOriginalMetadata(
		result: RetrieveImageResult, options: KingfisherParsedOptionsInfo, url: URL, generation: UInt64
	) {
		metadataTask?.cancel()
		metadataTask = Task { [weak self] in
			let originalSize = await ImagePreviewMetadata.originalSize(result: result, options: options)
			guard !Task.isCancelled, let self, self.loadGeneration == generation else { return }
			let resolvedPixels = Self.validPixelSize(from: originalSize)
				?? self.originalPixelSize
				?? Self.validPixelSize(from: result.image)
			guard let resolvedPixels, let aspect = Self.validAspect(from: resolvedPixels) else { return }

			self.originalPixelSize = resolvedPixels
			self.targetMetadataAspect = aspect
			self.applyAspect(aspect, authoritative: true)
			self.updateZoomBoundsForCurrentMetrics()

			let viewport = self.effectiveViewportSize
			let mode = ImagePreviewRasterPolicy.displayMode(url: url, aspect: aspect, viewport: viewport)
			let desiredInitialEdge = ImagePreviewRasterPolicy.initialDecodePixelEdge(
				originalPixelSize: resolvedPixels,
				aspect: aspect,
				viewport: viewport,
				displayScale: self.effectiveDisplayScale,
				mode: mode
			)
			let originalMaxEdge = max(resolvedPixels.width, resolvedPixels.height)
			let decodedMaxEdge = max(
				self.lastDecodedPixelEdge,
				Self.validPixelSize(from: result.image).map { max($0.width, $0.height) } ?? 0
			)
			if desiredInitialEdge > decodedMaxEdge * 1.05,
			   desiredInitialEdge > self.lastRequestedPixelEdge * 1.05,
			   decodedMaxEdge < originalMaxEdge * 0.99 {
				self.requestFullStill(
					url: url,
					pixelEdge: desiredInitialEdge,
					generation: generation,
					isResolutionUpgrade: true
				)
			} else {
				self.upgradeResolutionForZoomIfNeeded()
			}
		}
	}

	func updateFailureVisibility() {
		if fullFailed, thumbFailed, imageView.image == nil {
			spinner.stopAnimating()
			errorButton.isHidden = false
		}
	}

	func applyAspect(_ aspect: CGFloat, authoritative: Bool) {
		if authoritative { hasAuthoritativeAspect = true }
		let changed = resolvedAspect.map { abs($0 / aspect - 1) > 0.008 } ?? true
		resolvedAspect = aspect
		guard changed else { return }
		let preserveUserPose = scrollView.zoomScale > scrollView.minimumZoomScale + 0.02
			|| scrollView.contentOffset.y > 4
		layoutImageContent(resetZoom: !preserveUserPose)
	}
}
