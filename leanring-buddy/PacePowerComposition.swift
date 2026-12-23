import Foundation

nonisolated struct PacePowerComponent: Codable, Equatable, Sendable {
    let identifier: String
    let fingerprint: String

    var isValid: Bool {
        let parts = identifier.components(separatedBy: ":")
        return parts.count == 2 && ["program", "automation", "bundled"].contains(parts[0])
            && PaceManagedPowerStore.safeIdentifier(parts[1])
            && fingerprint.utf8.count == 64 && fingerprint.allSatisfy { $0.isASCII && $0.isHexDigit }
    }
}

@MainActor
struct PacePowerComposition {
    static let usage = "Compose power Morning from A then B. Preview power Morning. Run power Morning."
    typealias Failure = PaceManagedPowerError
    let store: PaceManagedPowerStore
    let catalog: PaceAutomationCatalog
    let typed: [PaceAutomationDefinition]

    struct Command {
        let name: String
        let targets: [String]
        let replace: Bool
        let preview: Bool

        init?(_ transcript: String) {
            let text = transcript.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                .trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
            let parts = text.split(separator: " ", maxSplits: 2).map(String.init)
            guard parts.count >= 2, parts[1].lowercased() == "power",
                ["preview", "compose", "recompose"].contains(parts[0].lowercased())
            else { return nil }
            preview = parts[0].lowercased() == "preview"
            replace = parts[0].lowercased() == "recompose"
            let body = parts.count == 3 ? parts[2] : ""
            if !preview, let separator = body.range(of: " from ", options: .caseInsensitive) {
                name = String(body[..<separator.lowerBound])
                targets = String(body[separator.upperBound...])
                    .replacingOccurrences(of: " then ", with: "\n", options: .caseInsensitive)
                    .components(separatedBy: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: ",")) }
            } else {
                name = body
                targets = []
            }
        }
    }

    private func bytes(_ power: PaceManagedPower) throws -> Data {
        guard power.isEnabled, store.isEnabled(power.identifier) else {
            throw Failure.invalid("\(power.name) is disabled. Enable it first.")
        }
        let data = try Data(contentsOf: store.validateCurrent(power))
        guard PaceManagedPowerStore.fingerprint(data) == power.fingerprint else { throw Failure.changed }
        return data
    }

    func readProgram(_ power: PaceManagedPower) throws -> PaceProgramDefinition {
        guard case .program(let slug) = power.reference else { throw Failure.invalid("Expected a saved program.") }
        let program = try JSONDecoder().decode(PaceProgramDefinition.self, from: bytes(power))
        guard program.identifier == slug, PaceProgramValidator.validationIssues(for: program).isEmpty else {
            throw Failure.changed
        }
        return program
    }

    private func definition(_ power: PaceManagedPower) throws -> PaceAutomationDefinition {
        guard case .typedDefinition(let slug) = power.reference else {
            throw Failure.invalid("Use a typed automation, conditional program or JavaScript Power for \(power.name).")
        }
        if power.isManagedUserArtifact {
            let value = try JSONDecoder().decode(PaceAutomationDefinition.self, from: bytes(power))
            guard value.source == .user, value.identifier == slug else { throw Failure.changed }
            return value
        }
        guard power.identifier == "bundled:" + slug,
            let value = typed.first(where: { $0.identifier == slug && $0.source != .user })
        else { throw Failure.changed }
        return value
    }

    private func pin(_ power: PaceManagedPower) throws -> PacePowerComponent {
        if case .program = power.reference {
            _ = try readProgram(power)
        } else {
            let value = try definition(power)
            if !power.isManagedUserArtifact {
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                return .init(
                    identifier: power.identifier,
                    fingerprint: PaceManagedPowerStore.fingerprint(try encoder.encode(value)))
            }
        }
        guard let digest = power.fingerprint else { throw Failure.changed }
        return .init(identifier: power.identifier, fingerprint: digest)
    }

    private func expand(_ links: [PacePowerComponent], rootID: String) throws -> (
        leaves: [PaceManagedPower], dependencies: [PaceManagedPower]
    ) {
        let powers = store.list(catalog: catalog)
        var leaves: [PaceManagedPower] = []
        var dependencies: [PaceManagedPower] = []
        var visitedCount = 0
        func visit(_ link: PacePowerComponent, path: Set<String>) throws {
            visitedCount += 1
            guard visitedCount <= 20, path.count <= 4, !path.contains(link.identifier) else {
                throw Failure.invalid("Avoid cycles and keep the sequence within four levels and twenty components.")
            }
            let matches = powers.filter { $0.identifier == link.identifier }
            guard matches.count == 1, let power = matches.first, try pin(power) == link else {
                throw Failure.invalid("\(link.identifier) changed or is missing. Review it and recompose the Power.")
            }
            if power.isManagedUserArtifact { dependencies.append(power) }
            if case .program = power.reference, let nested = try readProgram(power).components {
                for child in nested { try visit(child, path: path.union([link.identifier])) }
            } else {
                leaves.append(power)
            }
        }
        for link in links { try visit(link, path: [rootID]) }
        return (leaves, dependencies)
    }

    func save(_ command: Command) throws -> String {
        guard !command.preview, (2...8).contains(command.targets.count), !command.name.isEmpty,
            command.name.utf8.count <= 100
        else { throw Failure.invalid(Self.usage) }
        let existing = command.replace ? try store.resolve(command.name, catalog: catalog) : nil
        if let existing, try readProgram(existing).components == nil {
            throw Failure.invalid("Recompose only replaces a linked Power.")
        }
        let name = existing?.name ?? command.name
        let slug = existing.map { String($0.identifier.dropFirst("program:".count)) } ?? PaceFlowStore.slug(for: name)
        let links = try command.targets.map { try pin(store.resolve($0, catalog: catalog)) }
        _ = try expand(links, rootID: "program:" + slug)
        let program = PaceProgramDefinition(
            schemaVersion: 3, identifier: slug, name: name,
            description: links.map(\.identifier).joined(separator: " then "), category: "custom",
            invocationPhrases: [], requiredPreferences: [], nodes: [], components: links)
        return try store.commit(.program(program), replacing: existing, catalog: catalog)
    }

    func prepare(
        _ root: PaceManagedPower, context: PaceProgramContext,
        validateMedia: (PaceActionExecutionPlan) throws -> Void
    ) async throws -> (plan: PaceActionExecutionPlan, dependencies: [PaceManagedPower]) {
        let graph: (leaves: [PaceManagedPower], dependencies: [PaceManagedPower])
        if case .program = root.reference, let components = try readProgram(root).components {
            graph = try expand(components, rootID: root.identifier)
        } else {
            graph = ([root], [])
        }
        var steps: [PaceActionExecutionStep] = []
        var count = 0
        for power in graph.leaves {
            try Task.checkCancellation()
            let plan: PaceActionExecutionPlan
            if case .program = power.reference {
                let program = try readProgram(power)
                if let key = PaceProgramLibrary.missingRequiredPreference(for: program) {
                    throw Failure.invalid("Set \(key) first.")
                }
                guard
                    case .executionPlan(let compiled) = try await PaceJavaScriptPowerRuntime.compile(
                        program, context: context)
                else {
                    throw Failure.invalid("No actions matched for \(power.name). Nothing ran.")
                }
                if program.nodes.containsJavaScript { try validateMedia(compiled) }
                plan = compiled
            } else {
                let value = try definition(power)
                if let key = PaceAutomationDefinitionLibrary.missingRequiredPreference(for: value) {
                    throw Failure.invalid("Set \(key) first.")
                }
                plan = try PaceAutomationCompiler.compile(value)
            }
            count += plan.flattenedActions.count
            guard count <= 50 else { throw Failure.invalid("A sequence can run up to 50 actions.") }
            steps += plan.steps
        }
        for power in [root] + graph.dependencies where power.isManagedUserArtifact { _ = try bytes(power) }
        return (.init(steps: steps), graph.dependencies)
    }
}

extension CompanionManager {
    func handleComposition(_ command: PacePowerComposition.Command, transcript: String) async {
        let lease = turnLeaseRegistry.currentLease
        let discovered = await discoverAutomationCatalog(refreshShortcutCatalog: false, warmShortcutCache: false)
        guard isActiveTurn(lease) else { return }
        let resolver = PacePowerComposition(
            store: managedPowerStore, catalog: discovered.catalog, typed: discovered.typedDefinitions)
        let message: String
        var summary: String?
        do {
            if command.preview {
                let root = try managedPowerStore.resolve(command.name, catalog: discovered.catalog)
                let result = try await resolver.prepare(root, context: .current()) {
                    try self.validateJavaScriptPowerMedia($0)
                }
                summary = "Preview ready. \(result.plan.steps.count) steps. Nothing ran."
                message = "Preview of \(root.name). Nothing ran.\n" + result.plan.approvalSummary
            } else {
                let name = try resolver.save(command)
                message = "Saved \(name). Say preview power \(name) to check the steps."
            }
        } catch { message = error.localizedDescription }
        guard isActiveTurn(lease) else { return }
        handleImmediateLocalModeResponse(
            transcript: transcript, spokenText: message, shouldRecordConversationTurn: true, spokenSummary: summary)
    }
}
