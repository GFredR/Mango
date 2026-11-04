import Foundation

/// 多存档槽：互不覆盖，key 为槽号（0 ..< count）。
/// 纯数据、零依赖，便于单测。
struct GBASaveSlotStore {
    static let count = 4

    struct Entry: Equatable {
        let data: Data
        let savedAt: Date
    }

    private var slots: [Int: Entry] = [:]

    mutating func save(_ data: Data, slot: Int) {
        slots[slot] = Entry(data: data, savedAt: Date())
    }

    func load(_ slot: Int) -> Data? {
        slots[slot]?.data
    }

    func savedAt(_ slot: Int) -> Date? {
        slots[slot]?.savedAt
    }

    func isFilled(_ slot: Int) -> Bool {
        slots[slot] != nil
    }

    mutating func clear() {
        slots.removeAll()
    }
}
