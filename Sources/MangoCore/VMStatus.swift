import Foundation

/// 虚拟机生命周期状态
enum VMStatus: Equatable {
    case idle
    case starting
    case running
    case stopping
    case failed(String)

    var isTransitioning: Bool {
        switch self {
        case .starting, .stopping: return true
        default: return false
        }
    }

    var isFailed: Bool {
        if case .failed = self { return true }
        return false
    }
}
