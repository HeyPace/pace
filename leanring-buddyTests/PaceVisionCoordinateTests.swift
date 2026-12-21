import Foundation
import Testing

@testable import Pace

struct PaceVisionCoordinateTests {
    private typealias Client = PaceMLXScreenAnalysisClient
    private let model = "mlx-community/Qwen3-VL-4B-Instruct-4bit"

    private func sample(_ box: [Int]) -> LocalVLMScreenAnalysis {
        LocalVLMScreenAnalysis(
            elements: [LocalVLMScreenElement(label: "Save", role: "button", bbox: box, text: "Save")],
            description: "Editor")
    }

    @Test func qwenCornersBecomePixelsAtOriginalResolution() throws {
        #expect(Client.instruction(for: model).contains("<left>,<top>,<right>,<bottom>"))
        let result = try Client.pixelAnalysis(sample([55, 62, 457, 317]), model: model, width: 1120, height: 672)
        let element = try #require(result.elements.first)
        #expect(element.bbox == [61, 41, 451, 173])
        #expect(element.label == "Save" && element.role == "button" && element.text == "Save")
        #expect(result.description == "Editor")
    }

    @Test func portraitEdgesAndTinyBoxesRoundOutward() throws {
        let full = try Client.pixelAnalysis(sample([0, 0, 1000, 1000]), model: model, width: 333, height: 881)
        #expect(full.elements.first?.bbox == [0, 0, 333, 881])
        let tiny = try Client.pixelAnalysis(sample([999, 999, 1000, 1000]), model: model, width: 333, height: 881)
        #expect(tiny.elements.first?.bbox == [332, 880, 1, 1])
    }

    @Test func rejectInvalidGeometryInsteadOfGuessing() {
        for box in [
            [1, 2], [1, 2, 3, 4, 5], [1, 1, 1, 4], [1, 3, 4, 2], [-1, 0, 90, 90], [0, 0, 1001, 2], [3, 0, 2, 4],
            [0, 2, 3, 2],
        ] {
            #expect(throws: PaceMLXScreenAnalysisError.self) {
                try Client.pixelAnalysis(sample(box), model: model, width: 1280, height: 720)
            }
        }
    }

    @Test func decodedMixedBoxesFailTogether() throws {
        let prompt = Client.instruction(for: model)
        #expect(prompt.contains("four unquoted integers"))
        #expect(prompt.contains("0–1000"))
        #expect(prompt.contains("A filled rounded control with a text label is a button."))
        #expect(!prompt.contains("screen pixels"))
        let message =
            #"{"elements":[{"label":"A","role":"button","bbox":[0,0,500,500]},{"label":"PrivateLabel","text":"PrivateText","role":"button","bbox":[300,100,300,150]}]}"#
        let mixed = try Client.parseVLMResponseToScreenAnalysis(message)
        do {
            _ = try Client.pixelAnalysis(mixed, model: model, width: 800, height: 600)
            Issue.record("Accepted mixed invalid geometry")
        } catch let error as PaceMLXScreenAnalysisError {
            #expect(!error.localizedDescription.contains("PrivateLabel"))
            #expect(!error.localizedDescription.contains("PrivateText"))
        }
        let valid = try Client.parseVLMResponseToScreenAnalysis(
            message.replacingOccurrences(of: "300,150", with: "400,150"))
        let mapped = try Client.pixelAnalysis(valid, model: model, width: 800, height: 600)
        #expect(mapped.elements.map { $0.bbox } == [[0, 0, 400, 300], [240, 60, 80, 30]])
    }

    @Test func invalidImageDimensionsEvenWithoutElements() {
        let empty = LocalVLMScreenAnalysis(elements: [], description: "")
        for (width, height) in [(0, 1), (1, -1), (Int.max, 10)] {
            #expect(throws: PaceMLXScreenAnalysisError.self) {
                try Client.pixelAnalysis(empty, model: model, width: width, height: height)
            }
        }
    }

    @Test func quotedCoordinateIsOnlyAcceptedForBundledQwen() throws {
        let json = #"{"elements":[{"label":"684","role":"button","bbox":["684",774,958,926]}]}"#
        let decoded = try Client.parseVLMResponseToScreenAnalysis(json, model: model)
        let wrapped = try Client.parseVLMResponseToScreenAnalysis("Output: " + json + " Done", model: model)
        #expect(wrapped.elements.first?.bbox == [684, 774, 958, 926])
        let mapped = try Client.pixelAnalysis(decoded, model: model, width: 1280, height: 800)
        #expect(mapped.elements.first?.label == "684")
        #expect(mapped.elements.first?.bbox == [875, 619, 352, 122])
        #expect(throws: PaceMLXScreenAnalysisError.self) {
            try Client.parseVLMResponseToScreenAnalysis(json, model: "other")
        }
        for invalid in ["-1", "1001", "42px", "1.0", "4,5", "", "1e2"] {
            #expect(throws: PaceMLXScreenAnalysisError.self) {
                try Client.parseVLMResponseToScreenAnalysis(
                    json.replacingOccurrences(of: "684", with: invalid), model: model)
            }
        }
    }

    @Test func customModelsKeepTheirPixelContract() throws {
        let other = model + "-custom"
        #expect(Client.instruction(for: other).contains("<x>,<y>,<w>,<h>"))
        let result = try Client.pixelAnalysis(sample([55, 62, 457, 317]), model: other, width: 1120, height: 672)
        #expect(result.elements.first?.bbox == [55, 62, 457, 317])
    }
}
