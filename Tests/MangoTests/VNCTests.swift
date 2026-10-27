import XCTest
import AppKit
@testable import Mango

final class VNCTests: XCTestCase {
    func testClientSetPixelFormatIs20Bytes() {
        // RFB 规范：type(1) + pad(3) + 像素格式(16) = 20 字节。
        // 多 1 字节都会让 QEMU 把后续字节错位解析，画面永黑（实机踩坑）
        let data = RFB.clientSetPixelFormat()
        XCTAssertEqual(data.count, 20, "type1+pad3+format16，不得多补 pad")
        XCTAssertEqual(data.first, 0)
        XCTAssertEqual(data[data.startIndex + 4], 32)  // bitsPerPixel U8
        XCTAssertEqual(data[data.startIndex + 5], 24)  // depth U8
        XCTAssertEqual(data[data.startIndex + 19], 0)  // 最后一字节是 format 尾 pad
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

    func testKeyEventBytes() {        XCTAssertEqual(RFB.keyEvent(keysym: 0x61, down: true),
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

// MARK: - Data 索引陷阱回归（2026-10-27 实机崩溃：removeFirst 不重定基 → subdata 崩溃）

extension VNCTests {
    private func makeServerInitBytes() -> [UInt8] {
        // ServerInit：宽4 高2 + 像素格式16 + 名字 QEMU
        var bytes: [UInt8] = [0x00, 0x04, 0x00, 0x02]
        bytes += [32, 24, 0, 1, 0, 255, 0, 255, 0, 255, 16, 8, 0, 0, 0, 0] // 像素格式 16 字节
        bytes += [0x00, 0x00, 0x00, 0x04] // 名字长度
        bytes += Array("QEMU".utf8)
        return bytes
    }

    func testProcessBufferAdvancesThroughHandshakeWithoutCrash() {
        let client = VNCClient()
        var bytes: [UInt8] = Array("RFB 003.008\n".utf8) // 版本 12 字节
        bytes += [1, 1]                                   // securityTypes：1 个 None
        bytes += [0, 0, 0, 0]                             // securityResult 成功
        bytes += makeServerInitBytes()
        client.buffer = Data(bytes)

        client.processBuffer()

        XCTAssertEqual(client.phase, .updates, "完整握手应推进到帧循环")
        XCTAssertEqual(client.buffer.startIndex, 0, "消费后缓冲区必须重定基")
        XCTAssertTrue(client.buffer.isEmpty, "ServerInit 应被完整消费")
    }

    func testConsumeRebasesBufferIndices() {
        let client = VNCClient()
        client.buffer = Data(repeating: 0, count: 12) + Data([0xAB, 0xCD])
        client.consume(12)
        XCTAssertEqual(client.buffer.startIndex, 0, "消费后 startIndex 必须归零")
        XCTAssertEqual(Array(client.buffer), [0xAB, 0xCD])
    }
}

// MARK: - 帧解析回归（2026-10-27 实机：矩形头从未被解析，首帧渲染成全零黑屏）

extension VNCTests {
    func testFramebufferUpdateParsesRectAndRenders() {
        let client = VNCClient()
        var bytes: [UInt8] = Array("RFB 003.008\n".utf8) + [1, 1] + [0, 0, 0, 0] + makeServerInitBytes()
        // FramebufferUpdate 头：type0 pad nrect=1
        bytes += [0, 0, 0, 1]
        // 矩形头：x0 y0 w4 h2 enc Raw0
        bytes += [0, 0, 0, 0, 0, 4, 0, 2] + [0, 0, 0, 0]
        // 像素 BGRX × 8
        let pixel: [UInt8] = [0x10, 0x20, 0x30, 0xFF]
        for _ in 0..<(4 * 2) { bytes += pixel }
        client.buffer = Data(bytes)

        let exp = expectation(description: "onFrame")
        var received: CGImage?
        client.onFrame = { image in received = image; exp.fulfill() }
        client.processBuffer()
        wait(for: [exp], timeout: 2)

        XCTAssertEqual(client.phase, .updates)
        XCTAssertTrue(client.buffer.isEmpty)
        let image = try! XCTUnwrap(received)
        XCTAssertEqual(image.width, 4)
        XCTAssertEqual(image.height, 2)
    }

    func testFramebufferUpdateWithZeroRectsStillRenders() {
        let client = VNCClient()
        var bytes: [UInt8] = Array("RFB 003.008\n".utf8) + [1, 1] + [0, 0, 0, 0] + makeServerInitBytes()
        bytes += [0, 0, 0, 0] // nrect=0 的 update
        client.buffer = Data(bytes)

        let exp = expectation(description: "onFrame")
        client.onFrame = { _ in exp.fulfill() }
        client.processBuffer()
        wait(for: [exp], timeout: 2)
        XCTAssertTrue(client.buffer.isEmpty)
    }
}

// MARK: - 首帧竞态回归（2026-10-27 实机：首帧先于视图挂载被丢弃 → 静止画面永黑）

extension VNCTests {
    func testRenderedFrameIsCachedForLateViewAttach() {
        let client = VNCClient()
        var bytes: [UInt8] = Array("RFB 003.008\n".utf8) + [1, 1] + [0, 0, 0, 0] + makeServerInitBytes()
        bytes += [0, 0, 0, 1]                              // FramebufferUpdate nrect=1
        bytes += [0, 0, 0, 0, 0, 4, 0, 2] + [0, 0, 0, 0]   // 矩形头 Raw 4x2
        let pixel: [UInt8] = [0x10, 0x20, 0x30, 0xFF]
        for _ in 0..<(4 * 2) { bytes += pixel }
        client.buffer = Data(bytes)

        let exp = expectation(description: "onFrame")
        client.onFrame = { _ in exp.fulfill() }
        client.processBuffer()
        wait(for: [exp], timeout: 2)

        XCTAssertNotNil(client.cachedFrame, "帧必须缓存，供晚挂载的视图 replayAndRefresh 补投")
    }
}

// MARK: - 通道顺序回归（2026-10-27 实机：百度蓝按钮变红 = R/B 互换）

extension VNCTests {
    func testMakeImageMapsWireBGRXCorrectly() throws {
        // 线上字节流 B,G,R,X：纯蓝 = B 通道 255
        let bluePixel: [UInt8] = [255, 0, 0, 0]
        let image = try XCTUnwrap(VNCClient.makeImage(from: bluePixel, width: 1, height: 1),
                                  "makeImage 不应失败")
        let rep = NSBitmapImageRep(cgImage: image)
        let color = try XCTUnwrap(rep.colorAt(x: 0, y: 0))
        XCTAssertEqual(color.redComponent, 0, accuracy: 0.01, "wire B255 不得渲染出红色（红蓝互换回归）")
        XCTAssertEqual(color.blueComponent, 1, accuracy: 0.01, "wire B255 必须渲染成蓝色")

        // 纯红 = wire 字节 2
        let redPixel: [UInt8] = [0, 0, 255, 0]
        let redImage = try XCTUnwrap(VNCClient.makeImage(from: redPixel, width: 1, height: 1))
        let redRep = NSBitmapImageRep(cgImage: redImage)
        let redColor = try XCTUnwrap(redRep.colorAt(x: 0, y: 0))
        XCTAssertEqual(redColor.redComponent, 1, accuracy: 0.01, "wire R255 必须渲染成红色")
        XCTAssertEqual(redColor.blueComponent, 0, accuracy: 0.01)
    }
}
