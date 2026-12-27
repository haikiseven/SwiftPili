import Foundation
import SwiftPiliFoundation

public enum LiveQualityDescription {
	public static func fallbackText(for qn: Int) -> String? {
		switch qn {
		case 10000: String(localized: "Original")
		case 400: String(localized: "Blu-ray")
		case 250: String(localized: "Ultra HD")
		case 150: String(localized: "HD")
		case 80: String(localized: "SD")
		default: nil
		}
	}

	public static func text(for qn: Int, advertised: [(qn: Int, desc: String)]) -> String {
		if let match = advertised.first(where: { $0.qn == qn && !$0.desc.isEmpty }) {
			return match.desc
		}
		return fallbackText(for: qn) ?? "\(qn)"
	}

	/// Quality descriptions can be repeated across codecs or missing for an accepted level.
	public static func options(
		accepted: [Int], advertised: [LivePlayInfo.PlayurlInfo.Playurl.QnDesc]
	) -> [(qn: Int, desc: String)] {
		let acceptedIDs = Set(accepted.filter { $0 > 0 })
		var labels: [Int: String] = [:]
		var orderedIDs: [Int] = []
		for item in advertised where item.qn > 0 && (acceptedIDs.isEmpty || acceptedIDs.contains(item.qn)) {
			if labels[item.qn] == nil { orderedIDs.append(item.qn) }
			if labels[item.qn]?.isEmpty != false { labels[item.qn] = item.desc }
		}
		for id in accepted where id > 0 && labels[id] == nil {
			orderedIDs.append(id)
			labels[id] = ""
		}
		return orderedIDs.map { id in
			let label = labels[id] ?? ""
			return (id, label.isEmpty ? fallbackText(for: id) ?? "\(id)" : label)
		}
	}
}
