//
//  PaceMLXScreenAnalysisClient.swift
//  leanring-buddy
//
//  Phase C: in-process VLM. Runs Qwen3-VL-4B-Instruct-4bit (default)
//  directly via `mlx-swift-lm` MLXVLM instead of LM Studio's
//  loopback HTTP. Conforms to `PaceScreenAnalysisClient` so the
//  existing PaceScreenContextService consumes it unchanged.
//
//  When MLXVLM is linked AND the user has opted into bundled VLM,
//  this client takes over the screen-analysis path. Otherwise the
//  factory falls back to the LM Studio HTTP client (unchanged
//  pre-Phase-C behavior).
//
//  Quality posture: SAME model (Qwen3-VL). The win is dropping the
//  HTTP round-trip and the LM Studio max-loaded-models=2 brittleness,
//  not raw model accuracy.
//

import Foundation

#if canImport(MLXVLM)
    import MLX
    import MLXLMCommon
    import MLXVLM
    import CoreImage
    import AppKit
#endif

nonisolated enum PaceMLXScreenAnalysisError: LocalizedError {
    case runtimeNotLinked
    case modelLoadFailed(underlyingErrorDescription: String)
    case inferenceFailed(underlyingErrorDescription: String)
    case unableToDecodeImageData

    var errorDescription: String? {
        switch self {
        case .runtimeNotLinked:
            return
                "MLXVLM runtime not linked. Add the MLXVLM product from mlx-swift-lm in Xcode → Project → Package Dependencies."
        case .modelLoadFailed(let underlyingErrorDescription):
            return "MLXVLM model load failed: \(underlyingErrorDescription)"
        case .inferenceFailed(let underlyingErrorDescription):
            return "MLXVLM inference failed: \(underlyingErrorDescription)"
        case .unableToDecodeImageData:
            return "Could not decode screenshot image bytes for the VLM."
        }
    }
}

final class PaceMLXScreenAnalysisClient: PaceScreenAnalysisClient, @unchecked Sendable {

    nonisolated static var isRuntimeAvailable: Bool {
        #if canImport(MLXVLM)
            return true
        #else
            return false
        #endif
    }

    private let modelIdentifier: String

    let displayName: String

    init(modelIdentifier: String = "mlx-community/Qwen3-VL-4B-Instruct-4bit") {
        self.modelIdentifier = modelIdentifier
        self.displayName = "MLXVLM in-process (\(Self.shortenedModelLabel(forIdentifier: modelIdentifier)))"
    }

    nonisolated static func shortenedModelLabel(forIdentifier modelIdentifier: String) -> String {
        // "mlx-community/Qwen3-VL-4B-Instruct-4bit" → "Qwen3-VL-4B"
        let lastSegment = modelIdentifier.split(separator: "/").last.map(String.init) ?? modelIdentifier
        return
            lastSegment
            .replacingOccurrences(of: "-Instruct-4bit", with: "")
            .replacingOccurrences(of: "-Instruct-8bit", with: "")
            .replacingOccurrences(of: "-Instruct", with: "")
    }

    // MARK: - PaceScreenAnalysisClient

    func analyzeScreenshot(
        screenshotImageData: Data,
        userIntent: String
    ) async throws -> LocalVLMScreenAnalysis {
        #if canImport(MLXVLM)
            let modelContainer: ModelContainer
            do {
                modelContainer = try await Self.sharedModelContainer(modelIdentifier: modelIdentifier)
            } catch {
                throw PaceMLXScreenAnalysisError.modelLoadFailed(
                    underlyingErrorDescription: error.localizedDescription
                )
            }

            let promptText = Self.buildScreenAnalysisPrompt(userIntent: userIntent)
            let (userInputImage, width, height) = try Self.makeUserInputImage(from: screenshotImageData)

            let instruction = Self.instruction(for: modelIdentifier)
            let modelResponseText: String
            do {
                modelResponseText = try await modelContainer.perform { context in
                    let userInput = UserInput(
                        chat: [
                            .system(instruction),
                            .user(promptText, images: [userInputImage], videos: []),
                        ]
                    )
                    let modelInput = try await context.processor.prepare(input: userInput)
                    let stream = try MLXLMCommon.generate(
                        input: modelInput,
                        parameters: GenerateParameters(temperature: 0.0),
                        context: context
                    )
                    var accumulatedText = ""
                    for await event in stream {
                        if case .chunk(let text) = event {
                            accumulatedText += text
                        }
                    }
                    return accumulatedText
                }
            } catch {
                throw PaceMLXScreenAnalysisError.inferenceFailed(
                    underlyingErrorDescription: error.localizedDescription
                )
            }

            let analysis = try Self.parseVLMResponseToScreenAnalysis(modelResponseText, model: modelIdentifier)
            return try Self.pixelAnalysis(analysis, model: modelIdentifier, width: width, height: height)
        #else
            _ = (screenshotImageData, userIntent)
            throw PaceMLXScreenAnalysisError.runtimeNotLinked
        #endif
    }

    // MARK: - Pure helpers (testable without MLXVLM)

    // Select the geometry contract by model, never by the magnitude of a box.
    private nonisolated static let cornerModel = "mlx-community/Qwen3-VL-4B-Instruct-4bit"

    nonisolated static func pixelAnalysis(
        _ analysis: LocalVLMScreenAnalysis, model: String, width: Int, height: Int
    ) throws -> LocalVLMScreenAnalysis {
        guard model == cornerModel else { return analysis }
        guard (1...Int.max / 1001).contains(width), (1...Int.max / 1001).contains(height) else {
            throw PaceMLXScreenAnalysisError.unableToDecodeImageData
        }
        // A partially remapped screen can break element numbering. Reject it
        // as a unit so the caller can fall back to OCR without logging user text.
        let elements = try analysis.elements.map { element in
            let box = element.bbox
            guard box.count == 4, box.allSatisfy({ (0...1000).contains($0) }),
                box[0] < box[2], box[1] < box[3]
            else {
                throw PaceMLXScreenAnalysisError.inferenceFailed(
                    underlyingErrorDescription: "Invalid normalized vision bounding box")
            }
            // Round the outer edges outwards to retain subpixel controls.
            let x = box[0] * width / 1000
            let y = box[1] * height / 1000
            let right = (box[2] * width + 999) / 1000
            let bottom = (box[3] * height + 999) / 1000
            return LocalVLMScreenElement(
                label: element.label, role: element.role, bbox: [x, y, right - x, bottom - y], text: element.text)
        }
        return LocalVLMScreenAnalysis(elements: elements, description: analysis.description)
    }

    nonisolated static func instruction(for model: String) -> String {
        let normalized = model == cornerModel
        let fields = normalized ? "<left>,<top>,<right>,<bottom>" : "<x>,<y>,<w>,<h>"
        let rule =
            normalized
            ? "Use four unquoted integers per bbox, normalized to 0–1000 from top left to bottom right, e.g. [100,200,300,400]. A filled rounded control with a text label is a button."
            : "Coordinates are screen pixels, top-left origin."
        return """
            You are a UI vision model. Output STRICT JSON only — no prose, no \
            markdown fences, no commentary outside the JSON object.

            Schema. `elements` FIRST, `description` LAST and SHORT:
            {"elements":[{"label":"<≤4 words>","role":"<button|text_field|static_text|link|image|menu_item|checkbox|tab|other>","bbox":[\(fields)],"text":"<verbatim or null>"}],"description":"<≤20 words, app + main view>"}

            HARD FORMATTING RULES — failure to follow these causes truncation:
            - Compact JSON only. NO indentation, NO newlines inside the object.
            - No trailing commas. Strings double-quoted. `text:null` (not \
              `text:"null"`) for non-text elements.
            - \(rule)

            CONTENT RULES:
            - `description` is one terse sentence, not a paragraph.
            - Prefer high recall on interactive elements (buttons, fields, \
              links, tabs). Skip purely decorative chrome.
            - If the user intent below names a target, list that element first.
            """
    }

    nonisolated static func buildScreenAnalysisPrompt(userIntent: String) -> String {
        let trimmedIntent = userIntent.trimmingCharacters(in: .whitespacesAndNewlines)
        let intentLine =
            trimmedIntent.isEmpty
            ? "User intent: (unspecified — analyse the whole screen)"
            : "User intent: \(trimmedIntent)"
        return "\(intentLine)\n\nAnalyse the screenshot and return the JSON element map."
    }

    // Qwen sometimes quotes a single coordinate in an otherwise numeric array.
    // Repair only decimal strings in four-slot boxes, never labels or free text.
    private nonisolated static func numericBoxes(_ data: Data) -> Data? {
        guard var screen = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            var elements = screen["elements"] as? [[String: Any]]
        else { return nil }
        var changed = false
        for index in elements.indices {
            guard var box = elements[index]["bbox"] as? [Any], box.count == 4 else { return nil }
            for i in box.indices {
                guard let text = box[i] as? String else { continue }
                guard (1...4).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
                    let value = Int(text), value <= 1000
                else { return nil }
                box[i] = value
                changed = true
            }
            elements[index]["bbox"] = box
        }
        guard changed else { return nil }
        screen["elements"] = elements
        return try? JSONSerialization.data(withJSONObject: screen)
    }

    nonisolated static func parseVLMResponseToScreenAnalysis(
        _ rawText: String, model: String? = nil
    ) throws -> LocalVLMScreenAnalysis {
        let decoder = JSONDecoder()
        func decode(_ text: String) -> LocalVLMScreenAnalysis? {
            let bytes = Data(text.utf8)
            if let decoded = try? decoder.decode(LocalVLMScreenAnalysis.self, from: bytes) { return decoded }
            guard model == cornerModel, let repaired = numericBoxes(bytes) else { return nil }
            return try? decoder.decode(LocalVLMScreenAnalysis.self, from: repaired)
        }
        if let decoded = decode(rawText) { return decoded }
        if let object = extractFirstJSONObjectSubstring(in: rawText), object != rawText,
            let decoded = decode(object)
        {
            return decoded
        }
        throw PaceMLXScreenAnalysisError.inferenceFailed(
            underlyingErrorDescription: "VLM output did not contain a parseable LocalVLMScreenAnalysis JSON object"
        )
    }

    nonisolated static func extractFirstJSONObjectSubstring(in text: String) -> String? {
        // Greedy match the first `{ ... }` pair that contains an
        // `"elements"` key. Sufficient because the schema starts with
        // that key by construction.
        guard let openBraceIndex = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        for currentIndex in text[openBraceIndex...].indices {
            let character = text[currentIndex]
            if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    return String(text[openBraceIndex...currentIndex])
                }
            }
        }
        return nil
    }

    #if canImport(MLXVLM)
        /// Decode the JPEG/PNG bytes into a `UserInput.Image`. The
        /// MLXVLM processor accepts CIImage / CGImage / URL — Pace
        /// hands us JPEG bytes from ScreenCaptureKit, so we go through
        /// CIImage which is the cheapest in-memory path.
        nonisolated static func makeUserInputImage(from imageBytes: Data) throws -> (UserInput.Image, Int, Int) {
            guard let nsImage = NSImage(data: imageBytes),
                let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
            else {
                throw PaceMLXScreenAnalysisError.unableToDecodeImageData
            }
            let ciImage = CIImage(cgImage: cgImage)
            return (.ciImage(ciImage), cgImage.width, cgImage.height)
        }

        /// Keep only the last vision model. Its weights must match the prompt and box format.
        private static var cachedModelContainer: (identifier: String, container: ModelContainer)?
        private static let modelLoadLock = NSLock()

        private static func sharedModelContainer(
            modelIdentifier: String,
            progressHandler: @Sendable @escaping (Progress) -> Void = { _ in }
        ) async throws -> ModelContainer {
            let cached = modelLoadLock.withLock { () -> ModelContainer? in
                guard cachedModelContainer?.identifier == modelIdentifier else {
                    // Drop the idle weights before loading another multi-GB model.
                    // In-flight calls retain their own container.
                    cachedModelContainer = nil
                    return nil
                }
                return cachedModelContainer?.container
            }
            if let cached { return cached }

            let factory = VLMModelFactory.shared
            let configuration = ModelConfiguration(id: modelIdentifier)
            let loaded = try await factory.loadContainer(
                from: PaceMLXHuggingFaceDownloader(),
                using: PaceMLXHuggingFaceTokenizerLoader(),
                configuration: configuration,
                progressHandler: progressHandler
            )

            modelLoadLock.withLock { cachedModelContainer = (modelIdentifier, loaded) }
            return loaded
        }
    #endif
}
