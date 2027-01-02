import SwiftUI

/// These identifiers are also the values pushed by the tools navigation stack.
enum CampusTool: String, CaseIterable, Identifiable {
    case grades, exams, credits, training, secondClass, evaluation, chaoxing, zhihuishu, weLearn, educg, pta
    case laundry, campusCard, notices, library, shuttle

    var id: Self { self }

    enum Category: CaseIterable {
        case academics, life, services

        var title: LocalizedStringResource {
            switch self {
            case .academics: "教务"
            case .services: "校园服务"
            case .life: "校园生活"
            }
        }
    }

    var category: Category {
        switch self {
        case .grades, .exams, .credits, .training, .secondClass, .evaluation, .chaoxing, .zhihuishu, .weLearn, .educg, .pta: .academics
        case .shuttle, .library: .services
        case .laundry, .campusCard, .notices: .life
        }
    }

    static func available(
        signedIn: Bool, demo: Bool,
        shuttle: Bool = CampusFeatures.campusShuttle, notices: Bool = CampusFeatures.schoolNotices
    ) -> [Self] {
        allCases.filter { tool in
            switch tool {
            case .shuttle: (signedIn || demo) && shuttle
            case .notices: (signedIn || demo) && notices
            case .laundry: true
            default: signedIn || demo
            }
        }
    }

    var title: LocalizedStringResource {
        switch self {
        case .chaoxing: "超星任务"
        case .zhihuishu: "智慧树"
        case .weLearn: "WE Learn"
        case .educg: "希冀"
        case .pta: "PTA"
        case .grades: "课程成绩"
        case .exams: "考试安排"
        case .credits: "学分进度"
        case .training: "培养方案"
        case .secondClass: "第二课堂"
        case .evaluation: "学生评价"
        case .library: "图书馆"
        case .shuttle: "校车时刻"
        case .notices: "学校通知"
        case .laundry: "饮水洗衣"
        case .campusCard: "一卡通"
        }
    }

    var aliases: [LocalizedStringResource] {
        switch self {
        case .evaluation: return ["评教"]
        case .grades: return ["成绩", "查成绩"]
        case .exams: return ["考试", "考场", "考试时间"]
        case .credits: return ["学分"]
        case .chaoxing: return ["超星", "学习通"]
        case .educg: return ["Educg"]
        case .pta: return ["拼题A"]
        case .shuttle: return ["校车", "校车时刻表", "班车"]
        case .notices: return ["通知"]
        case .laundry: return ["洗衣机", "饮水", "洗衣"]
        case .campusCard: return ["校园卡", "校园卡余额", "宿舍电费", "电费"]
        default: return []
        }
    }

    var inputLabels: [Text] { ([title] + aliases).map { Text($0) } }

    var usesMiniCard: Bool { self == .chaoxing || self == .zhihuishu || self == .weLearn || self == .educg || self == .pta }
}

/// Keep hidden tools in their original slots when a feature is temporarily unavailable.
struct ToolOrder {
    private var cards: [CampusTool]

    init(_ stored: String) {
        var seen = Set<CampusTool>()
        let saved = stored.split(separator: ",").compactMap { CampusTool(rawValue: String($0)) }
        cards = (saved + CampusTool.allCases).filter { seen.insert($0).inserted }
    }

    var stored: String { cards.map(\.rawValue).joined(separator: ",") }

    func visible(_ tools: [CampusTool], in group: CampusTool.Category) -> [CampusTool] {
        cards.filter { !$0.usesMiniCard && $0.category == group && tools.contains($0) }
    }

    func platforms(_ tools: [CampusTool]) -> [CampusTool] {
        cards.filter { $0.usesMiniCard && tools.contains($0) }
    }

    mutating func move(_ sources: [CampusTool], before target: CampusTool?, in items: [CampusTool]) {
        guard let first = sources.first,
              items.allSatisfy({ $0.category == first.category && $0.usesMiniCard == first.usesMiniCard }),
              sources.allSatisfy(items.contains) else { return }
        let slots = cards.indices.filter { items.contains(cards[$0]) }
        // Platform cards may already be sorted by deadline when the drag begins.
        let visible = first.usesMiniCard ? items : slots.map { cards[$0] }
        var updated = visible.filter { !sources.contains($0) }
        let insertion: Int
        if let target {
            guard let index = updated.firstIndex(of: target) else { return }
            insertion = index
        } else {
            insertion = updated.endIndex
        }
        updated.insert(contentsOf: sources, at: insertion)
        guard updated.count == slots.count else { return }
        for (slot, tool) in zip(slots, updated) { cards[slot] = tool }
    }
}
