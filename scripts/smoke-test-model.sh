#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
smoke_dir="$(mktemp -d)"
trap 'rm -f "$smoke_dir/main.swift" "$smoke_dir/model-smoke"; rmdir "$smoke_dir"' EXIT

cat > "$smoke_dir/main.swift" <<'SWIFT'
import Foundation
import FoundationModels

@Generable
struct SmokeRevision {
    @Guide(description: "The complete revised document, in the requested format, with no commentary or code fences.")
    var document: String
}

enum SmokeFailure: Error {
    case modelUnavailable
    case unexpectedRevision
}

func runSmokeTest() async throws {
    let model = SystemLanguageModel.default
    guard case .available = model.availability else {
        print("Model unavailable: \(model.availability)")
        throw SmokeFailure.modelUnavailable
    }

    guard let format = CaptureFormat.bullets.resolvedInstruction(custom: "") else {
        throw SmokeFailure.unexpectedRevision
    }

    func revise(_ document: String, with phrase: String) async throws -> String {
        let session = LanguageModelSession(model: model, instructions: RevisionPrompt.instructions)
        let prompt = RevisionPrompt.prompt(format: format, document: document, phrase: phrase)
        return try await session.respond(to: prompt, generating: SmokeRevision.self).content.document
    }

    let first = try await revise("", with: "Launch Monday, use blue, support dark mode.")
    print("First revision:\n\(first)")
    let second = try await revise(first, with: "Actually Wednesday, green instead, add offline support.")
    print("\nSecond revision:\n\(second)")

    let initial = first.lowercased()
    let revised = second.lowercased()
    guard ["monday", "blue", "dark mode"].allSatisfy({ initial.contains($0) }),
          ["wednesday", "green", "dark mode", "offline"].allSatisfy({ revised.contains($0) }),
          !["monday", "blue"].contains(where: { revised.contains($0) }) else {
        throw SmokeFailure.unexpectedRevision
    }
    print("\nSemantic check: PASS")
}

do {
    try await runSmokeTest()
} catch {
    print("\nSemantic check: FAIL (\(error))")
    exit(EXIT_FAILURE)
}
SWIFT

swiftc -swift-version 5 \
  "$project_dir/Sources/SpeakAs/RevisionCore.swift" \
  "$smoke_dir/main.swift" \
  -o "$smoke_dir/model-smoke"
"$smoke_dir/model-smoke"
