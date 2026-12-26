import Foundation

/// 门店名末尾的楼层与宿舍楼栋分开处理，避免把「南1楼」误分成「南」的一层。
struct LaundryRoomOrder {
    let name: String
    let distance: Double?
    var idle = 0
    var total = 0

    struct Building: Identifiable {
        let id: String
        let indices: [Int]
        let distance: Double?
        let idle: Int
        let total: Int
    }

    static func location(_ name: String) -> (building: String, floor: Int?) {
        let compact = name.filter { !$0.isWhitespace }
        // U 净部分南北区门店省略末尾的“楼”，例如「北13-4」。
        let shortForm = compact.range(of: #"^[南北][0-9一二三四五六七八九十]+[-－—_][0-9]+$"#, options: .regularExpression)
        let normalized = shortForm == nil ? compact : compact + "楼"
        guard let suffix = normalized.range(of: #"([-－—_]|第|(?<=[栋舍楼一二三四五六七八九十]))第?[0-9]+[楼层]$"#,
                                         options: .regularExpression),
              suffix.lowerBound != normalized.startIndex,
              let floor = Int(normalized[suffix].filter(\.isNumber)) else { return (compact, nil) }
        return (String(normalized[..<suffix.lowerBound]), floor)
    }

    static func buildings(for rooms: [Self]) -> [Building] {
        let locations = rooms.map { location($0.name) }
        let groups = Dictionary(grouping: rooms.indices) { locations[$0].building }
        return groups.map { title, indices in
            let sorted = indices.sorted {
                let left = locations[$0].floor ?? -1
                let right = locations[$1].floor ?? -1
                if left != right { return left < right }
                return rooms[$0].name.localizedStandardCompare(rooms[$1].name) == .orderedAscending
            }
            return Building(id: title, indices: sorted, distance: indices.compactMap { rooms[$0].distance }.min(),
                            idle: indices.reduce(0) { $0 + rooms[$1].idle },
                            total: indices.reduce(0) { $0 + rooms[$1].total })
        }.sorted {
            if $0.distance != $1.distance { return ($0.distance ?? .infinity) < ($1.distance ?? .infinity) }
            return $0.id.localizedStandardCompare($1.id) == .orderedAscending
        }
    }
}
