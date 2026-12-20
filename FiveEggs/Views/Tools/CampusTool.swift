import SwiftUI

/// These identifiers are also the values pushed by the tools navigation stack.
enum CampusTool: String, CaseIterable, Identifiable {
    case grades, exams, credits, training, secondClass, chaoxing, zhihuishu, weLearn
    case shuttle, library, notices, laundry

    var id: Self { self }

    enum Category: CaseIterable {
        case academics, services, life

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
        case .grades, .exams, .credits, .training, .secondClass, .chaoxing, .zhihuishu, .weLearn: .academics
        case .shuttle, .library: .services
        case .notices, .laundry: .life
        }
    }

    static func available(
        signedIn: Bool, demo: Bool,
        shuttle: Bool = CampusFeatures.campusShuttle, notices: Bool = CampusFeatures.schoolNotices
    ) -> [Self] {
        allCases.filter { tool in
            switch tool {
            case .shuttle: (signedIn || demo) && shuttle
            case .notices: notices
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
        case .grades: "课程成绩"
        case .exams: "考试安排"
        case .credits: "学分进度"
        case .training: "培养方案"
        case .secondClass: "第二课堂"
        case .library: "图书馆"
        case .shuttle: "校车时刻"
        case .notices: "学校通知"
        case .laundry: "饮水洗衣"
        }
    }

    var inputLabels: [Text] {
        let name = Text(title)
        switch self {
        case .grades: return [name, Text("成绩"), Text("查成绩")]
        case .exams: return [name, Text("考试")]
        case .credits: return [name, Text("学分")]
        case .chaoxing: return [name, Text("超星"), Text("学习通")]
        case .shuttle: return [name, Text("校车")]
        case .notices: return [name, Text("通知")]
        case .laundry: return [name, Text("洗衣机"), Text("饮水"), Text("洗衣")]
        default: return [name]
        }
    }

    var usesMiniCard: Bool { self == .chaoxing || self == .zhihuishu || self == .weLearn }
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
        var updated = slots.map { cards[$0] }.filter { !sources.contains($0) }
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
