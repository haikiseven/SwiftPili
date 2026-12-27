import Foundation

public struct LiveQualityControl {
	public struct Option: Identifiable, Sendable {
		public let qn: Int
		public let label: String
		public var id: Int { qn }

		public init(qn: Int, label: String) {
			self.qn = qn
			self.label = label
		}
	}

	public let options: [Option]
	public let current: Int
	public let select: @MainActor (Int) -> Void

	public init(options: [Option], current: Int, select: @escaping @MainActor (Int) -> Void) {
		self.options = options
		self.current = current
		self.select = select
	}

	public var currentLabel: String? {
		options.first { $0.qn == current }?.label
	}
}
