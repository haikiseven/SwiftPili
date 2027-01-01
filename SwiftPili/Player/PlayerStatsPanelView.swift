import UIKit

struct PlayerStatsGroup: Equatable {
	struct Row: Equatable {
		let label: String
		let value: String
		let truncatesMiddle: Bool

		init(label: String, value: String, truncatesMiddle: Bool = false) {
			self.label = label
			self.value = value
			self.truncatesMiddle = truncatesMiddle
		}
	}

	let title: String
	var secondary = false
	private(set) var rows: [Row] = []

	mutating func add(_ label: String, _ value: String, truncatesMiddle: Bool = false) {
		rows.append(Row(label: label, value: value, truncatesMiddle: truncatesMiddle))
	}
}

final class PlayerStatsPanelView: UIScrollView {
	private static let twoColumnMinWidth: CGFloat = 300

	private struct Line {
		let name: UILabel?
		let text: UILabel
		let groupIndex: Int
		let isGroupHeader: Bool
		let isContinuation: Bool
		let truncatesMiddle: Bool
	}

	private struct GroupInfo {
		let weight: Int
	}

	private struct AppliedLayout: Equatable {
		let width: CGFloat
		let height: CGFloat
		let revision: UInt64
		let rtl: Bool
	}

	private var labels: [UILabel] = []
	private var lines: [Line] = []
	private var groupInfos: [GroupInfo] = []
	private var groups: [PlayerStatsGroup] = []
	private var compact = false
	private var layoutRevision: UInt64 = 0
	private var appliedLayout: AppliedLayout?
	private var inset: CGFloat { compact ? 6 : 8 }

	private(set) var isScrollable = false
	private(set) var columnCount = 1

	override init(frame: CGRect) {
		super.init(frame: frame)
		backgroundColor = UIColor.black.withAlphaComponent(0.72)
		layer.cornerRadius = AppRadius.thumbnail
		layer.cornerCurve = .continuous
		clipsToBounds = true
		contentInsetAdjustmentBehavior = .never
		showsHorizontalScrollIndicator = false
		showsVerticalScrollIndicator = false
		indicatorStyle = .white
		alwaysBounceVertical = false
		isScrollEnabled = false
		isUserInteractionEnabled = false
	}

	@available(*, unavailable)
	required init?(coder: NSCoder) { fatalError() }

	func configure(groups: [PlayerStatsGroup], compact: Bool) {
		guard groups != self.groups || compact != self.compact else { return }
		self.groups = groups
		self.compact = compact
		layoutRevision &+= 1
		appliedLayout = nil
		lines.removeAll(keepingCapacity: true)
		groupInfos.removeAll(keepingCapacity: true)

		let font = UIFont.monospacedSystemFont(ofSize: compact ? 8 : 10, weight: .regular)
		var index = 0
		func label(
			_ text: String,
			alpha: CGFloat,
			singleLine: Bool = false,
			lineBreakMode: NSLineBreakMode? = nil,
			shrinkToFit: Bool = false
		) -> UILabel {
			if index == labels.count {
				let label = UILabel()
				addSubview(label)
				labels.append(label)
			}
			let label = labels[index]
			index += 1
			label.font = font
			label.textColor = UIColor.white.withAlphaComponent(alpha)
			label.numberOfLines = singleLine ? 1 : 0
			label.adjustsFontSizeToFitWidth = shrinkToFit
			label.minimumScaleFactor = shrinkToFit ? 0.85 : 1.0
			label.lineBreakMode = lineBreakMode ?? (singleLine ? .byTruncatingTail : .byWordWrapping)
			label.text = text
			label.isAccessibilityElement = !singleLine || lineBreakMode == .byTruncatingMiddle
			label.accessibilityLabel = text
			label.accessibilityValue = nil
			label.accessibilityTraits = .staticText
			return label
		}

		for group in groups where !group.rows.isEmpty {
			let groupIndex = groupInfos.count
			let title = label(group.title, alpha: 0.5)
			title.font = .monospacedSystemFont(ofSize: font.pointSize, weight: .semibold)
			title.accessibilityTraits.insert(.header)
			lines.append(Line(
				name: nil,
				text: title,
				groupIndex: groupIndex,
				isGroupHeader: true,
				isContinuation: false,
				truncatesMiddle: false
			))

			var weight = 1
			for row in group.rows {
				if row.truncatesMiddle, row.value.contains("\n") {
					let entries = row.value
						.split(separator: "\n", omittingEmptySubsequences: true)
						.map(String.init)
					if let firstEntry = entries.first {
						let name = label(row.label, alpha: 0.6, singleLine: true, shrinkToFit: true)
						name.isAccessibilityElement = false
						let value = label(firstEntry, alpha: 1, singleLine: true, lineBreakMode: .byTruncatingMiddle)
						value.isAccessibilityElement = true
						value.accessibilityLabel = row.label
						value.accessibilityValue = row.value.replacingOccurrences(of: "\n", with: ", ")
						lines.append(Line(
							name: name,
							text: value,
							groupIndex: groupIndex,
							isGroupHeader: false,
							isContinuation: false,
							truncatesMiddle: true
						))
						weight += 1
						for continuation in entries.dropFirst() {
							let extra = label(continuation, alpha: 1, singleLine: true, lineBreakMode: .byTruncatingMiddle)
							extra.isAccessibilityElement = false
							lines.append(Line(
								name: nil,
								text: extra,
								groupIndex: groupIndex,
								isGroupHeader: false,
								isContinuation: true,
								truncatesMiddle: true
							))
							weight += 1
						}
						continue
					}
				}

				let name = label(row.label, alpha: 0.6, singleLine: true, shrinkToFit: true)
				name.isAccessibilityElement = false
				let value = label(
					row.value,
					alpha: 1,
					singleLine: row.truncatesMiddle,
					lineBreakMode: row.truncatesMiddle ? .byTruncatingMiddle : .byWordWrapping
				)
				value.isAccessibilityElement = true
				value.accessibilityLabel = row.label
				value.accessibilityValue = row.value.replacingOccurrences(of: "\n", with: ", ")
				lines.append(Line(
					name: name,
					text: value,
					groupIndex: groupIndex,
					isGroupHeader: false,
					isContinuation: false,
					truncatesMiddle: row.truncatesMiddle
				))
				let explicitLines = row.value.reduce(1) { $0 + ($1 == "\n" ? 1 : 0) }
				weight += explicitLines
			}
			groupInfos.append(GroupInfo(weight: weight))
		}
		while labels.count > index { labels.removeLast().removeFromSuperview() }
		invalidateIntrinsicContentSize()
		setNeedsLayout()
	}

	override func sizeThatFits(_ size: CGSize) -> CGSize {
		let maxHeight = size.height.isFinite && size.height > 0 ? size.height : CGFloat.greatestFiniteMagnitude
		let result = computeLayout(width: size.width, maxHeight: maxHeight, apply: false)
		let clampedHeight = maxHeight.isFinite ? min(result.contentSize.height, maxHeight) : result.contentSize.height
		return CGSize(width: result.contentSize.width, height: clampedHeight)
	}

	override var intrinsicContentSize: CGSize {
		computeLayout(width: .greatestFiniteMagnitude, maxHeight: .greatestFiniteMagnitude, apply: false).contentSize
	}

	override func layoutSubviews() {
		super.layoutSubviews()
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		let target = AppliedLayout(
			width: bounds.width,
			height: bounds.height,
			revision: layoutRevision,
			rtl: rtl
		)
		// Skip relayout when only `bounds.origin` changes during scrolling.
		guard appliedLayout != target else { return }
		appliedLayout = target

		let result = computeLayout(width: bounds.width, maxHeight: bounds.height, apply: true)
		columnCount = result.columns
		let nextContentSize = CGSize(width: bounds.width, height: result.contentSize.height)
		if abs(contentSize.width - nextContentSize.width) > 0.5
			|| abs(contentSize.height - nextContentSize.height) > 0.5 {
			contentSize = nextContentSize
		}
		let shouldScroll = bounds.height > 0 && result.contentSize.height > bounds.height + 0.5
		let becameScrollable = shouldScroll && !isScrollable
		isScrollable = shouldScroll
		isScrollEnabled = shouldScroll
		isUserInteractionEnabled = shouldScroll
		showsVerticalScrollIndicator = shouldScroll
		if shouldScroll {
			let maxOffsetY = max(0, result.contentSize.height - bounds.height)
			if contentOffset.y > maxOffsetY {
				contentOffset.y = maxOffsetY
			}
			if becameScrollable, window != nil {
				flashScrollIndicators()
			}
		} else if contentOffset != .zero {
			contentOffset = .zero
		}
	}

	private struct LayoutResult {
		let contentSize: CGSize
		let columns: Int
	}

	private func computeLayout(width: CGFloat, maxHeight: CGFloat, apply: Bool) -> LayoutResult {
		guard !lines.isEmpty, width > 0 else {
			return LayoutResult(contentSize: .zero, columns: 1)
		}

		let canUseTwoColumns = groupInfos.count >= 2 && (compact || width >= Self.twoColumnMinWidth)
		let useTwoColumns: Bool
		if compact {
			useTwoColumns = canUseTwoColumns
		} else if canUseTwoColumns, maxHeight.isFinite {
			let single = measure(width: width, columnAssignment: Array(repeating: 0, count: groupInfos.count), twoColumns: false, apply: false)
			useTwoColumns = single.height > maxHeight + 0.5
		} else {
			useTwoColumns = false
		}

		let assignment = useTwoColumns
			? balancedTwoColumnAssignment(for: groupInfos)
			: Array(repeating: 0, count: groupInfos.count)
		let size = measure(width: width, columnAssignment: assignment, twoColumns: useTwoColumns, apply: apply)
		return LayoutResult(contentSize: size, columns: useTwoColumns ? 2 : 1)
	}

	/// Assigns groups to two columns minimizing the taller column height while pinning group 0
	/// to column 0 and breaking ties in favor of contiguous prefix splits.
	private func balancedTwoColumnAssignment(for groups: [GroupInfo]) -> [Int] {
		let count = groups.count
		guard count >= 2 else { return Array(repeating: 0, count: count) }

		// Account for inter-group vertical gap (~1 extra line equivalent per additional group).
		let weights = groups.map { $0.weight + 1 }
		if count <= 8 {
			var bestMask = 1
			var bestMax = Int.max
			var bestContiguous = false
			let limit = 1 << count
			for mask in 1..<(limit - 1) where (mask & 1) == 1 {
				var col0 = 0
				var col1 = 0
				for i in 0..<count {
					if (mask & (1 << i)) != 0 { col0 += weights[i] } else { col1 += weights[i] }
				}
				let taller = max(col0, col1)
				let contiguous = ((mask + 1) & mask) == 0
				if taller < bestMax || (taller == bestMax && contiguous && !bestContiguous) {
					bestMax = taller
					bestMask = mask
					bestContiguous = contiguous
				}
			}
			return (0..<count).map { (bestMask & (1 << $0)) != 0 ? 0 : 1 }
		}

		var assignment = Array(repeating: 0, count: count)
		var totals = [0, 0]
		for i in 0..<count {
			let col = i == 0 ? 0 : (totals[0] <= totals[1] ? 0 : 1)
			assignment[i] = col
			totals[col] += weights[i]
		}
		if totals[1] == 0 { assignment[count - 1] = 1 }
		return assignment
	}

	private func measure(
		width: CGFloat,
		columnAssignment: [Int],
		twoColumns: Bool,
		apply: Bool
	) -> CGSize {
		let padding = min(inset, width / 2)
		let inner = max(0, width - 2 * padding)
		let gap = twoColumns ? min(10, inner / 5) : 0
		let available = max(0, inner - gap)

		var naturalLabelWidths: [CGFloat] = [0, 0]
		var naturalValueWidths: [CGFloat] = [0, 0]
		for line in lines {
			let column = columnAssignment[line.groupIndex]
			if let name = line.name {
				naturalLabelWidths[column] = max(naturalLabelWidths[column], ceil(name.intrinsicContentSize.width))
			}
			if !line.isGroupHeader {
				naturalValueWidths[column] = max(naturalValueWidths[column], ceil(line.text.intrinsicContentSize.width))
			}
		}

		let labelGap: CGFloat = 4
		var widths: [CGFloat] = [0, 0]
		for line in lines {
			let column = columnAssignment[line.groupIndex]
			let offset = line.isGroupHeader ? 0 : (naturalLabelWidths[column] > 0 ? naturalLabelWidths[column] + labelGap : 0)
			widths[column] = max(widths[column], offset + ceil(line.text.intrinsicContentSize.width))
		}

		if twoColumns {
			// Give unused space from a short column to the one with longer values.
			if widths[0] + widths[1] > available {
				let half = available / 2
				widths[0] = min(widths[0], max(half, available - widths[1]))
				widths[1] = max(0, available - widths[0])
			}
		} else {
			widths[0] = min(widths[0], available)
			widths[1] = 0
		}

		let panelWidth = min(width, widths[0] + gap + widths[1] + 2 * padding)
		let rtl = effectiveUserInterfaceLayoutDirection == .rightToLeft
		var y: [CGFloat] = [padding, padding]

		for line in lines {
			let column = columnAssignment[line.groupIndex]
			let x = padding + (column == 0 ? 0 : widths[0] + gap)
			let w = widths[column]
			let maxLabelRatio: CGFloat = twoColumns ? 0.44 : 0.48
			let naturalLabel = naturalLabelWidths[column]
			let naturalValue = naturalValueWidths[column]
			let columnLabelWidth: CGFloat
			if naturalLabel + labelGap + naturalValue <= w {
				columnLabelWidth = naturalLabel
			} else {
				let capped = max(floor(w * maxLabelRatio), w - labelGap - naturalValue)
				columnLabelWidth = max(0, min(naturalLabel, capped))
			}
			let hasIndent = !line.isGroupHeader && columnLabelWidth > 0
			let offset = hasIndent ? min(columnLabelWidth + labelGap, w) : 0
			let textWidth = max(0, w - offset)

			if y[column] > padding {
				if line.isGroupHeader {
					y[column] += compact ? 4 : 6
				} else if line.isContinuation {
					y[column] += 1
				} else {
					y[column] += 2
				}
			}

			let nameHeight = ceil(line.name?.font.lineHeight ?? 0)
			let textHeight: CGFloat
			if line.truncatesMiddle {
				textHeight = ceil(line.text.font.lineHeight)
			} else {
				let textSize = line.text.sizeThatFits(CGSize(width: max(1, textWidth), height: .greatestFiniteMagnitude))
				textHeight = ceil(textSize.height)
			}
			let height = max(nameHeight, textHeight)

			if apply {
				let left = rtl ? bounds.width - x - w : x
				if let name = line.name {
					name.textAlignment = rtl ? .left : .right
					name.frame = CGRect(
						x: rtl ? left + w - columnLabelWidth : left,
						y: y[column],
						width: columnLabelWidth,
						height: nameHeight
					)
				}
				line.text.textAlignment = rtl ? .right : .left
				line.text.frame = CGRect(
					x: rtl ? left : left + offset,
					y: y[column],
					width: textWidth,
					height: height
				)
			}
			y[column] += height
		}
		return CGSize(width: panelWidth, height: max(y[0], y[1]) + padding)
	}
}
