import Darwin
import Foundation

public struct CompanionNetworkInterface: Equatable, Sendable {
	public let name: String
	public let address: String
	public let isUp: Bool
	public let isRunning: Bool
	public let isLoopback: Bool

	public init(
		name: String,
		address: String,
		isUp: Bool = true,
		isRunning: Bool = true,
		isLoopback: Bool = false
	) {
		self.name = name
		self.address = address
		self.isUp = isUp
		self.isRunning = isRunning
		self.isLoopback = isLoopback
	}
}

public enum CompanionLANAddress {
	public static func currentLANIPv4Address() -> String? {
		selectBestAddress(from: activeIPv4Interfaces())
	}

	public static func selectBestAddress(from interfaces: [CompanionNetworkInterface]) -> String? {
		let eligible = interfaces.filter { item in
			item.isUp &&
			item.isRunning &&
			!item.isLoopback &&
			!isLoopbackIPv4(item.address) &&
			!isLinkLocalIPv4(item.address)
		}

		if let en0 = eligible.first(where: { $0.name == "en0" }) {
			return en0.address
		}
		if let en1 = eligible.first(where: { $0.name == "en1" }) {
			return en1.address
		}
		if let privateEn = eligible.first(where: { $0.name.hasPrefix("en") && isPrivateRFC1918($0.address) }) {
			return privateEn.address
		}
		if let anyEn = eligible.first(where: { $0.name.hasPrefix("en") }) {
			return anyEn.address
		}
		if let anyPrivate = eligible.first(where: { isPrivateRFC1918($0.address) }) {
			return anyPrivate.address
		}
		return eligible.first(where: { !$0.name.hasPrefix("utun") && !$0.name.hasPrefix("ipsec") })?.address
			?? eligible.first?.address
	}

	public static func activeIPv4Interfaces() -> [CompanionNetworkInterface] {
		var ifaddrPointer: UnsafeMutablePointer<ifaddrs>?
		guard getifaddrs(&ifaddrPointer) == 0, let first = ifaddrPointer else {
			return []
		}
		defer { freeifaddrs(ifaddrPointer) }

		var results: [CompanionNetworkInterface] = []
		var cursor: UnsafeMutablePointer<ifaddrs>? = first
		while let current = cursor {
			defer { cursor = current.pointee.ifa_next }

			guard let addr = current.pointee.ifa_addr,
				  addr.pointee.sa_family == UInt8(AF_INET) else {
				continue
			}

			var addressBuffer = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
			let sinAddr = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
				$0.pointee.sin_addr
			}
			var mutableAddr = sinAddr
			guard inet_ntop(AF_INET, &mutableAddr, &addressBuffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
				continue
			}

			let address = String(decoding: addressBuffer.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
			let name = String(cString: current.pointee.ifa_name)
			let flags = Int32(current.pointee.ifa_flags)

			results.append(
				CompanionNetworkInterface(
					name: name,
					address: address,
					isUp: (flags & IFF_UP) != 0,
					isRunning: (flags & IFF_RUNNING) != 0,
					isLoopback: (flags & IFF_LOOPBACK) != 0
				)
			)
		}
		return results
	}

	private static func isLoopbackIPv4(_ ip: String) -> Bool {
		ip.hasPrefix("127.")
	}

	private static func isLinkLocalIPv4(_ ip: String) -> Bool {
		ip.hasPrefix("169.254.")
	}

	private static func isPrivateRFC1918(_ ip: String) -> Bool {
		let octets = ip.split(separator: ".").compactMap { Int($0) }
		guard octets.count == 4 else { return false }
		if octets[0] == 10 { return true }
		if octets[0] == 172, (16...31).contains(octets[1]) { return true }
		if octets[0] == 192, octets[1] == 168 { return true }
		return false
	}
}
