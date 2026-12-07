// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
	name: "SwiftButler",
	platforms: [
		.macOS(.v10_15),
		.iOS(.v13),
		.tvOS(.v13),
		.watchOS(.v6)
	],
	products: [
		.library(
			name: "SwiftButler",
			targets: ["SwiftButler"]),
		.executable(
			name: "butler",
			targets: ["SwiftButlerCLI"]),
	],
	dependencies: [
		// SwiftSyntax tools versions bump the major (600, 601, 603, …); consumers
		// that already pin 603.x (e.g. via SwiftMCP macros) need the wider range.
		.package(url: "https://github.com/swiftlang/swift-syntax.git", "600.0.0"..<"610.0.0"),
		// 5.x and 6.x both expose YAMLEncoder used by CodeOverview; consumers
		// that already pin Yams 6 (e.g. via SwiftPorts) need the wider range.
		.package(url: "https://github.com/jpsim/Yams.git", "5.0.0"..<"7.0.0"),
		.package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.2.0")
	],
	targets: [
		.plugin(
			name: "SwiftButlerVersionGeneratorPlugin",
			capability: .buildTool()
		),
		.target(
			name: "SwiftButler",
			dependencies: [
				.product(name: "SwiftSyntax", package: "swift-syntax"),
				.product(name: "SwiftParser", package: "swift-syntax"),
				.product(name: "SwiftDiagnostics", package: "swift-syntax"),
				.product(name: "SwiftParserDiagnostics", package: "swift-syntax"),
				"Yams"
			],
			path: "Sources/SwiftButler",
			plugins: [
				.plugin(name: "SwiftButlerVersionGeneratorPlugin")
			]),
		.executableTarget(
			name: "SwiftButlerCLI",
			dependencies: [
				"SwiftButler",
				.product(name: "ArgumentParser", package: "swift-argument-parser")
			]),
		.testTarget(
			name: "SwiftButlerTests",
			dependencies: [
				"SwiftButler",
				"SwiftButlerCLI"
			],
			path: "Tests/SwiftButlerTests",
			resources: [
				.copy("Resources")
			])
	]
)
