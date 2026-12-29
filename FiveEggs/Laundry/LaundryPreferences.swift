import Foundation
import Observation
import WUSTFoundation

struct LaundryShopSearch: Hashable {
    let coordinate: LaundryCoordinate?
    let page: Int

    func load() async throws -> LaundryShopPage {
        let service = LaundryDeviceService()
        if let coordinate {
            return try await service.fetchNearbyShops(latitude: coordinate.latitude, longitude: coordinate.longitude, page: page)
        }
        return try await service.fetchNearbyShops(page: page)
    }
}

struct LaundryShopSelection: Codable, Hashable {
    var id: String
    var name: String
    // 保留原字段以兼容仍按坐标和页码查店的旧版 iCloud 客户端。
    var coordinate: LaundryCoordinate?
    var page: Int
    var machineCount: Int?
    var useCampus: Bool?
}

struct LaundryMachineRef: Codable, Hashable, Identifiable {
    var id: String
    var name: String
}

struct UJingSavedWasher: Codable, Identifiable, Equatable {
    let id: String
    let storeName: String
    let deviceNo: String
    var note = ""
}

@Observable
final class LaundryPreferences {
    @ObservationIgnored private var closed = false
    enum Provider: String {
        case pangguai, ujing

        func preferred(pangguaiSignedIn: Bool, ujingSignedIn: Bool) -> Self {
            guard pangguaiSignedIn != ujingSignedIn else { return self }
            return ujingSignedIn ? .ujing : .pangguai
        }
    }

    private(set) var savedWashers: [UJingSavedWasher]
    private(set) var shop: LaundryShopSelection?
    /// 门店 ID → 关注的设备 ID
    private var followedIDs: [String: Set<String>]
    /// 门店 ID → 见过的设备（空闲名单只含空闲设备，所以逐次累积）
    private var catalogs: [String: [LaundryMachineRef]]

    @ObservationIgnored private let defaults: UserDefaults
    private let storageKey: String
    private let dateKey: String
    var snapshot: Data? { defaults.data(forKey: storageKey) }
    var modifiedAt: Date { defaults.object(forKey: dateKey) as? Date ?? .distantPast }

    private struct Stored: Codable {
        var savedWashers: [UJingSavedWasher]?
        var shop: LaundryShopSelection?
        var hasPromptedForShop: Bool // 兼容仍会自动弹出选店页的旧版客户端
        var followedIDs: [String: Set<String>]
        var catalogs: [String: [LaundryMachineRef]]
    }

    init(storage: LaundryAccountStorage, provider: Provider = .pangguai) {
        let defaults = storage.defaults
        let key = provider == .ujing ? "ujingPreferences.v1" : "laundryPreferences.v1"
        let date = provider == .ujing ? "ujingPreferencesModifiedAt" : CloudLaundry.preferencesDateKey
        storage.migratePreference(key)
        storage.migratePreference(date)
        storageKey = storage.key(key)
        dateKey = storage.key(date)
        self.defaults = defaults
        let stored = defaults.data(forKey: storageKey).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        savedWashers = stored?.savedWashers ?? []
        shop = stored?.shop
        followedIDs = stored?.followedIDs ?? [:]
        catalogs = stored?.catalogs ?? [:]
        if provider == .ujing, storage.ownsLegacy,
           let id = defaults.string(forKey: "laundry.ujing.preferredStoreID"), !id.isEmpty {
            if shop == nil {
                shop = LaundryShopSelection(id: id, name: "", coordinate: nil, page: 1)
                save()
            }
            defaults.removeObject(forKey: "laundry.ujing.preferredStoreID")
        }
    }

    func close() { closed = true }

    func recordWasher(id: String, storeName: String, deviceNo: String) {
        let note = savedWashers.first { $0.id == id }?.note ?? ""
        saveWasher(.init(id: id, storeName: storeName, deviceNo: deviceNo, note: note))
    }

    func saveWasher(_ washer: UJingSavedWasher) {
        var value = washer
        value.note = value.note.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = savedWashers.firstIndex(where: { $0.id == value.id }) {
            guard savedWashers[index] != value else { return }
            savedWashers[index] = value
        } else {
            savedWashers.append(value)
        }
        save()
    }

    func removeWasher(id: String) {
        savedWashers.removeAll { $0.id == id }
        save()
    }

    var knownMachines: [LaundryMachineRef] {
        guard let shop else { return [] }
        return catalogs[shop.id] ?? []
    }

    var followedMachines: [LaundryMachineRef] {
        guard let shop else { return [] }
        let ids = followedIDs[shop.id] ?? []
        return (catalogs[shop.id] ?? []).filter { ids.contains($0.id) }
    }

    func isFollowing(_ machineID: String) -> Bool {
        guard let shop else { return false }
        return followedIDs[shop.id]?.contains(machineID) ?? false
    }

    func select(_ selection: LaundryShopSelection) {
        shop = selection
        save()
    }

    /// 旧版只保存了门店 ID、名称和搜索条件。补查原页，不阻塞空闲名单，也不跨页搜索。
    func backfillMachineCount(for selection: LaundryShopSelection) async {
        guard !closed, selection.machineCount == nil, shop == selection else { return }
        let search = LaundryShopSearch(coordinate: selection.coordinate, page: selection.page)
        guard let result = try? await search.load(), !Task.isCancelled, !closed, shop == selection,
              let count = result.items.first(where: { $0.id == selection.id })?.machineCount, count >= 0 else { return }
        shop?.machineCount = count
        save()
    }

    func toggleFollow(_ machine: LaundryMachineRef) {
        guard let shopID = shop?.id else { return }
        _ = merge([machine], into: shopID)
        var ids = followedIDs[shopID] ?? []
        if ids.contains(machine.id) { ids.remove(machine.id) } else { ids.insert(machine.id) }
        followedIDs[shopID] = ids
        save()
    }

    func unfollowAll() {
        guard let shopID = shop?.id else { return }
        followedIDs[shopID] = []
        save()
    }

    func remember(_ machines: [LaundryMachineRef]) {
        guard let shopID = shop?.id else { return }
        if merge(machines, into: shopID) { save() }
    }

    private func merge(_ machines: [LaundryMachineRef], into shopID: String) -> Bool {
        var catalog = catalogs[shopID] ?? []
        var changed = false
        for machine in machines {
            if let index = catalog.firstIndex(where: { $0.id == machine.id }) {
                if catalog[index].name != machine.name {
                    catalog[index].name = machine.name
                    changed = true
                }
            } else {
                catalog.append(machine)
                changed = true
            }
        }
        guard changed else { return false }
        catalogs[shopID] = catalog.sorted { LaundryMachineLabel.precedes($0, $1) }
        return true
    }

    func applyCloud(_ data: Data, modifiedAt: Date) {
        guard !closed else { return }
        let current = snapshot
        let currentDate = self.modifiedAt
        guard current == nil || modifiedAt > currentDate || (modifiedAt == currentDate && data != current),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        defaults.set(data, forKey: storageKey)
        defaults.set(modifiedAt, forKey: dateKey)
        savedWashers = stored.savedWashers ?? []
        shop = stored.shop
        followedIDs = stored.followedIDs
        catalogs = stored.catalogs
    }

    private func save() {
        guard !closed else { return }
        let stored = Stored(savedWashers: savedWashers.isEmpty ? nil : savedWashers,
                            shop: shop, hasPromptedForShop: true, followedIDs: followedIDs, catalogs: catalogs)
        if let data = try? JSONEncoder().encode(stored) {
            defaults.set(data, forKey: storageKey)
            let previous = modifiedAt
            defaults.set(max(.now, previous.addingTimeInterval(0.001)), forKey: dateKey)
        }
    }
}

/// 把“南5-1”“南楼5-3”拆成区、楼层和机号，用于分组与排序；认不出的名称原样放进“其他设备”
struct LaundryMachineLabel {
    let areaRank: Int
    let building: Int?
    let number: Int?
    let groupKey: String
    let groupTitle: String
    let shortTitle: String

    init(_ name: String) {
        let compact = name.filter { !$0.isWhitespace }
        let range = NSRange(compact.startIndex..., in: compact)
        if let match = Self.pattern.firstMatch(in: compact, range: range),
           let areaRange = Range(match.range(at: 1), in: compact),
           let buildingRange = Range(match.range(at: 2), in: compact),
           let numberRange = Range(match.range(at: 3), in: compact),
           let building = Int(compact[buildingRange]),
           let number = Int(compact[numberRange]) {
            let area = String(compact[areaRange])
            areaRank = area == "南" ? 0 : 1
            self.building = building
            self.number = number
            groupKey = "\(area)-\(building)"
            groupTitle = area == "南" ? String(localized: "南区 \(building) 楼")
                : String(localized: "北区 \(building) 楼")
            shortTitle = String(number)
        } else {
            areaRank = name.hasPrefix("南") ? 0 : (name.hasPrefix("北") ? 1 : 2)
            building = nil
            number = nil
            groupKey = "other"
            groupTitle = String(localized: "其他设备")
            shortTitle = name
        }
    }

    static func precedes(_ lhs: LaundryMachineRef, _ rhs: LaundryMachineRef) -> Bool {
        let left = LaundryMachineLabel(lhs.name)
        let right = LaundryMachineLabel(rhs.name)
        if left.areaRank != right.areaRank { return left.areaRank < right.areaRank }
        if left.building != right.building { return (left.building ?? .max) < (right.building ?? .max) }
        if left.number != right.number { return (left.number ?? .max) < (right.number ?? .max) }
        return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
    }

    private static let pattern = try! NSRegularExpression(pattern: #"^([南北])区?楼?(\d+)(?:栋|号楼|楼)?[-－—_](\d+)号?机?$"#)
}
