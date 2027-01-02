import SwiftUI
import WUSTFoundation

// MARK: - 培养方案
//
// 当成一份文档来读：标题页写明有几个小节、几张表、大约读多久；
// 从“一、”“（二）”“3.1”这类小标题自动生成目录，点一下就跳过去（导航栏也有目录菜单）；
// 表格先给一张缩略图，点开后可以切换列宽。

private extension TrainingPlan {
    nonisolated var displayTitle: String {
        title.replacingOccurrences(of: "培养方案培养方案及教学计划", with: "培养方案及教学计划")
    }
}

struct TrainingPlanTool: View {
    let campus: CampusSession?
    @State private var scrollTarget: Int?
    @State private var selectedPlan = 0

    var body: some View {
        ScrollView {
            CachedToolQuery(
                key: "training-plan", query: true,
                load: { _ in
                    let plans = try await campus?.request(replay: .readOnly) { try await $0.fetchTrainingPlans() }
                    return TrainingPlanCollection(plans ?? [ReviewSamples.trainingPlan])
                },
                content: { documents($0, revision: nil) },
                versionedContent: { documents($0, revision: $1) }
            )
            .padding(.horizontal, 20)
            .padding(.vertical, 16)
            // 宽屏上限制行长，读起来不累
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollPosition(id: $scrollTarget)
        .academicPage()
        .navigationTitle("培养方案")
    }

    @ViewBuilder
    private func documents(_ collection: TrainingPlanCollection, revision: Int?) -> some View {
        let plans = collection.plans
        let index = plans.indices.contains(selectedPlan) ? selectedPlan : 0
        if plans.count > 1 {
            Picker("培养方案", selection: Binding(get: { index }, set: { value in
                scrollTarget = nil
                selectedPlan = value
            })) {
                ForEach(plans.indices, id: \.self) { offset in
                    Text("\(offset + 1). \(plans[offset].displayTitle)").tag(offset)
                }
            }
            .pickerStyle(.menu)
        }
        if plans.indices.contains(index) {
            TrainingPlanDocumentLoader(plan: plans[index], revision: revision, scrollTarget: $scrollTarget)
                .id(index)
        }
    }
}

nonisolated struct TrainingPlanCollection: Codable, Sendable {
    let plans: [TrainingPlan]

    init(_ plans: [TrainingPlan]) { self.plans = plans }

    init(from decoder: Decoder) throws {
        // 旧缓存直接存储单份方案，新缓存使用非空数组。
        let container = try decoder.singleValueContainer()
        do { plans = try container.decode([TrainingPlan].self) }
        catch DecodingError.typeMismatch(_, let context) where context.codingPath.count == decoder.codingPath.count {
            plans = [try container.decode(TrainingPlan.self)]
        }
        guard !plans.isEmpty else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Empty training plans")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(plans)
    }
}

// MARK: - 数据
//
// 标题识别、目录、阅读时长和缩略图都在模型初始化时计算一次。模型是 Sendable，
// 文档加载器会在后台任务中构建它，View 的 body 只负责展示。

nonisolated enum PlanBlock: Sendable {
    case text(String)
    case heading(PlanHeading)
    case table(PlanTableModel)

    init(paragraph raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let heading = PlanHeading(text) {
            self = .heading(heading)
        } else {
            self = .text(text)
        }
    }
}

/// “一、培养目标”“（二）”“3.1 ”这类短段落视为小标题，并拆出编号与标题文字
nonisolated struct PlanHeading: Sendable {
    let level: Int
    let marker: String
    let title: String
    /// 原始整行，目录菜单里用
    let fullText: String

    private static let patterns: [(level: Int, pattern: String)] = [
        (1, #"^[一二三四五六七八九十]+[、.．]"#),
        (2, #"^[（(][一二三四五六七八九十0-9]+[）)]"#),
        (3, #"^[0-9]+(\.[0-9]+)*[、.．\s]"#)
    ]
    private static let markerTrim = CharacterSet(charactersIn: "、.．（）()").union(.whitespaces)

    init?(_ text: String) {
        guard text.count <= 30, !text.hasSuffix("。"), !text.hasSuffix("；") else { return nil }
        var found: (level: Int, range: Range<String.Index>)?
        for candidate in Self.patterns {
            if let range = text.range(of: candidate.pattern, options: .regularExpression) {
                found = (candidate.level, range)
                break
            }
        }
        guard let found else { return nil }
        let rest = text[found.range.upperBound...].trimmingCharacters(in: .whitespaces)
        level = found.level
        marker = String(text[found.range]).trimmingCharacters(in: Self.markerTrim)
        title = rest.isEmpty ? text : rest
        fullText = text
    }
}

nonisolated struct PlanOutlineItem: Identifiable, Sendable {
    let index: Int
    let heading: PlanHeading
    var id: Int { index }
}

nonisolated enum PlanTableCellShade: Equatable, Sendable {
    case header
    case content
    case empty

    init(_ cell: TrainingPlanCell) {
        if cell.isHeader {
            self = .header
        } else if cell.text.isEmpty {
            self = .empty
        } else {
            self = .content
        }
    }
}

nonisolated struct PlanTableCellModel: Sendable, Identifiable {
    let column: Int
    let span: Int
    let text: String
    let isHeader: Bool
    let drawsTopEdge: Bool
    let isStriped: Bool
    var id: Int { column }
}

nonisolated struct PlanTableModel: Sendable {
    let title: String
    let rowCount: Int
    let columnCount: Int
    /// 缩略图最多 5 × 4；在模型初始化时查一次，避免缩略图每次 body 更新都重复查询。
    /// 只保留三种轻量着色状态，不为缩略图保留完整文字；同一跨行单元格按起点去重。
    let thumbnail: [[PlanTableCellShade?]]
    private let table: TrainingPlanTable

    init(table: TrainingPlanTable) {
        self.table = table
        self.title = {
            if let trimmed = table.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
                return trimmed
            }
            return String(localized: "培养方案表格")
        }()
        self.rowCount = max(0, table.rowCount)
        self.columnCount = max(0, table.columnCount)
        let thumbnailRows = min(self.rowCount, 5)
        let thumbnailColumns = min(self.columnCount, 4)
        var shades: [Int: [Int: PlanTableCellShade]] = [:]
        let thumbnail: [[PlanTableCellShade?]] = (0..<thumbnailRows).map { row in
            (0..<thumbnailColumns).map { column in
                guard let cell = table.cell(atRow: row, column: column) else { return nil }
                if let shade = shades[cell.row]?[cell.column] { return shade }
                let shade = PlanTableCellShade(cell)
                shades[cell.row, default: [:]][cell.column] = shade
                return shade
            }
        }
        self.thumbnail = thumbnail
    }

    /// Computes only one visible row. Continuations of a row-spanning cell carry no text, so
    /// merged cells do not rebuild their full text for every covered row.
    func row(at row: Int) -> [PlanTableCellModel] {
        guard row >= 0, row < rowCount else { return [] }
        var cells: [PlanTableCellModel] = []
        cells.reserveCapacity(columnCount)
        // 只使用 WF 原有的公开查询 API；新版索引会自动把每次查询降为 O(1)，
        // 未升级 WF 时仍可编译，不会强制 App 依赖新增 API。
        for column in 0..<columnCount {
            let cell = table.cell(atRow: row, column: column)
            if let cell, cell.column != column { continue }
            cells.append(PlanTableCellModel(
                column: column,
                span: min(columnCount - column, max(1, cell?.columnSpan ?? 1)),
                text: cell?.row == row ? (cell?.text ?? "") : "",
                isHeader: cell?.isHeader == true,
                drawsTopEdge: cell == nil || cell?.row == row,
                isStriped: (cell?.row ?? row) % 2 == 1
            ))
        }
        return cells
    }
}

nonisolated struct TrainingPlanDocumentModel: Sendable {
    let title: String
    let blocks: [PlanBlock]
    let outline: [PlanOutlineItem]
    let collapsedOutline: [PlanOutlineItem]
    let sectionCount: Int
    let tableCount: Int
    let readingMinutes: Int

    init(plan: TrainingPlan) {
        self.title = plan.displayTitle
        let blocks = plan.blocks.map { block -> PlanBlock in
            switch block {
            case .paragraph(let text): return PlanBlock(paragraph: text)
            case .table(let table): return .table(PlanTableModel(table: table))
            }
        }
        self.blocks = blocks
        let outline = blocks.indices.compactMap { index -> PlanOutlineItem? in
            guard case .heading(let heading) = blocks[index] else { return nil }
            return PlanOutlineItem(index: index, heading: heading)
        }
        self.outline = outline
        let primary = outline.filter { $0.heading.level == 1 }
        self.collapsedOutline = primary.isEmpty ? Array(outline.prefix(8)) : primary
        self.sectionCount = outline.count
        let tableCount = blocks.reduce(0) { total, block -> Int in
            if case .table = block { return total + 1 }
            return total
        }
        self.tableCount = tableCount
        // 中文阅读速度按每分钟 400 字估算
        let characters = blocks.reduce(0) { total, block -> Int in
            switch block {
            case .text(let text): return total + text.count
            case .heading(let heading): return total + heading.title.count
            case .table: return total
            }
        }
        self.readingMinutes = max(1, Int((Double(characters) / 400).rounded()))
    }
}

// MARK: - 文档

private struct TrainingPlanDocumentLoader: View {
    let plan: TrainingPlan
    var revision: Int? = nil
    @Binding var scrollTarget: Int?
    @State private var document: TrainingPlanDocumentModel?

    var body: some View {
        PlanDocument(title: plan.displayTitle, model: document, scrollTarget: $scrollTarget)
            .task(id: LoadKey(plan: plan, revision: revision)) {
                let plan = plan
                // 保持旧文档直到新文档在后台准备好；新文档在 actor 上整体替换，
                // 不把正在阅读的页面闪回 loading。
                let model = await Task.detached(priority: .userInitiated) {
                    TrainingPlanDocumentModel(plan: plan)
                }.value
                guard !Task.isCancelled else { return }
                document = model
            }
    }

    private struct LoadKey: Equatable {
        let plan: TrainingPlan
        let revision: Int?

        static func == (lhs: Self, rhs: Self) -> Bool {
            // 有修订号时只比较 O(1) 的 Int；只有旧调用路径才需要比较整份计划。
            if let left = lhs.revision, let right = rhs.revision { return left == right }
            return lhs.plan == rhs.plan
        }
    }
}

private struct PlanDocument: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let model: TrainingPlanDocumentModel?
    @Binding var scrollTarget: Int?

    var body: some View {
        // 只构建当前可见的文档块；目录跳转由 scrollPosition 定位，目标进入视口时再实例化。
        LazyVStack(alignment: .leading, spacing: 0) {
            PlanTitlePage(
                title: title,
                sectionCount: model?.sectionCount,
                tableCount: model?.tableCount,
                readingMinutes: model?.readingMinutes
            )
            if let model, !model.outline.isEmpty {
                PlanContentsCard(outline: model.outline, collapsed: model.collapsedOutline) { index in
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { scrollTarget = index }
                }
                .padding(.top, 20)
                .padding(.bottom, 8)
            }
            if let model {
                ForEach(model.blocks.indices, id: \.self) { index in
                    PlanBlockView(block: model.blocks[index])
                        .id(index)
                }
            }
        }
        .scrollTargetLayout()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if let model, !model.outline.isEmpty {
                    Menu {
                        ForEach(model.outline) { item in
                            Button {
                                withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { scrollTarget = item.index }
                            } label: {
                                Text(String(repeating: "　", count: item.heading.level - 1) + item.heading.fullText)
                            }
                        }
                    } label: {
                        Label("目录", systemImage: "list.bullet.indent")
                    }
                }
            }
        }
    }
}

private struct PlanTitlePage: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let title: String
    let sectionCount: Int?
    let tableCount: Int?
    let readingMinutes: Int?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 40, height: 4)
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 20))
            layout {
                if sectionCount != 0 { PlanTitleFact(value: sectionCount, unit: "个小节") }
                if tableCount != 0 { PlanTitleFact(value: tableCount, unit: "张表格") }
                PlanTitleFact(value: readingMinutes, unit: "分钟读完", prefix: "约")
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 4)
    }
}

private struct PlanTitleFact: View {
    let value: Int?
    let unit: LocalizedStringKey
    var prefix: LocalizedStringKey? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if let prefix {
                Text(prefix).font(.caption).foregroundStyle(.secondary)
            }
            Text(value.map(String.init) ?? "—").rollingValue()
                .font(.system(.title3, design: .rounded).weight(.bold))
            Text(unit)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 页内目录：默认只列一级标题，可展开看全部
private struct PlanContentsCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let outline: [PlanOutlineItem]
    let collapsed: [PlanOutlineItem]
    let onJump: (Int) -> Void
    @State private var expanded = false

    var body: some View {
        let visible = expanded ? outline : collapsed
        let toggleTitle: LocalizedStringKey = expanded ? "收起" : "展开全部 \(outline.count) 项"
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("目录")
                    .font(.headline)
                Spacer()
                Text("\(outline.count) 项").rollingValue()
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 6)

            ForEach(visible) { item in
                Button {
                    onJump(item.index)
                } label: {
                    PlanContentsRow(heading: item.heading)
                }
                .buttonStyle(AcademicPressableStyle())
            }

            if collapsed.count < outline.count {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) { expanded.toggle() }
                } label: {
                    HStack(spacing: 4) {
                        Text(toggleTitle)
                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.bold))
                    }
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.tint)
                    .padding(.top, 10)
                }
                .buttonStyle(.plain)
            }
        }
        .academicCard(padding: 18)
    }
}

private struct PlanContentsRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let heading: PlanHeading

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(heading.marker)
                .font(.system(.subheadline, design: .rounded).weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.tint)
                .frame(minWidth: 26, alignment: .leading)
            Text(heading.title)
                .font(heading.level == 1 ? Font.subheadline.weight(.semibold) : Font.subheadline)
                .foregroundStyle(heading.level == 1 ? Color.primary : Color.secondary)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            Spacer(minLength: 8)
        }
        .padding(.leading, CGFloat(heading.level - 1) * 14)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }
}

private struct PlanBlockView: View {
    let block: PlanBlock

    var body: some View {
        switch block {
        case .text(let text):
            if !text.isEmpty {
                Text(text)
                    .font(.callout)
                    .lineSpacing(6)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                    .padding(.horizontal, 4)
                    .padding(.top, 10)
            }
        case .heading(let heading):
            PlanHeadingView(heading: heading)
                .padding(.horizontal, 4)
                .padding(.top, heading.level == 1 ? 32 : 20)
                .padding(.bottom, 2)
        case .table(let model):
            NavigationLink {
                PlanTableView(model: model)
            } label: {
                PlanTableCard(model: model)
            }
            .buttonStyle(AcademicPressableStyle())
            .padding(.vertical, 12)
        }
    }
}

/// 三级标题三种写法：一级是编号方块，二级是竖条，三级是编号 + 加粗
private struct PlanHeadingView: View {
    @Environment(\.appPalette) private var palette
    let heading: PlanHeading

    var body: some View {
        Group {
            switch heading.level {
            case 1:
                HStack(alignment: .center, spacing: 12) {
                    Text(heading.marker)
                        .font(.headline.weight(.heavy))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 34, minHeight: 34)
                        .background(palette.buttonFill, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    Text(heading.title)
                        .font(.title3.weight(.bold))
                }
            case 2:
                HStack(alignment: .center, spacing: 10) {
                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: 4, height: 20)
                    Text(heading.marker)
                        .font(.headline)
                        .foregroundStyle(.tint)
                    Text(heading.title)
                        .font(.headline)
                }
            default:
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(heading.marker)
                        .font(.system(.subheadline, design: .rounded).weight(.bold))
                        .monospacedDigit()
                        .foregroundStyle(.tint)
                    Text(heading.title)
                        .font(.subheadline.weight(.semibold))
                }
            }
        }
        .textSelection(.enabled)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - 表格

private struct PlanTableCard: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let model: PlanTableModel

    var body: some View {
        HStack(spacing: 14) {
            PlanTableThumbnail(model: model)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                    .multilineTextAlignment(.leading)
                Text("\(model.rowCount) 行 × \(model.columnCount) 列").rollingValue()
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Image(systemName: "arrow.up.left.and.arrow.down.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tint)
        }
        .academicCard(padding: 12, radius: 16)
        .accessibilityElement(children: .combine)
        .accessibilityHint("打开表格")
    }
}

/// 表格缩略图：表头是实色块，有字的格子是灰条，空格子更淡
private struct PlanTableThumbnail: View {
    let model: PlanTableModel

    var body: some View {
        VStack(spacing: 3) {
            ForEach(model.thumbnail.indices, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(model.thumbnail[row].indices, id: \.self) { column in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(shade(for: model.thumbnail[row][column]))
                    }
                }
            }
        }
        .padding(7)
        .frame(width: 66, height: 54)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.fiveEggsSystemGroupedBackground))
        .accessibilityHidden(true)
    }

    private func shade(for cell: PlanTableCellShade?) -> Color {
        switch cell {
        case .header: return Color.accentColor.opacity(0.7)
        case .content: return Color.secondary.opacity(0.35)
        case .empty, nil: return Color.secondary.opacity(0.12)
        }
    }
}

private enum PlanTableDensity: CaseIterable, Hashable {
    case compact, regular, relaxed

    var title: String {
        switch self {
        case .compact: return String(localized: "紧凑")
        case .regular: return String(localized: "标准")
        case .relaxed: return String(localized: "宽松")
        }
    }

    var columnWidth: CGFloat {
        switch self {
        case .compact: return 104
        case .regular: return 132
        case .relaxed: return 180
        }
    }
}

private struct PlanTableView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let model: PlanTableModel
    @State private var density: PlanTableDensity = .regular

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            // 外层按行懒加载；只有可见行会创建单元格视图。每行内部按列构建，
            // 跨列单元格占住整段宽度，跨行续行只画背景和边框，保持原来的合并视觉。
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(0..<model.rowCount, id: \.self) { row in
                    PlanTableRow(model: model, row: row, columnWidth: density.columnWidth)
                }
            }
            .frame(width: CGFloat(model.columnCount) * density.columnWidth, alignment: .leading)
            .background(Color.fiveEggsSecondarySystemGroupedBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.fiveEggsSeparator, lineWidth: 0.5)
            }
            .padding()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.25), value: density)
            // 整表启用一次即可，避免每个单元格都安装一套文本选择修饰符。
            .textSelection(.enabled)
        }
        .academicPage()
        .navigationTitle(model.title)
        .fiveEggsInlineTitle()
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Picker("列宽", selection: $density) {
                        ForEach(PlanTableDensity.allCases, id: \.self) { option in
                            Text(option.title).tag(option)
                        }
                    }
                } label: {
                    Label("列宽", systemImage: "arrow.left.and.right")
                }
            }
        }
    }
}

private struct PlanTableRow: View {
    let model: PlanTableModel
    let row: Int
    let columnWidth: CGFloat

    var body: some View {
        let cells = model.row(at: row)
        HStack(spacing: 0) {
            ForEach(cells) { cell in
                // 以单元格起始列作为稳定身份，切换列宽不会错误复用其他位置的视图。
                PlanTableCell(
                    text: cell.text,
                    isHeader: cell.isHeader,
                    drawsTopEdge: cell.drawsTopEdge,
                    isStriped: cell.isStriped
                )
                .frame(width: CGFloat(cell.span) * columnWidth)
            }
        }
    }
}

private struct PlanTableCell: View {
    let text: String
    let isHeader: Bool
    /// 跨行单元格的续行不画上边线，视觉上合并成一格
    let drawsTopEdge: Bool
    /// 斑马纹按单元格所在的起始行算，跨行单元格整块同色
    let isStriped: Bool

    var body: some View {
        Text(text)
            .font(isHeader ? Font.footnote.weight(.semibold) : Font.footnote)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background(cellFill)
            .overlay {
                // 一条 Path 同时画左边框和上边线，替代原来的两个 Rectangle 覆盖层。
                PlanTableCellBorders(drawsTopEdge: drawsTopEdge)
            }
    }

    private var cellFill: Color {
        if isHeader { return Color.accentColor.opacity(0.12) }
        return isStriped ? Color.secondary.opacity(0.05) : Color.clear
    }
}

private struct PlanTableCellBorders: View {
    let drawsTopEdge: Bool

    var body: some View {
        Canvas { context, size in
            var path = Path()
            path.move(to: CGPoint(x: 0, y: 0))
            path.addLine(to: CGPoint(x: 0, y: size.height))
            if drawsTopEdge {
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: size.width, y: 0))
            }
            context.stroke(path, with: .color(Color.fiveEggsSeparator), lineWidth: 0.5)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
