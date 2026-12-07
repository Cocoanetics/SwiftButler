import ArgumentParser
import Foundation
import SwiftButler

struct DistributeCommand: AsyncParsableCommand {
	static let configuration = CommandConfiguration(
		commandName: "distribute",
		abstract: "Split Swift files into separate files for each top-level declaration, preserving imports.",
		discussion: """
  For each input file, splits all top-level declarations into separate files (e.g., Type.swift, Type+Protocol.swift), preserving import statements.
  If a directory is given, all .swift files are processed (recursively if -r is set).
  By default, writes to an output directory (or prints to stdout if not specified).

  Examples:
    butler distribute MyFile.swift
    butler distribute Sources/ --recursive -o SplitSources
    butler distribute file1.swift file2.swift -o out
"""
	)

	@Argument(help: "Swift file(s) or directory to split")
	var paths: [String]

	@Flag(name: .shortAndLong, help: "Recursively search directories for Swift files")
	var recursive: Bool = false

	@Option(name: .shortAndLong, help: "Output directory (default: print to stdout)")
	var output: String?

	@Flag(name: .long, help: "Show what would be written, but do not write any files")
	var dryRun: Bool = false

	func run() async throws {
		let swiftFiles = try collectSwiftFiles(from: paths, recursive: recursive)
		guard !swiftFiles.isEmpty else {
			print("❌ No Swift files found in the specified paths.")
			throw ExitCode.failure
		}

		print("📁 Found \(swiftFiles.count) Swift file(s) to distribute...")
		let outputDir: URL? = output.map { URL(fileURLWithPath: $0) }
		var reservedPaths: Set<String> = []
		let distributions = try swiftFiles.map { filePath in
			let url = URL(fileURLWithPath: filePath)
			let source = try String(contentsOf: url)
			let tree = try SyntaxTree(string: source)
			let result = try CodeDistributor().distributeKeepingFirst(tree: tree, originalFileName: url.lastPathComponent)
			let targetDir = outputDir ?? url.deletingLastPathComponent()
			let resolved = resolveFileNames(result: result, originalURL: url, targetDir: targetDir, reservedPaths: &reservedPaths)
			return (url: url, source: source, result: resolved, targetDir: targetDir)
		}

		if dryRun {
			var outputBuffer = ""
			let filesByFolder = Dictionary(grouping: distributions) { distribution in
				distribution.url.deletingLastPathComponent().path
			}
			for (folder, files) in filesByFolder.sorted(by: { $0.key < $1.key }) {
				outputBuffer += "\n📂 \(folder)\n"
				var outputLines: [(isEdit: Bool, name: String, info: String)] = []
				for distribution in files {
					let (_, source, result, targetDir) = distribution
					let originalPath = targetDir.appendingPathComponent(result.modifiedOriginalFile?.fileName ?? "(none)").lastPathComponent
					if let original = result.modifiedOriginalFile {
						let oldLineCount = source.split(separator: "\n").count
						let newLineCount = original.content.split(separator: "\n").count
						outputLines.append((true, originalPath, "[\(oldLineCount)→\(newLineCount)]"))
					}
					for file in result.newFiles {
						let fileName = targetDir.appendingPathComponent(file.fileName).lastPathComponent
						let lineCount = file.content.split(separator: "\n").count
						outputLines.append((false, fileName, "[\(lineCount)]"))
					}
				}
				for (index, line) in outputLines.enumerated() {
					let branch = index == outputLines.count - 1 ? "└─" : "├─"
					let icon = line.isEdit ? "✏️" : "🆕"
					outputBuffer += "  \(branch) \(icon)  \(line.name) \(line.info)\n"
				}
			}
			outputBuffer += "\n✅ Distribution complete.\n"
			print(compressEmptyLines(outputBuffer))
			return
		}

		if let dir = outputDir {
			try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
		}

		for distribution in distributions {
			let (url, _, result, targetDir) = distribution
			print("\n=== Processing: \(url.path) ===")

			if let original = result.modifiedOriginalFile {
				let newPath = targetDir.appendingPathComponent(original.fileName)
				try writeFile(original, to: newPath, originalURL: url)
				print("  → Wrote \(original.fileName)")
			}

			for file in result.newFiles {
				let outPath = targetDir.appendingPathComponent(file.fileName)
				try writeFile(file, to: outPath, originalURL: url)
				print("  → Wrote \(file.fileName)")
			}
		}

		print("\n✅ Distribution complete.")
	}

	/// Only an intentional in-place rewrite may replace an existing file.
	internal func writeFile(_ file: GeneratedFile, to destination: URL, originalURL: URL) throws {
		let content = ensureEndsWithNewline(file.content)
		if destination.resolvingSymlinksInPath().standardizedFileURL == originalURL.resolvingSymlinksInPath().standardizedFileURL {
			try content.write(to: destination, atomically: true, encoding: .utf8)
		} else {
			try Data(content.utf8).write(to: destination, options: .withoutOverwriting)
		}
	}

	internal func describeDeclarations(in content: String) -> String {
		let pattern = "^(public |internal |private |fileprivate |open )?(struct|class|enum|extension|protocol|typealias|actor)\\s+([A-Za-z0-9_+]+)"
		let lines = content.split(separator: "\n")
		var declarations: [String] = []
		for line in lines {
			if let match = line.range(of: pattern, options: [.regularExpression, .anchored]) {
				let declaration = String(line[match])
				declarations.append(declaration.trimmingCharacters(in: .whitespaces))
			}
		}
		return declarations.joined(separator: ", ")
	}

	internal func collectSwiftFiles(from paths: [String], recursive: Bool) throws -> [String] {
		var swiftFiles: [String] = []
		for path in paths {
			var isDirectory: ObjCBool = false
			if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) {
				if isDirectory.boolValue {
					if recursive {
						let enumerator = FileManager.default.enumerator(atPath: path)
						while let file = enumerator?.nextObject() as? String {
							if file.hasSuffix(".swift") {
								swiftFiles.append(URL(fileURLWithPath: path).appendingPathComponent(file).path)
							}
						}
					} else {
						let contents = try FileManager.default.contentsOfDirectory(atPath: path)
						for file in contents where file.hasSuffix(".swift") {
							swiftFiles.append(URL(fileURLWithPath: path).appendingPathComponent(file).path)
						}
					}
				} else if path.hasSuffix(".swift") {
					swiftFiles.append(path)
				}
			} else {
				print("⚠️  Path not found: \(path)")
			}
		}
		var seenPaths: Set<String> = []
		return swiftFiles.sorted().filter { filePath in
			let canonicalPath = URL(fileURLWithPath: filePath).resolvingSymlinksInPath().standardizedFileURL.path
			return seenPaths.insert(canonicalPath).inserted
		}
	}

	internal func compressEmptyLines(_ text: String) -> String {
		let lines = text.components(separatedBy: "\n")
		var result: [String] = []
		var lastWasEmpty = false
		for line in lines {
			if line.trimmingCharacters(in: .whitespaces).isEmpty {
				if !lastWasEmpty {
					result.append("")
					lastWasEmpty = true
				}
			} else {
				result.append(line)
				lastWasEmpty = false
			}
		}
		return result.joined(separator: "\n")
	}

	internal func ensureEndsWithNewline(_ content: String) -> String {
		content.hasSuffix("\n") ? content : content + "\n"
	}

	/// Reserve names across all inputs, including during a dry run.
	internal func resolveFileNames(result: DistributionResult, originalURL: URL, targetDir: URL, reservedPaths: inout Set<String>) -> DistributionResult {
		let sourceURL = originalURL.resolvingSymlinksInPath().standardizedFileURL
		let sourceName = originalURL.deletingPathExtension().lastPathComponent

		func reserve(_ file: GeneratedFile, canReplaceSource: Bool) -> GeneratedFile {
			let stem = URL(fileURLWithPath: file.fileName).deletingPathExtension().lastPathComponent
			var name = file.fileName
			var suffix = 1
			while true {
				let destination = targetDir.appendingPathComponent(name).resolvingSymlinksInPath().standardizedFileURL
				// Be conservative on case-sensitive volumes too, so output remains portable.
				let key = destination.path.lowercased()
				let replacesSource = canReplaceSource && destination == sourceURL
				if !reservedPaths.contains(key) && (replacesSource || !FileManager.default.fileExists(atPath: destination.path)) {
					reservedPaths.insert(key)
					return GeneratedFile(fileName: name, content: file.content, imports: file.imports, declarations: file.declarations)
				}
				name = suffix == 1 ? "\(stem)+\(sourceName).swift" : "\(stem)+\(sourceName)+\(suffix).swift"
				suffix += 1
			}
		}

		let original = result.modifiedOriginalFile.map { reserve($0, canReplaceSource: true) }
		let newFiles = result.newFiles.sorted { $0.fileName < $1.fileName }.map {
			reserve($0, canReplaceSource: original == nil)
		}
		return DistributionResult(modifiedOriginalFile: original, newFiles: newFiles)
	}
}
