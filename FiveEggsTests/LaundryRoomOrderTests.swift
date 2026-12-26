import Testing
@testable import FiveEggs

@MainActor
struct LaundryRoomOrderTests {
    @Test func nearbyBuildingThenNumericFloor() {
        let rooms = [
            LaundryRoomOrder(name: "南一-4楼", distance: 30),
            LaundryRoomOrder(name: "南一-3楼", distance: 31),
            LaundryRoomOrder(name: "南一-2楼", distance: 34),
            LaundryRoomOrder(name: "南一-5楼", distance: 35),
            LaundryRoomOrder(name: "南一-10楼", distance: nil),
            LaundryRoomOrder(name: "南二-1楼", distance: 32),
            LaundryRoomOrder(name: "北区", distance: 12)
        ]
        #expect(LaundryRoomOrder.buildings(for: rooms).map(\.indices) == [[6], [2, 1, 0, 3, 4], [5]])
    }

    @Test func buildingCountsOnlyItsOwnFloors() throws {
        let rooms = [
            LaundryRoomOrder(name: "南一-4楼", distance: 30, idle: 2, total: 2),
            LaundryRoomOrder(name: "南二-1楼", distance: 32, idle: 3, total: 4),
            LaundryRoomOrder(name: "南一-1楼", distance: 34, idle: 0, total: 2)
        ]
        let first = try #require(LaundryRoomOrder.buildings(for: rooms).first)
        #expect(first.id == "南一")
        #expect(first.indices == [2, 0])
        #expect(first.idle == 2)
        #expect(first.total == 4)
    }

    @Test func unknownDistancesComeLast() {
        let rooms = [
            LaundryRoomOrder(name: "南一-10楼", distance: nil),
            LaundryRoomOrder(name: "南一-2楼", distance: nil),
            LaundryRoomOrder(name: "北区", distance: 80)
        ]
        #expect(LaundryRoomOrder.buildings(for: rooms).map(\.indices) == [[2], [1, 0]])
        #expect(LaundryRoomOrder.buildings(for: []).isEmpty)
    }

    @Test func abbreviatedCampusFloor() {
        let rooms = ["北13-6楼", "北13-4", "北13-3楼", "洗衣中心-4"]
            .map { LaundryRoomOrder(name: $0, distance: nil) }
        let grouped = Dictionary(uniqueKeysWithValues: LaundryRoomOrder.buildings(for: rooms).map { ($0.id, $0.indices) })
        #expect(grouped == ["北13": [2, 1, 0], "洗衣中心-4": [3]])
    }

    @Test func mixedFloorFormatsKeepBuildingNames() {
        let rooms = ["南一—10楼", "南一 - 2楼", "南一第3层", "北1楼", "北1楼-2层", "北2楼", "洗衣中心"]
            .map { LaundryRoomOrder(name: $0, distance: nil) }
        let grouped = Dictionary(uniqueKeysWithValues: LaundryRoomOrder.buildings(for: rooms).map { ($0.id, $0.indices) })
        #expect(grouped == ["南一": [1, 2, 0], "北1楼": [3, 4], "北2楼": [5], "洗衣中心": [6]])
    }
}
