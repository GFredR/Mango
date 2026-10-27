import Foundation

/// macOS keyCode / ASCII → X11 keysym（VNC KeyEvent 用）。
/// 纯函数，可单测；先查特殊键表，再回落到 Latin-1（码位与 keysym 一致）。
enum KeysymMap {
    static func keysym(keyCode: UInt16, characters: String?) -> UInt32? {
        switch Int(keyCode) {
        case 36: return 0xFF0D      // Return
        case 48: return 0xFF09      // Tab
        case 49: return 0x0020      // Space
        case 51: return 0xFF08      // Backspace
        case 53: return 0xFF1B      // Escape
        case 54, 55: return 0xFFE7  // Command R/L
        case 56: return 0xFFE1      // Shift L
        case 57: return 0xFFE5      // CapsLock
        case 58: return 0xFFE9      // Option L
        case 59: return 0xFFE3      // Control L
        case 60: return 0xFFE2      // Shift R
        case 61: return 0xFFEA      // Option R
        case 62: return 0xFFE4      // Control R
        case 76: return 0xFF0D      // 小键盘回车
        case 123: return 0xFF51     // ←
        case 124: return 0xFF53     // →
        case 125: return 0xFF54     // ↓
        case 126: return 0xFF52     // ↑
        default: break
        }
        guard let characters, characters.count == 1,
              let scalar = characters.unicodeScalars.first else { return nil }
        // Latin-1 区间码位与 keysym 一致；控制字符交给上面的 keyCode 表
        guard scalar.value >= 0x20, scalar.value <= 0xFF else { return nil }
        return UInt32(scalar.value)
    }
}
