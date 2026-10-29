import Foundation

/// 触摸链路诊断日志（落文件）。
/// 为什么不用 NSLog：统一日志（log show）在部分环境读不到（实机踩坑 2026-10-29，
/// `log show` 全量返回 0 行），落文件才能离线定位断点。
/// 单文件顺序追加；VM 每次启动时清空。低频事件全记，移动事件按 1/30 采样。
enum TouchTrace {
    private static let queue = DispatchQueue(label: "mango.touchtrace")
    private static var moveCounter = 0

    static var url: URL {
        AppPaths.baseDirectory.appendingPathComponent("touch-trace.log")
    }

    /// VM 启动时清空旧日志（每次会话独立，避免跨次误读）
    static func reset() {
        queue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    static func log(_ line: String) {
        let ts = String(format: "%.3f", Date().timeIntervalSince1970)
        queue.async {
            let text = "[\(ts)] \(line)\n"
            let data = Data(text.utf8)
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: url)
            }
        }
    }

    /// 移动事件采样：每 30 条记 1 条（mouseDragged 每秒可达 60+ 条，全记会刷爆）
    static func shouldLogMove() -> Bool {
        queue.sync {
            moveCounter += 1
            return moveCounter % 30 == 1
        }
    }
}
