// swift-tools-version: 6.0

import Foundation
import PackageDescription

let packageDir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let hasTVDemuxBinary = FileManager.default.fileExists(
	atPath: packageDir
		.appendingPathComponent("../LiveMediaDemuxTV/Vendor/LiveDemuxDependencies.xcframework")
		.standardizedFileURL.path
)

var coreDependencies: [Package.Dependency] = [
	.package(path: "../PiliPlayerKit"),
	.package(path: "../MediaExportNative")
]
if hasTVDemuxBinary {
	coreDependencies.append(.package(path: "../LiveMediaDemuxTV"))
}

var playbackDependencies: [Target.Dependency] = [
	"SwiftPiliFoundation",
	.product(name: "PiliPlayerEngine", package: "PiliPlayerKit"),
	.product(
		name: "LiveMediaDemux",
		package: "MediaExportNative",
		condition: .when(platforms: [.iOS])
	)
]
if hasTVDemuxBinary {
	playbackDependencies.append(
		.product(
			name: "LiveMediaDemuxTV",
			package: "LiveMediaDemuxTV",
			condition: .when(platforms: [.tvOS])
		)
	)
}

let package = Package(
	name: "SwiftPiliCore",
	platforms: [
		.iOS(.v18),
		.tvOS(.v18)
	],
	products: [
		.library(
			name: "SwiftPiliFoundation",
			targets: ["SwiftPiliFoundation"]
		),
		.library(
			name: "SwiftPiliPlayback",
			targets: ["SwiftPiliPlayback"]
		),
		.library(
			name: "SwiftPiliCompanion",
			targets: ["SwiftPiliCompanion"]
		)
	],
	dependencies: coreDependencies,
	targets: [
		.target(
			name: "SwiftPiliFoundation",
			path: "Sources/SwiftPiliFoundation"
		),
		.target(
			name: "SwiftPiliPlayback",
			dependencies: playbackDependencies,
			path: "Sources/SwiftPiliPlayback"
		),
		.target(
			name: "SwiftPiliCompanion",
			path: "Sources/SwiftPiliCompanion"
		),
		.testTarget(
			name: "SwiftPiliFoundationTests",
			dependencies: ["SwiftPiliFoundation"],
			path: "Tests/SwiftPiliFoundationTests"
		),
		.testTarget(
			name: "SwiftPiliCompanionTests",
			dependencies: ["SwiftPiliCompanion"],
			path: "Tests/SwiftPiliCompanionTests"
		)
	]
)
