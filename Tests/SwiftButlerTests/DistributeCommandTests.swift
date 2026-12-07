import Foundation
import Testing
@testable import SwiftButler
@testable import SwiftButlerCLI

@Suite("Distribute command file safety")
struct DistributeCommandTests {
	private func makeDirectory() throws -> URL {
		let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
		try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
		return directory
	}

	@Test("Extensions from separate inputs survive name collisions")
	func extensionsFromMultipleInputs() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let first = directory.appendingPathComponent("LegacySSERoutes.swift")
		let second = directory.appendingPathComponent("MCPRoutes.swift")
		try "extension HTTPSSETransport { func legacy() {} }".write(to: first, atomically: true, encoding: .utf8)
		try "extension HTTPSSETransport { func routes() {} }".write(to: second, atomically: true, encoding: .utf8)

		let command = try DistributeCommand.parse([first.path, second.path])
		try await command.run()

		let firstOutput = try String(contentsOf: directory.appendingPathComponent("HTTPSSETransport+Extensions.swift"), encoding: .utf8)
		let secondOutput = try String(contentsOf: directory.appendingPathComponent("HTTPSSETransport+Extensions+MCPRoutes.swift"), encoding: .utf8)
		#expect(firstOutput.contains("func legacy()"))
		#expect(secondOutput.contains("func routes()"))
	}

	@Test("Overlapping directory and file arguments distribute each source once")
	func overlappingInputs() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let source = directory.appendingPathComponent("Model.swift")
		try "struct Model {}".write(to: source, atomically: true, encoding: .utf8)

		let command = try DistributeCommand.parse([directory.path, source.path, source.path, directory.path + "/./Model.swift"])
		#expect(try command.collectSwiftFiles(from: command.paths, recursive: false).count == 1)
		try await command.run()

		#expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["Model.swift"])
		#expect(try String(contentsOf: source, encoding: .utf8).contains("struct Model"))
	}

	@Test("Recursive overlaps and symbolic links identify one source file")
	func recursiveAndSymlinkInputs() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let nested = directory.appendingPathComponent("nested")
		try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
		let source = nested.appendingPathComponent("Model.swift")
		try "struct Model {}".write(to: source, atomically: true, encoding: .utf8)
		let alias = directory.appendingPathComponent("ZAlias.swift")
		try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
		let output = directory.appendingPathComponent("out")

		let command = try DistributeCommand.parse([directory.path, nested.path, source.path, alias.path, "--recursive", "--output", output.path])
		#expect(try command.collectSwiftFiles(from: command.paths, recursive: true).count == 1)
		try await command.run()

		#expect(try FileManager.default.contentsOfDirectory(atPath: output.path) == ["Model.swift"])
		#expect(try String(contentsOf: output.appendingPathComponent("Model.swift"), encoding: .utf8).contains("struct Model"))
	}

	@Test("Existing files and occupied fallback names are preserved")
	func existingDestinations() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let source = directory.appendingPathComponent("Routes.swift")
		try "extension Transport: Codable {}".write(to: source, atomically: true, encoding: .utf8)
		let existingNames = ["Transport+Codable.swift", "Transport+Codable+Routes.swift", "Transport+Codable+Routes+2.swift"]
		for name in existingNames {
			try "// preserve \(name)".write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
		}

		let command = try DistributeCommand.parse([source.path])
		try await command.run()

		for name in existingNames {
			#expect(try String(contentsOf: directory.appendingPathComponent(name), encoding: .utf8) == "// preserve \(name)")
		}
		#expect(try String(contentsOf: directory.appendingPathComponent("Transport+Codable+Routes+3.swift"), encoding: .utf8).contains("extension Transport: Codable"))
	}

	@Test("A destination cannot overwrite an input waiting to be processed")
	func pendingInputIsPreserved() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let first = directory.appendingPathComponent("A.swift")
		let second = directory.appendingPathComponent("Model.swift")
		let secondSource = "struct Other {}"
		try "struct Model {}".write(to: first, atomically: true, encoding: .utf8)
		try secondSource.write(to: second, atomically: true, encoding: .utf8)

		let command = try DistributeCommand.parse([first.path, second.path])
		try await command.run()

		#expect(try String(contentsOf: second, encoding: .utf8) == secondSource)
		#expect(try String(contentsOf: directory.appendingPathComponent("Model+A.swift"), encoding: .utf8).contains("struct Model"))
		#expect(try String(contentsOf: directory.appendingPathComponent("Other.swift"), encoding: .utf8).contains("struct Other"))
	}

	@Test("In-place rewrites preserve non-type declarations and separate colliding types")
	func inPlaceRewrite() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let source = directory.appendingPathComponent("Model.swift")
		try "let value = 1\nstruct Model {}".write(to: source, atomically: true, encoding: .utf8)

		var command = try DistributeCommand.parse([source.path])
		try await command.run()

		let original = try String(contentsOf: source, encoding: .utf8)
		#expect(original.contains("let value = 1"))
		#expect(!original.contains("struct Model"))
		#expect(try String(contentsOf: directory.appendingPathComponent("Model+Model.swift"), encoding: .utf8).contains("struct Model"))

		// A type already in its own file can still be rewritten in place.
		let standalone = directory.appendingPathComponent("Standalone.swift")
		try "struct Standalone {}".write(to: standalone, atomically: true, encoding: .utf8)
		command.paths = [standalone.path]
		try await command.run()
		#expect(try String(contentsOf: standalone, encoding: .utf8).contains("struct Standalone"))
		#expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("Standalone+Standalone.swift").path))
	}

	@Test("Same-named originals exported to a shared directory do not collide")
	func sameNamedOriginals() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		var inputs: [String] = []
		for (folder, value) in [("a", 1), ("b", 2)] {
			let inputDir = directory.appendingPathComponent(folder)
			try FileManager.default.createDirectory(at: inputDir, withIntermediateDirectories: true)
			let source = inputDir.appendingPathComponent("Shared.swift")
			try "let value = \(value)".write(to: source, atomically: true, encoding: .utf8)
			inputs.append(source.path)
		}
		let output = directory.appendingPathComponent("out")
		let command = try DistributeCommand.parse(inputs + ["--output", output.path])
		try await command.run()

		#expect(try String(contentsOf: output.appendingPathComponent("Shared.swift"), encoding: .utf8).contains("let value = 1"))
		#expect(try String(contentsOf: output.appendingPathComponent("Shared+Shared.swift"), encoding: .utf8).contains("let value = 2"))
		for input in inputs {
			#expect(FileManager.default.fileExists(atPath: input))
		}
	}

	@Test("Dry runs reserve names without creating output directories")
	func dryRun() async throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let source = directory.appendingPathComponent("Input.swift")
		let content = "struct Model {}"
		try content.write(to: source, atomically: true, encoding: .utf8)
		let output = directory.appendingPathComponent("out")
		let command = try DistributeCommand.parse([source.path, "--output", output.path, "--dry-run"])
		try await command.run()
		#expect(!FileManager.default.fileExists(atPath: output.path))
		#expect(try String(contentsOf: source, encoding: .utf8) == content)

		let tree = try SyntaxTree(string: content)
		let result = try CodeDistributor().distributeKeepingFirst(tree: tree, originalFileName: source.lastPathComponent)
		var reservedPaths: Set<String> = []
		let first = command.resolveFileNames(result: result, originalURL: source, targetDir: output, reservedPaths: &reservedPaths)
		let second = command.resolveFileNames(result: result, originalURL: source, targetDir: output, reservedPaths: &reservedPaths)
		#expect(first.newFiles.map(\.fileName) == ["Model.swift"])
		#expect(second.newFiles.map(\.fileName) == ["Model+Input.swift"])
	}

	@Test("A file appearing after planning cannot be overwritten")
	func lateCollision() throws {
		let directory = try makeDirectory()
		defer { try? FileManager.default.removeItem(at: directory) }
		let destination = directory.appendingPathComponent("Model.swift")
		try "// keep".write(to: destination, atomically: true, encoding: .utf8)
		let file = GeneratedFile(fileName: "Model.swift", content: "struct Model {}", imports: [], declarations: [])
		#expect(throws: (any Error).self) {
			try DistributeCommand().writeFile(file, to: destination, originalURL: directory.appendingPathComponent("Input.swift"))
		}
		#expect(try String(contentsOf: destination, encoding: .utf8) == "// keep")
	}
}
