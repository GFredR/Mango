import XCTest
@testable import Mango

final class VNCTests: XCTestCase {
    func testClientSetPixelFormatIs20Bytes() {
        let data = RFB.clientSetPixelFormat()
        XCTAssertEqual(data.count, 23, "type1+pad3+format16+pad3")
        XCTAssertEqual(data.first, 0)
        XCTAssertEqual(data[data.startIndex + 4], 32)  // bitsPerPixel U8
        XCTAssertEqual(data[data.startIndex + 5], 24)  // depth U8
    }

    func testClientSetEncodingsRequestsRawOnly() {
        let data = RFB.clientSetEncodings()
        XCTAssertEqual(data.count, 8)
        XCTAssertEqual(data[data.startIndex + 6], 0) // Raw 编号低位
    }

    func testFramebufferUpdateRequestShape() {
        let data = RFB.framebufferUpdateRequest(incremental: true, width: 1280, height: 720)
        XCTAssertEqual(data.count, 10)
        XCTAssertEqual(data[data.startIndex + 1], 1)
    }

    func testPointerEventBytes() {
        XCTAssertEqual(RFB.pointerEvent(x: 100, y: 200, buttonMask: 1),
                       Data([5, 1, 0, 100, 0, 200]))
    }

    func testKeyEventBytes() {
        XCTAssertEqual(RFB.keyEvent(keysym: 0x61, down: true),
                       Data([4, 1, 0, 0, 0, 0, 0, 0x61]))
        XCTAssertEqual(RFB.keyEvent(keysym: 0x61, down: false),
                       Data([4, 0, 0, 0, 0, 0, 0, 0x61]))
    }

    func testParseServerInitRoundTrip() {
        var data = Data([0, 64, 0, 32])                          // 64x32
        data.append(contentsOf: [UInt8](repeating: 0, count: 16)) // pixel format
        data.append(contentsOf: [0, 0, 0, 4])                    // name 长度
        data.append(contentsOf: Array("QEMU".utf8))
        guard let (info, consumed) = RFB.parseServerInit(data, at: 0) else {
            return XCTFail("应能解析")
        }
        XCTAssertEqual(info.width, 64)
        XCTAssertEqual(info.height, 32)
        XCTAssertEqual(info.name, "QEMU")
        XCTAssertEqual(consumed, 28)
    }

    func testParseRectHeader() {
        let data = Data([0, 10, 0, 20, 0, 8, 0, 4, 0, 0, 0, 0])
        guard let (rect, consumed) = RFB.parseRectHeader(data, at: 0) else {
            return XCTFail("应能解析")
        }
        XCTAssertEqual(rect.x, 10)
        XCTAssertEqual(rect.y, 20)
        XCTAssertEqual(rect.w, 8)
        XCTAssertEqual(rect.h, 4)
        XCTAssertEqual(rect.encoding, 0)
        XCTAssertEqual(consumed, 12)
    }

    func testMakeImageFromRawPixels() {
        // 1x2 像素：黑 + 白（BGRX 小端，X 字节占位）
        let pixels: [UInt8] = [0, 0, 0, 255, 255, 255, 255, 255]
        guard let image = VNCClient.makeImage(from: pixels, width: 1, height: 2) else {
            return XCTFail("应能生成 CGImage")
        }
        XCTAssertEqual(image.width, 1)
        XCTAssertEqual(image.height, 2)
    }

    func testKeysymSpecialKeys() {
        XCTAssertEqual(KeysymMap.keysym(keyCode: 36, characters: "\r"), 0xFF0D)
        XCTAssertEqual(KeysymMap.keysym(keyCode: 123, characters: nil), 0xFF51)
        XCTAssertEqual(KeysymMap.keysym(keyCode: 49, characters: " "), 0x20)
    }

    func testKeysymASCIIFallback() {
        XCTAssertEqual(KeysymMap.keysym(keyCode: 0, characters: "a"), 0x61)
        XCTAssertEqual(KeysymMap.keysym(keyCode: 0, characters: "A"), 0x41)
        XCTAssertNil(KeysymMap.keysym(keyCode: 0, characters: "你好"))
    }

    func testAspectFitMapper() {
        let rect = AspectFitMapper.fittedRect(content: CGSize(width: 100, height: 50),
                                              in: CGSize(width: 200, height: 200))
        XCTAssertEqual(rect?.width ?? -1, 200, accuracy: 0.001)
        XCTAssertEqual(rect?.height ?? -1, 100, accuracy: 0.001)
        XCTAssertEqual(rect?.minX ?? -1, 0, accuracy: 0.001)
        XCTAssertEqual(rect?.minY ?? -1, 50, accuracy: 0.001)

        let guest = AspectFitMapper.guestCoordinates(point: CGPoint(x: 100, y: 100),
                                                     in: CGSize(width: 200, height: 200),
                                                     guest: CGSize(width: 100, height: 50))
        XCTAssertEqual(guest?.x ?? -1, 50, accuracy: 0.001)
        XCTAssertEqual(guest?.y ?? -1, 25, accuracy: 0.001)
        // 信箱黑边内 → nil
        XCTAssertNil(AspectFitMapper.guestCoordinates(point: CGPoint(x: 0, y: 0),
                                                      in: CGSize(width: 200, height: 200),
                                                      guest: CGSize(width: 100, height: 50)))
    }
}
