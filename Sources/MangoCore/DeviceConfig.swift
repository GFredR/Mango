import Foundation

/// 模拟器实例的性能配置（映射到 QEMU 参数）
public struct DeviceConfig: Codable, Hashable, Sendable {
    public enum GraphicsBackend: String, Codable, CaseIterable, Sendable {
        /// virgl 硬件加速（优先，手游性能关键）
        case virgl
        /// SwiftShader 软渲染（兜底）
        case swiftShader

        public var qemuDevice: String {
            switch self {
            case .virgl: return "virtio-vga-gl"
            case .swiftShader: return "virtio-vga"
            }
        }
    }

    public var cpuCores: Int
    public var memoryGB: Int
    public var graphicsBackend: GraphicsBackend

    public init(cpuCores: Int, memoryGB: Int, graphicsBackend: GraphicsBackend) {
        self.cpuCores = cpuCores
        self.memoryGB = memoryGB
        self.graphicsBackend = graphicsBackend
    }

    public static let `default` = DeviceConfig(cpuCores: 4, memoryGB: 4, graphicsBackend: .virgl)
}
