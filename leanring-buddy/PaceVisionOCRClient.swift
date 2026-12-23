//
//  PaceVisionOCRClient.swift
//  leanring-buddy
//
//  Thin async wrapper around Apple's Vision-framework text recogniser
//  (`VNRecognizeTextRequest`). Native, on-device, ~50-200 ms per
//  screenshot. The VLM tells us "what kind of element this is and
//  where"; Vision tells us "the exact text inside it." Running both
//  in parallel and merging by bbox overlap gives us better text
//  fidelity than either VLM model could on its own.
//

import AppKit
import CoreGraphics
import CryptoKit
import Foundation
import Vision

/// One block of text Vision detected, with its position in screenshot
/// pixel coordinates (top-left origin, x-right / y-down — matches the
/// coordinate space the VLM uses, so the merge step doesn't need to
/// flip axes).
nonisolated struct RecognizedTextBox: Hashable, Sendable {
    let text: String
    /// `[x, y, width, height]` in screenshot pixels.
    let pixelBoundingBox: [Int]
}

final class PaceVisionOCRClient {
    private let recognizeTextOperation: (@Sendable (Data, Int, Int) async throws -> [RecognizedTextBox])?

    /// `accurate` runs the Vision OCR's heavier neural model — slower
    /// (~150-250 ms on a busy screenshot) but markedly better at small
    /// text and code. `fast` (~30-70 ms) misses small text and is too
    /// lossy for our use case. For voice-Q&A latency, accurate fits
    /// inside the user's natural speech window so we use it.
    private let recognitionLevel: VNRequestTextRecognitionLevel = .accurate

    /// Recognition languages Vision should bias toward, derived from
    /// the user's `Locale.preferredLanguages` and intersected with the
    /// tags Vision supports on this OS. Stolen from auge — gives
    /// non-English UIs first-class OCR instead of mis-recognising
    /// umlauts/CJK as garbled ASCII. Computed once at init (Vision's
    /// supported-language query is the slow part), then handed to
    /// every request.
    private let resolvedRecognitionLanguages: [String]

    init(
        recognizeTextOperation: (@Sendable (Data, Int, Int) async throws -> [RecognizedTextBox])? = nil
    ) {
        self.recognizeTextOperation = recognizeTextOperation
        if recognizeTextOperation != nil {
            self.resolvedRecognitionLanguages = []
            return
        }
        let supportedTagsFromVision: [String]
        do {
            // Default revision picks the current OS's best model. We
            // bias by `recognitionLevel` so the supported-set matches
            // what Vision will actually use at request time.
            let probeRequest = VNRecognizeTextRequest()
            probeRequest.recognitionLevel = .accurate
            supportedTagsFromVision = try probeRequest.supportedRecognitionLanguages()
        } catch {
            print("⚠️  Vision supported-language query failed: \(error). Falling back to en-US only.")
            supportedTagsFromVision = ["en-US"]
        }
        self.resolvedRecognitionLanguages = PaceVisionOCRLanguageResolver.resolveRecognitionLanguages(
            preferredLanguagesFromLocale: Locale.preferredLanguages,
            supportedLanguagesFromVision: supportedTagsFromVision
        )
        print("👁️  OCR recognition languages: \(resolvedRecognitionLanguages.joined(separator: ", "))")
    }

    private struct Frame: Equatable {
        let digest: SHA256.Digest
        let width: Int
        let height: Int
    }

    @MainActor private var lastRead: (frame: Frame, boxes: [RecognizedTextBox], expires: ContinuousClock.Instant)?
    @MainActor private var readGeneration = 0
    @MainActor private var startedModelWarmup = false

    // Exercise the accurate recognizer without capturing a screen or populating the frame cache.
    @MainActor
    func warmModelIfEnabled(_ enabled: Bool) -> Task<Void, Never>? {
        guard enabled, !startedModelWarmup,
            recognizeTextOperation != nil
                || ProcessInfo.processInfo.thermalState.rawValue < ProcessInfo.ThermalState.serious.rawValue,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 480, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
            let context = NSGraphicsContext(bitmapImageRep: bitmap)
        else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: 480, height: 120).fill()
        ("Open Downloads" as NSString).draw(
            at: NSPoint(x: 30, y: 44),
            withAttributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor.black])
        NSGraphicsContext.restoreGraphicsState()
        guard let sample = bitmap.representation(using: .png, properties: [:]) else { return nil }
        startedModelWarmup = true
        return Task(priority: .utility) {
            let start = ContinuousClock.now
            do {
                _ = try await performTextRecognition(
                    in: sample, screenshotWidthInPixels: 480, screenshotHeightInPixels: 120)
                print("Vision model prepared in \(start.duration(to: .now))")
            } catch {
                startedModelWarmup = false
                print("Vision warmup unavailable. Normal recognition will retry.")
            }
        }
    }
    @MainActor private var expiration: Task<Void, Never>?

    @MainActor
    func clearRecognizedText() {
        readGeneration &+= 1
        expiration?.cancel()
        expiration = nil
        lastRead = nil
    }

    /// Recognise text in a screenshot. JPEG (or PNG) bytes go in,
    /// the list of detected text + bboxes comes out. Throws on hard
    /// decoder errors; an empty result on a blank screen is normal.
    @MainActor
    func recognizeText(
        in screenshotImageData: Data,
        screenshotWidthInPixels: Int,
        screenshotHeightInPixels: Int
    ) async throws -> [RecognizedTextBox] {
        try await PaceScreenReadActivity.shared.whileReading {
            try Task.checkCancellation()
            let frame = Frame(
                digest: SHA256.hash(data: screenshotImageData), width: screenshotWidthInPixels,
                height: screenshotHeightInPixels)
            if let lastRead, lastRead.frame == frame, ContinuousClock.now < lastRead.expires {
                return lastRead.boxes
            }
            clearRecognizedText()
            let generation = readGeneration
            let boxes = try await performTextRecognition(
                in: screenshotImageData,
                screenshotWidthInPixels: screenshotWidthInPixels,
                screenshotHeightInPixels: screenshotHeightInPixels)
            try Task.checkCancellation()
            // A different capture or a privacy change supersedes an in-flight recognition.
            guard generation == readGeneration else { return boxes }
            let expires = ContinuousClock.now.advanced(by: .seconds(5))
            lastRead = (frame, boxes, expires)
            expiration = Task { @MainActor [weak self] in
                try? await Task.sleep(until: expires, clock: .continuous)
                guard !Task.isCancelled, let self, self.readGeneration == generation else { return }
                self.clearRecognizedText()
            }
            return boxes
        }
    }

    private func performTextRecognition(
        in screenshotImageData: Data,
        screenshotWidthInPixels: Int,
        screenshotHeightInPixels: Int
    ) async throws -> [RecognizedTextBox] {
        if let recognizeTextOperation {
            return try await recognizeTextOperation(
                screenshotImageData, screenshotWidthInPixels, screenshotHeightInPixels
            )
        }
        let cancellation = RecognitionCancellation()
        let task = Task.detached(priority: .userInitiated) { [recognitionLevel, resolvedRecognitionLanguages] in
            try Task.checkCancellation()
            let request = VNRecognizeTextRequest()
            cancellation.install(request)
            defer { cancellation.clear() }
            request.recognitionLevel = recognitionLevel
            request.usesLanguageCorrection = true
            request.recognitionLanguages = resolvedRecognitionLanguages
            if #available(macOS 13.0, *) { request.automaticallyDetectsLanguage = true }
            let handler = VNImageRequestHandler(data: screenshotImageData, options: [:])
            try handler.perform([request])
            try Task.checkCancellation()
            let observations = request.results ?? []
            let recognizedBoxes: [RecognizedTextBox] = observations.compactMap { observation in
                guard let topCandidate = observation.topCandidates(1).first else {
                    return nil
                }
                let trimmedText = topCandidate.string
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedText.isEmpty else { return nil }

                // Vision normalised bbox: (0,0) is BOTTOM-left, y
                // grows up, all values in [0, 1]. Convert to
                // screenshot pixel coords with top-left origin so
                // it matches the VLM's coordinate space.
                let normalisedRect = observation.boundingBox
                let pixelX = Int(normalisedRect.origin.x * CGFloat(screenshotWidthInPixels))
                let pixelW = Int(normalisedRect.size.width * CGFloat(screenshotWidthInPixels))
                let pixelH = Int(normalisedRect.size.height * CGFloat(screenshotHeightInPixels))
                // Flip Y: top-left = imageHeight - (normalisedY + normalisedHeight) * imageHeight
                let pixelY = Int(
                    (1.0 - normalisedRect.origin.y - normalisedRect.size.height)
                        * CGFloat(screenshotHeightInPixels)
                )

                // NFC-normalise each box so downstream string
                // matching compares apples to apples (composed
                // diacritics vs. decomposed). Cheap to do once
                // here; expensive to debug later when "é" looks
                // identical but compares unequal.
                return RecognizedTextBox(
                    text: PaceOCRPostProcessor.normalizeUnicodeForOCRComparison(trimmedText),
                    pixelBoundingBox: [pixelX, pixelY, pixelW, pixelH]
                )
            }

            return recognizedBoxes
        }
        return try await withTaskCancellationHandler {
            let result = try await task.value
            try Task.checkCancellation()
            return result
        } onCancel: {
            cancellation.cancel()
            task.cancel()
        }
    }
}

private final class RecognitionCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var request: VNRecognizeTextRequest?
    private var isCancelled = false

    func install(_ request: VNRecognizeTextRequest) {
        lock.lock()
        self.request = request
        let shouldCancel = isCancelled
        lock.unlock()
        if shouldCancel { request.cancel() }
    }

    func cancel() {
        lock.lock()
        isCancelled = true
        let pendingRequest = request
        lock.unlock()
        pendingRequest?.cancel()
    }

    func clear() {
        lock.lock()
        request = nil
        lock.unlock()
    }
}

// MARK: - Merge with VLM

enum PaceScreenContextMerger {
    /// Enrich a VLM screen analysis with verbatim OCR text. For each
    /// VLM element with a valid bbox, we look up the OCR boxes that
    /// fall inside it (or overlap > 50%) and replace the element's
    /// `text` field with the concatenated OCR text. Falls back to the
    /// VLM's own text when no OCR box overlaps (e.g. icons, images).
    // Pure value-type transform with no actor-bound state, so it stays
    // nonisolated and can be called from background task groups and tests.
    nonisolated static func enrich(
        vlmAnalysis: LocalVLMScreenAnalysis,
        with ocrBoxes: [RecognizedTextBox]
    ) -> LocalVLMScreenAnalysis {
        guard !ocrBoxes.isEmpty else { return vlmAnalysis }

        let enrichedElements = vlmAnalysis.elements.map { vlmElement -> LocalVLMScreenElement in
            guard vlmElement.bbox.count == 4 else { return vlmElement }

            let elementRect = CGRect(
                x: vlmElement.bbox[0],
                y: vlmElement.bbox[1],
                width: vlmElement.bbox[2],
                height: vlmElement.bbox[3]
            )
            // Skip degenerate rects (width or height ≤ 0). Without this
            // the contains/intersects checks below behave unpredictably.
            guard elementRect.width > 0, elementRect.height > 0 else { return vlmElement }

            let overlappingOCRTexts = ocrBoxes.compactMap { ocrBox -> (String, CGFloat)? in
                guard ocrBox.pixelBoundingBox.count == 4 else { return nil }
                let ocrRect = CGRect(
                    x: ocrBox.pixelBoundingBox[0],
                    y: ocrBox.pixelBoundingBox[1],
                    width: ocrBox.pixelBoundingBox[2],
                    height: ocrBox.pixelBoundingBox[3]
                )
                let overlapFraction = overlapFraction(of: ocrRect, within: elementRect)
                guard overlapFraction > 0.5 else { return nil }
                // Sort by top-then-left so multi-line element text reads
                // in natural reading order, not random Vision order.
                return (ocrBox.text, ocrRect.minY * 10000 + ocrRect.minX)
            }

            guard !overlappingOCRTexts.isEmpty else { return vlmElement }

            // Top-to-bottom-then-left-to-right reading order, then
            // dehyphenated join — soft-wrap hyphens at end-of-line
            // collapse into the next line so a wrapped paragraph reads
            // as one sentence instead of "exam- ple sentence".
            let orderedSingleLineTexts = overlappingOCRTexts
                .sorted { $0.1 < $1.1 }
                .map { $0.0 }
            let orderedText = PaceOCRPostProcessor.joinSingleLineTextsDehyphenated(orderedSingleLineTexts)

            return LocalVLMScreenElement(
                label: vlmElement.label,
                role: vlmElement.role,
                bbox: vlmElement.bbox,
                text: orderedText
            )
        }

        // Append any OCR boxes that didn't fall inside ANY VLM element
        // as standalone "static_text" entries — so the planner can see
        // text the VLM missed entirely (small text, code in margins).
        let elementRectsForOverlapTest = vlmAnalysis.elements.compactMap { vlmElement -> CGRect? in
            guard vlmElement.bbox.count == 4 else { return nil }
            return CGRect(
                x: vlmElement.bbox[0], y: vlmElement.bbox[1],
                width: vlmElement.bbox[2], height: vlmElement.bbox[3]
            )
        }

        let orphanOCRElements: [LocalVLMScreenElement] = ocrBoxes.compactMap { ocrBox in
            guard ocrBox.pixelBoundingBox.count == 4 else { return nil }
            let ocrRect = CGRect(
                x: ocrBox.pixelBoundingBox[0], y: ocrBox.pixelBoundingBox[1],
                width: ocrBox.pixelBoundingBox[2], height: ocrBox.pixelBoundingBox[3]
            )
            let isAlreadyCovered = elementRectsForOverlapTest.contains { vlmRect in
                overlapFraction(of: ocrRect, within: vlmRect) > 0.5
            }
            guard !isAlreadyCovered else { return nil }
            return LocalVLMScreenElement(
                label: String(ocrBox.text.prefix(40)),
                role: "static_text",
                bbox: ocrBox.pixelBoundingBox,
                text: ocrBox.text
            )
        }

        // Cap the orphan list so a noisy page doesn't blow the prompt.
        // 30 extras is plenty of additional verbatim text without
        // overwhelming the element list.
        let cappedOrphans = Array(orphanOCRElements.prefix(30))

        return LocalVLMScreenAnalysis(
            elements: enrichedElements + cappedOrphans,
            description: vlmAnalysis.description
        )
    }

    /// Fraction of `inner`'s area that falls inside `container`. Used
    /// as the matching threshold so a tiny OCR box inside a large
    /// element counts as "this text belongs to that element" while a
    /// partial overlap doesn't.
    nonisolated private static func overlapFraction(of inner: CGRect, within container: CGRect) -> CGFloat {
        let intersection = inner.intersection(container)
        guard !intersection.isNull, inner.width > 0, inner.height > 0 else { return 0 }
        let innerArea = inner.width * inner.height
        let intersectionArea = intersection.width * intersection.height
        return intersectionArea / innerArea
    }
}
