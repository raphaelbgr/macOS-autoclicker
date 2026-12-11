import CoreGraphics
import XCTest

final class RecognizerTests: XCTestCase {
    // MARK: SSIM

    func testSSIMIdenticalImagesScoreOneAndMatch() {
        let a = TestImages.pattern(300, 200, seed: 1)
        let r = ScreenRecognizer.matchSSIM(capture: a, reference: a, threshold: 0.99)
        XCTAssertEqual(r.similarity, 1.0, accuracy: 0.001)
        XCTAssertTrue(r.isMatch)
        XCTAssertEqual(r.method, .ssim)
    }

    func testSSIMDifferentImagesScoreLowAndDoNotMatch() {
        let a = TestImages.pattern(300, 200, seed: 1)
        let b = TestImages.pattern(300, 200, seed: 99)
        let r = ScreenRecognizer.matchSSIM(capture: a, reference: b, threshold: 0.85)
        XCTAssertLessThan(r.similarity, 0.6)
        XCTAssertFalse(r.isMatch)
    }

    func testSSIMBlackVsWhiteIsNearZero() {
        let r = ScreenRecognizer.matchSSIM(capture: TestImages.solid(100, 100, gray: 0),
                                           reference: TestImages.solid(100, 100, gray: 1), threshold: 0.5)
        XCTAssertLessThan(r.similarity, 0.05)
        XCTAssertFalse(r.isMatch)
    }

    func testSSIMThresholdBoundaryDecidesMatch() {
        let a = TestImages.pattern(300, 200, seed: 1)
        let b = TestImages.pattern(300, 200, seed: 2)
        let s = ScreenRecognizer.matchSSIM(capture: a, reference: b, threshold: 0).similarity
        XCTAssertTrue(ScreenRecognizer.matchSSIM(capture: a, reference: b, threshold: s - 0.001).isMatch)
        XCTAssertFalse(ScreenRecognizer.matchSSIM(capture: a, reference: b, threshold: s + 0.001).isMatch)
    }

    func testSSIMToleratesRetinaScaleDifference() {
        // Reference captured at 1x, live capture at 2x of the same content.
        let ref = TestImages.pattern(200, 150, seed: 7)
        let big = TestImages.draw(400, 300) { ctx in
            ctx.interpolationQuality = .high
            ctx.draw(ref, in: CGRect(x: 0, y: 0, width: 400, height: 300))
        }
        let r = ScreenRecognizer.matchSSIM(capture: big, reference: ref, threshold: 0.85)
        XCTAssertGreaterThan(r.similarity, 0.9)
        XCTAssertTrue(r.isMatch)
    }

    func testSSIMDetectsSmallLocalChange() {
        let a = TestImages.pattern(300, 200, seed: 4)
        let b = TestImages.draw(300, 200) { ctx in
            ctx.draw(a, in: CGRect(x: 0, y: 0, width: 300, height: 200))
            ctx.setFillColor(CGColor(gray: 0.5, alpha: 1))
            ctx.fill(CGRect(x: 100, y: 60, width: 100, height: 80))   // big gray patch
        }
        let r = ScreenRecognizer.matchSSIM(capture: b, reference: a, threshold: 0.99)
        XCTAssertLessThan(r.similarity, 0.99)
        XCTAssertGreaterThan(r.similarity, 0.5)
    }

    // MARK: featurePrint

    func testFeaturePrintIdenticalVsDifferent() {
        ScreenRecognizer.clearCache()
        let a = TestImages.pattern(300, 300, seed: 1)
        let b = TestImages.pattern(300, 300, seed: 50)
        let same = ScreenRecognizer.matchFeaturePrint(capture: a, reference: a, threshold: 0.9, cacheKey: UUID())
        XCTAssertEqual(same.similarity, 1.0, accuracy: 0.001)
        XCTAssertTrue(same.isMatch)
        let diff = ScreenRecognizer.matchFeaturePrint(capture: b, reference: a, threshold: 0.9, cacheKey: UUID())
        XCTAssertLessThan(diff.similarity, same.similarity)
        XCTAssertFalse(diff.isMatch)
        XCTAssertEqual(diff.method, .featurePrint)
    }

    func testFeaturePrintCacheKeysAreIsolatedPerAction() {
        ScreenRecognizer.clearCache()
        // Several actions, each with its own reference. Every action matched
        // against its own reference must score 1.0 - never against another
        // action's cached embedding.
        let refs = (0..<12).map { TestImages.pattern(200, 200, seed: $0 * 17 + 1) }
        let ids = refs.map { _ in UUID() }
        for (i, ref) in refs.enumerated() {
            let r = ScreenRecognizer.matchFeaturePrint(capture: ref, reference: ref, threshold: 0.9, cacheKey: ids[i])
            XCTAssertEqual(r.similarity, 1.0, accuracy: 0.001, "action \(i) was compared against another action's cached reference")
        }
    }

    // MARK: OCR

    func testOCRReadsRenderedText() {
        let img = TestImages.text("Start Game")
        let words = OCRMatcher.recognizeText(in: img).joined(separator: " ").lowercased()
        XCTAssertTrue(words.contains("start") && words.contains("game"), "OCR saw: \(words)")
    }

    func testOCRPatternMatchingIsCaseInsensitiveOrLogicAndReportsPattern() {
        let img = TestImages.text("Continue Playing")
        let hit = OCRMatcher.textMatchesAny(in: img, patterns: ["nothing here", "CONTINUE"])
        XCTAssertTrue(hit.matched)
        XCTAssertEqual(hit.matchedPattern, "CONTINUE")
        let miss = OCRMatcher.textMatchesAny(in: img, patterns: ["zebra", "  "])
        XCTAssertFalse(miss.matched)
        XCTAssertNil(miss.matchedPattern)
        XCTAssertFalse(OCRMatcher.textMatchesAny(in: img, patterns: []).matched)
    }

    func testOCROnBlankImageFindsNothing() {
        let r = OCRMatcher.textMatchesAny(in: TestImages.solid(300, 200, gray: 1), patterns: ["a"])
        XCTAssertFalse(r.matched)
    }
}
