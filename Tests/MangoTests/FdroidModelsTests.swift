import XCTest
@testable import Mango

final class FdroidModelsTests: XCTestCase {
    private let sampleJSON = """
    {
      "apps": [
        {
          "packageName": "com.example.app",
          "categories": ["Games"],
          "suggestedVersionName": "2.0",
          "localized": { "en-US": { "name": "Example Game", "summary": "A fun game", "icon": "icon_abc.png" } }
        },
        {
          "packageName": "com.old.app",
          "name": "Old App",
          "summary": "Legacy",
          "icon": "old.png",
          "categories": ["Tools"],
          "suggestedVersionName": "1.0"
        }
      ],
      "packages": {
        "com.example.app": [
          { "apkName": "com.example.app_2.apk", "versionName": "2.0", "added": 100, "size": 5000000, "minSdkVersion": 21 }
        ]
      }
    }
    """.data(using: .utf8)!

    func testParseExtractsLocalizedAndLatestPackage() throws {
        let apps = try FdroidCatalog.parse(sampleJSON)
        let example = try XCTUnwrap(apps.first { $0.id == "com.example.app" })
        XCTAssertEqual(example.name, "Example Game")
        XCTAssertEqual(example.summary, "A fun game")
        XCTAssertEqual(example.icon, "icon_abc.png")
        XCTAssertEqual(example.versionName, "2.0")
        XCTAssertEqual(example.apkName, "com.example.app_2.apk")
        XCTAssertEqual(example.size, 5000000)
    }

    func testParseFallsBackToTopLevelFields() throws {
        let apps = try FdroidCatalog.parse(sampleJSON)
        let old = try XCTUnwrap(apps.first { $0.id == "com.old.app" })
        XCTAssertEqual(old.name, "Old App")
        XCTAssertEqual(old.apkName, "com.old.app.apk")  // 无 packages → 占位
        XCTAssertEqual(old.versionName, "1.0")
    }

    func testURLConstruction() throws {
        let apps = try FdroidCatalog.parse(sampleJSON)
        let example = try XCTUnwrap(apps.first { $0.id == "com.example.app" })
        XCTAssertEqual(example.iconURL?.absoluteString,
                       "https://f-droid.org/repo/icons-640/icon_abc.png")
        XCTAssertEqual(example.apkURL?.absoluteString,
                       "https://f-droid.org/repo/com.example.app_2.apk")
    }

    func testSearchFilter() async throws {
        try await MainActor.run {
            let c = FdroidCatalog()
            c.apps = try FdroidCatalog.parse(sampleJSON)
            c.query = "game"
            XCTAssertTrue(c.filtered.contains { $0.id == "com.example.app" })
            XCTAssertFalse(c.filtered.contains { $0.id == "com.old.app" })
            c.query = ""
            XCTAssertEqual(c.filtered.count, 2)
        }
    }
}
