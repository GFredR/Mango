import Foundation

/// 内嵌 mGBA 的真实核心（M7 的最终形态）。
///
/// 本文件默认**不参与编译**（被 `#if MGBA_EMBEDDED` 包住，该 flag 未定义）。
/// 要激活，需在你自己的 Mac 上完成以下步骤（沙箱无网络/GPU，AI 无法代劳）：
///
/// 1. 编译 libmgba.framework
///    ```bash
///    git clone https://github.com/mgba-emu/mgba && cd mgba
///    cmake -S . -B build -DCMAKE_OSX_ARCHITECTURES="$(uname -m)" \
///      -DCMAKE_BUILD_TYPE=Release -DBUILD_LIBRARY=ON -DBUILD_QT=OFF
///    cmake --build build -j
///    # 产出 build/libmgba.framework
///    ```
///    （依赖 libpng / zlib / sqlite3 / libzip 等，brew 安装后用 `CMAKE_PREFIX_PATH` 指向）
/// 2. 把 `libmgba.framework` 拖进 Xcode 工程的 Frameworks 区，勾选「Embed & Sign」。
/// 3. 建一个 Bridging Header 引入 mGBA 公开 C API：
///    ```objc
///    #import <mgba/core/core.h>
///    #import <mgba/core/thread.h>
///    #import <mgba/gba/gba.h>
///    #import <mgba/core/serialize.h>
///    ```
/// 4. 在 Xcode Build Settings 给 Mango target 加 `MGBA_EMBEDDED=1`（Swift Compiler → Active Compilation Conditions）。
///
/// 下方 TODO 列出了要把演示核心替换成的真实 mGBA 调用点；API 签名以 mGBA 源码 `src/core/` 为准。
#if MGBA_EMBEDDED
final class LibmgbaCore: GBACore {
    let frameWidth = 240
    let frameHeight = 160
    private(set) var title = "mGBA"
    private(set) var isLoaded = false

    // TODO: 持有 mCore* / mCoreThread* 等 mGBA 句柄（C 指针用 Unmanaged 或 OpaquePointer 包装）。

    /// 激活点：优先用 Bundle 加载内嵌的 libmgba.framework。
    /// 若框架未嵌入则返回 nil，工厂将自动降级到 DemoGBACore（保证 tab 可用）。
    init?() {
        // TODO: 若需运行时 dlopen，可在此 Bundle(path: ".../libmgba.framework")?.load()。
        // 当前默认返回 nil，待你完成上方 1–4 步后改为真正初始化 mCore。
        return nil
    }

    func load(rom url: URL) -> Bool {
        // TODO: mCoreFind(path) → mCoreLoadFile(core, path) → mCoreInit(core) → 启动 mCoreThread。
        isLoaded = false
        return false
    }

    func step() {
        // TODO: mCoreRunFrame(core) 或交给 mCoreThread 自驱动；此处由渲染端每帧拉一帧。
    }

    func currentFrame() -> GBACoreFrame? {
        // TODO: 从 core->video.buffer（RGBA/565，240x160）拷贝进 Data 返回。
        nil
    }

    func setInput(_ input: GBAInput) {
        // TODO: 把位掩码映射回 mGBA 的 GBAKey 枚举，写入 core->keySource。
    }

    func reset() {
        // TODO: mCoreReset(core)。
    }

    func saveState() -> Data {
        // TODO: mCoreSaveState / mStateExtSave（即时存档）序列化。
        Data()
    }

    func loadState(_ data: Data) -> Bool {
        // TODO: mCoreLoadState / mStateExtLoad。
        false
    }

    func batterySave() -> Data {
        // TODO: mCoreSaveBackup / 读 core->savetype 对应 SRAM。
        Data()
    }

    func setBatterySave(_ data: Data) {
        // TODO: mCoreLoadBackup。
    }
}
#endif
