import XCTest
@testable import Mango

final class BlissTemplateTests: XCTestCase {
    private var workDir: URL!

    override func setUpWithError() throws {
        workDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("bliss-template-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: workDir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: workDir)
    }

    private func writeManifest(_ json: String, to dir: URL? = nil) throws -> URL {
        let target: URL = dir ?? workDir
        let url = target.appendingPathComponent("manifest.json")
        try json.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private let validManifestJSON = """
    {
      "format": 1,
      "name": "Bliss OS 16.9.7 (Android 13) 模板盘",
      "system": "bliss13",
      "srcPath": "/android-2024-10-11",
      "files": {
        "bliss13-template-v1.qcow2": "ef1b0f559e4f0e2362240331bcffff01c58ac0728c37dbea4694e0a60034268b",
        "kernel": "ea95ba0f54fd67754fd4402b1aef14282fd21b9773267bbb6629824d3c656f98",
        "initrd.img": "f350030b9056d550daa9ea3a96ab0d91c7115c1052699fdfe0a500f0fc27ba23"
      }
    }
    """

    // MARK: - Manifest 解码与校验

    func testManifestDecodeValid() throws {
        let url = try writeManifest(validManifestJSON)
        let manifest = try JSONDecoder().decode(BlissTemplate.Manifest.self, from: Data(contentsOf: url))
        XCTAssertEqual(manifest.format, 1)
        XCTAssertEqual(manifest.system, "bliss13")
        XCTAssertEqual(manifest.srcPath, "/android-2024-10-11")
        XCTAssertEqual(manifest.files.count, 3)
    }

    func testUnpackFailsWithoutManifest() throws {
        let dir = workDir.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        XCTAssertThrowsError(try BlissTemplate.loadAssets(from: dir)) { error in
            XCTAssertEqual(error as? BlissTemplate.TemplateError, .manifestMissing)
        }
    }

    func testUnpackFailsWhenFilesMissing() throws {
        _ = try writeManifest(validManifestJSON)
        XCTAssertThrowsError(try BlissTemplate.loadAssets(from: workDir)) { error in
            guard case BlissTemplate.TemplateError.manifestInvalid = error else {
                return XCTFail("期望 manifestInvalid，实际 \(error)")
            }
        }
    }

    func testUnpackFailsOnWrongFormat() throws {
        let bad = validManifestJSON.replacingOccurrences(of: "\"format\": 1", with: "\"format\": 2")
        _ = try writeManifest(bad)
        XCTAssertThrowsError(try BlissTemplate.loadAssets(from: workDir)) { error in
            guard case BlissTemplate.TemplateError.manifestInvalid = error else {
                return XCTFail("期望 manifestInvalid，实际 \(error)")
            }
        }
    }

    func testUnpackFailsOnWrongSystem() throws {
        let bad = validManifestJSON.replacingOccurrences(of: "bliss13", with: "bliss14")
        _ = try writeManifest(bad)
        XCTAssertThrowsError(try BlissTemplate.loadAssets(from: workDir)) { error in
            guard case BlissTemplate.TemplateError.manifestInvalid = error else {
                return XCTFail("期望 manifestInvalid，实际 \(error)")
            }
        }
    }

    // MARK: - sha256

    func testSHA256OfSmallFile() throws {
        // "abc" 的 NIST FIPS 180-4 标准测试向量
        let url = workDir.appendingPathComponent("abc.txt")
        try Data("abc".utf8).write(to: url)
        XCTAssertEqual(BlissTemplate.sha256Hex(of: url),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testSHA256OfEmptyFile() throws {
        let url = workDir.appendingPathComponent("empty.txt")
        try Data().write(to: url)
        XCTAssertEqual(BlissTemplate.sha256Hex(of: url),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    // MARK: - 工作盘 provision / reset

    func testProvisionCopiesTemplateAndIsIdempotent() throws {
        let template = workDir.appendingPathComponent("template.qcow2")
        try Data("template-bytes".utf8).write(to: template)
        let working = workDir.appendingPathComponent("vm.qcow2")

        try BlissTemplate.provisionWorkingDisk(templateDisk: template, workingDisk: working)
        XCTAssertEqual(try Data(contentsOf: working), Data("template-bytes".utf8))

        // 幂等：已存在时不得覆盖（保护用户数据）
        try Data("user-data".utf8).write(to: working)
        try BlissTemplate.provisionWorkingDisk(templateDisk: template, workingDisk: working)
        XCTAssertEqual(try Data(contentsOf: working), Data("user-data".utf8))
    }

    func testResetRemovesWorkingDiskOnly() throws {
        let template = workDir.appendingPathComponent("template.qcow2")
        try Data("template".utf8).write(to: template)
        let working = workDir.appendingPathComponent("vm.qcow2")
        try BlissTemplate.provisionWorkingDisk(templateDisk: template, workingDisk: working)

        try BlissTemplate.resetWorkingDisk(at: working)
        XCTAssertFalse(FileManager.default.fileExists(atPath: working.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: template.path))

        // 幂等：盘不存在时不抛错
        try BlissTemplate.resetWorkingDisk(at: working)
    }
}
