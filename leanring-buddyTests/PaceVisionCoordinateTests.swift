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
        for box in [[1, 2], [-1, 0, 90, 90], [0, 0, 1001, 2], [3, 0, 2, 4], [0, 2, 3, 2]] {
            #expect(throws: PaceMLXScreenAnalysisError.self) {
                try Client.pixelAnalysis(sample(box), model: model, width: 1280, height: 720)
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
