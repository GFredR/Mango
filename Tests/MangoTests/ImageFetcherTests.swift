import XCTest
@testable import Mango

final class ImageFetcherTests: XCTestCase {
    // MARK: - clampFraction

    func testClampFractionNormalValue() {
        XCTAssertEqual(ImageFetcher.clampFraction(0.42), 0.42, accuracy: 1e-9)
    }

    func testClampFractionBelowZero() {
        XCTAssertEqual(ImageFetcher.clampFraction(-1), 0)
    }

    func testClampFractionAboveOne() {
        XCTAssertEqual(ImageFetcher.clampFraction(1.5), 1)
    }

    func testClampFractionNaNIsZero() {
        XCTAssertEqual(ImageFetcher.clampFraction(Double.nan), 0)
    }

    func testClampFractionInfinityIsOne() {
        XCTAssertEqual(ImageFetcher.clampFraction(.infinity), 1)
    }

    // MARK: - State.isBusy

    func testIdleIsNotBusy() {
        XCTAssertFalse(ImageFetcher.State.idle.isBusy)
    }

    func testDownloadingIsBusy() {
        XCTAssertTrue(ImageFetcher.State.downloading(fraction: 0).isBusy)
    }

    func testFinishedIsNotBusy() {
        XCTAssertFalse(ImageFetcher.State.finished.isBusy)
    }

    func testFailedIsNotBusy() {
        XCTAssertFalse(ImageFetcher.State.failed("x").isBusy)
    }

    // MARK: - 镜像目录条目完整性

    func testRecommendedImageUsesHTTPS() {
        XCTAssertEqual(ImageCatalog.androidX86_9_0_r2.url.scheme, "https")
    }

    func testRecommendedImageNameHasISOExtension() {
        let name = ImageCatalog.androidX86_9_0_r2.name
        XCTAssertEqual((name as NSString).pathExtension, "iso")
    }

    func testRecommendedImageSizePlausible() {
        XCTAssertGreaterThanOrEqual(
            ImageCatalog.androidX86_9_0_r2.expectedBytes,
            ImageValidation.minimumPlausibleBytes
        )
    }

    func testRecommendedImageSizeMatchesSourceForge() {
        // 2026-10-27 HEAD 实测 Content-Length
        XCTAssertEqual(ImageCatalog.androidX86_9_0_r2.expectedBytes, 965_738_496)
    }
}
