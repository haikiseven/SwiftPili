import CoreGraphics
import Foundation

public enum BiliAspectRatioURIParser {
	public static func parseAspectRatio(from uri: String?) -> CGFloat? {
		guard let trimmed = uri?.trimmingCharacters(in: .whitespacesAndNewlines),
			  !trimmed.isEmpty else {
			return nil
		}

		if let components = URLComponents(string: trimmed),
		   let items = components.queryItems,
		   !items.isEmpty {
			let width = items.first(where: { $0.name == "player_width" })?.value.flatMap(Double.init)
			let height = items.first(where: { $0.name == "player_height" })?.value.flatMap(Double.init)
			if let width, let height, width.isFinite, height.isFinite, width > 0, height > 0 {
				let rotate = items.first(where: { $0.name == "player_rotate" })?.value == "1"
				let effectiveWidth = rotate ? height : width
				let effectiveHeight = rotate ? width : height
				let ratio = effectiveWidth / effectiveHeight
				if ratio.isFinite, ratio >= 0.2, ratio <= 4.0 {
					return CGFloat(ratio)
				}
			}
		}

		if trimmed.lowercased().hasPrefix("bilibili://story") {
			return 9.0 / 16.0
		}
		return nil
	}
}
