import Foundation
import SwiftSyntax

/// Syntax rewriter that converts private/fileprivate access modifiers to internal
/// when extracting declarations to separate files
internal class AccessControlRewriter: SyntaxRewriter {

	override func visit(_ node: DeclModifierListSyntax) -> DeclModifierListSyntax {
		// Access level of the declaration itself (ignoring setter-only modifiers like `private(set)`)
		let baseAccess = node.first { modifier in
			modifier.detail == nil && Self.accessKeywords.contains(modifier.name.text)
		}?.name.text

		var rewritten = [DeclModifierSyntax]()
		var pendingLeadingTrivia = Trivia()

		for modifier in node {
			var updatedModifier = modifier
			// Determine if we need to update the keyword
			if let detail = modifier.detail, detail.detail.text == "set" {
				if let baseAccess, ["public", "open", "package"].contains(baseAccess) {
					// Declaration is more visible than internal: keep the setter restricted to internal(set)
					let newName = TokenSyntax(.keyword(.internal),
						leadingTrivia: modifier.name.leadingTrivia,
						trailingTrivia: modifier.name.trailingTrivia,
						presence: .present)
					updatedModifier = modifier.with(\.name, newName)
				} else if baseAccess != nil {
					// Declaration already has its own access modifier: the setter modifier becomes redundant
					pendingLeadingTrivia += modifier.leadingTrivia
					continue
				} else {
					// Any *(set) without an access modifier on the declaration becomes internal (detail dropped)
					let newName = TokenSyntax(.keyword(.internal),
						leadingTrivia: modifier.name.leadingTrivia,
						trailingTrivia: ensureSpacer(modifier.name.trailingTrivia),
						presence: .present)
					updatedModifier = modifier
						.with(\.name, newName)
						.with(\.detail, nil)
				}
			} else if modifier.detail == nil,
					  ["private", "fileprivate"].contains(modifier.name.text) {
				// Plain private/fileprivate → internal
				let newName = TokenSyntax(.keyword(.internal),
					leadingTrivia: modifier.name.leadingTrivia,
					trailingTrivia: ensureSpacer(modifier.name.trailingTrivia),
					presence: .present)
				updatedModifier = modifier.with(\.name, newName)
			}
			if !pendingLeadingTrivia.isEmpty {
				updatedModifier = updatedModifier.with(\.leadingTrivia, pendingLeadingTrivia + updatedModifier.leadingTrivia)
				pendingLeadingTrivia = Trivia()
			}
			rewritten.append(updatedModifier)
		}
		if !pendingLeadingTrivia.isEmpty, let lastModifier = rewritten.last {
			// Keep trivia from a removed final modifier before the declaration keyword.
			rewritten[rewritten.count - 1] = lastModifier.with(\.trailingTrivia,
				lastModifier.trailingTrivia + pendingLeadingTrivia)
		}
		return DeclModifierListSyntax(rewritten)
	}

	/// Keywords that set the access level of a declaration
	private static let accessKeywords: Set<String> = ["open", "public", "package", "internal", "fileprivate", "private"]

	/// Guarantee at least a single space in trailing trivia (unless newline already present)
	internal func ensureSpacer(_ trivia: Trivia) -> Trivia {
		// If trivia already has newline or space, keep as-is
		for piece in trivia {
			if case .newlines(_) = piece { return trivia }
			if case .spaces(let n) = piece, n > 0 { return trivia }
		}
		// Otherwise add one space
		return trivia + .spaces(1)
	}
}
