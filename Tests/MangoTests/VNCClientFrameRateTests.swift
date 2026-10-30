import XCTest
import Foundation
@testable import Mango

/// VNCClient.fps 滑动窗口统计的纯函数单测（不依赖真实 VNC 连接）。
final class VNCClientFrameRateTests: XCTestCase {
    func testEmptyReturnsZero() {
        XCTAssertEqual(VNCClient.fps(in: [], now: 0), 0)
    }

    func testSingleInsideWindow() {
        XCTAssertEqual(VNCClient.fps(in: [0.5], window: 1.0, now: 1.0), 1)
    }

    func testSingleOutsideWindow() {
        XCTAssertEqual(VNCClient.fps(in: [0.0], window: 1.0, now: 2.0), 0)
    }

    func testWindowBoundaryCountsInclusiveEdge() {
        // 窗口 [1.0, 2.0]：t=1.0 与 t=1.5 距 now 恰好/小于 1.0 在内，0.0 与 0.5 在外
        let ts: [CFAbsoluteTime] = [0.0, 0.5, 1.0, 1.5]
        XCTAssertEqual(VNCClient.fps(in: ts, window: 1.0, now: 2.0), 2)
    }

    func testNowAtExactlyWindowDistanceIncluded() {
        // now=1.0，窗口 1.0：t=0.0 距 now 恰好 1.0（<= 窗口），应计入
        let ts: [CFAbsoluteTime] = [0.0, 0.9, 1.0]
        XCTAssertEqual(VNCClient.fps(in: ts, window: 1.0, now: 1.0), 3)
    }

    func testCustomWindowWidth() {
        // 窗口 2.0，now=5.0 → 落在 [3.0,5.0]：3.0/4.0/5.0 在内，2.0 在外
        let ts: [CFAbsoluteTime] = [2.0, 3.0, 4.0, 5.0]
        XCTAssertEqual(VNCClient.fps(in: ts, window: 2.0, now: 5.0), 3)
    }
}
