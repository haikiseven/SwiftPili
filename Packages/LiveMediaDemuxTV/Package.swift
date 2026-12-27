// swift-tools-version: 6.0

import PackageDescription

let package = Package(
	name: "LiveMediaDemuxTV",
	platforms: [.tvOS(.v18)],
	products: [
		.library(name: "LiveMediaDemuxTV", targets: ["CLiveMediaDemuxTV"]),
	],
	targets: [
		.binaryTarget(name: "LiveDemuxDependencies", path: "Vendor/LiveDemuxDependencies.xcframework"),
		.target(
			name: "CLiveMediaDemuxTV",
			dependencies: ["LiveDemuxDependencies"],
			publicHeadersPath: "include"
		),
	]
)
