import SwiftUI
import WUSTFoundation

// MARK: - 培养方案
//
// 当成一份文档来读：标题页写明有几个小节、几张表、大约读多久；
// 从“一、”“（二）”“3.1”这类小标题自动生成目录，点一下就跳过去（导航栏也有目录菜单）；
// 表格先给一张缩略图，点开后可以切换列宽。

struct TrainingPlanTool: View {
    let campus: CampusSession?

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                CachedToolQuery(key: "training-plan", query: true, load: { _ in try await campus?.request { try await $0.fetchTrainingPlan() } ?? ReviewSamples.trainingPlan }) { plan in
                    let blocks: [PlanBlock] = plan.blocks.indices.map { index -> PlanBlock in
                        switch plan.blocks[index] {
                        case .paragraph(let text):
                            return PlanBlock(paragraph: text)
                        case .table(let table):
                            return .table(PlanTableModel(
                                title: academicText(table.caption) ?? "培养方案表格",
                                rowCount: table.rowCount,
                                columnCount: table.columnCount,
                                cellAt: { row, column in
                                    table.cell(atRow: row, column: column).map {
                                        PlanCellInfo(row: $0.row, column: $0.column, span: $0.columnSpan,
                                                     text: $0.text, isHeader: $0.isHeader)
                                    }
                                }
                            ))
                        }
                    }
                    PlanDocument(title: plan.title, blocks: blocks, proxy: proxy)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 16)
                // 宽屏上限制行长，读起来不累
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
            }
            .academicPage()
        }
        .navigationTitle("培养方案")
    }
}

// MARK: - 数据

private enum PlanBlock {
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
private struct PlanHeading {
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

private struct PlanOutlineItem: Identifiable {
    let index: Int
    let heading: PlanHeading
    var id: Int { index }

    static func make(from blocks: [PlanBlock]) -> [PlanOutlineItem] {
        blocks.indices.compactMap { index -> PlanOutlineItem? in
            guard case .heading(let heading) = blocks[index] else { return nil }
            return PlanOutlineItem(index: index, heading: heading)
        }
    }
}

/// 表格单元的中立描述，屏蔽 WUSTFoundation 里具体字段是否可选的差异
private struct PlanCellInfo {
    let row: Int?
    let column: Int?
    let span: Int?
    let text: String?
    let isHeader: Bool?
}

private struct PlanTableModel {
    let title: String
    let rowCount: Int
    let columnCount: Int
    let cellAt: (Int, Int) -> PlanCellInfo?
}

// MARK: - 文档

private struct PlanDocument: View {
    let title: String
    let blocks: [PlanBlock]
    let proxy: ScrollViewProxy

    var body: some View {
        let outline = PlanOutlineItem.make(from: blocks)
        VStack(alignment: .leading, spacing: 0) {
            PlanTitlePage(title: title, blocks: blocks, sectionCount: outline.count)
            if !outline.isEmpty {
                PlanContentsCard(outline: outline, onJump: { index in jump(index) })
                    .padding(.top, 20)
                    .padding(.bottom, 8)
            }
            ForEach(blocks.indices, id: \.self) { index in
                PlanBlockView(block: blocks[index])
                    .id(index)
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if !outline.isEmpty {
                    Menu {
                        ForEach(outline) { item in
                            Button {
                                jump(item.index)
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

    private func jump(_ index: Int) {
        withAnimation(.easeInOut(duration: 0.35)) {
            proxy.scrollTo(index, anchor: .top)
        }
    }
}

private struct PlanTitlePage: View {
    let title: String
    let blocks: [PlanBlock]
    let sectionCount: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(title)
                .font(.title.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
            Capsule()
                .fill(Color.accentColor)
                .frame(width: 40, height: 4)
            HStack(spacing: 20) {
                if sectionCount > 0 { PlanTitleFact(value: sectionCount, unit: "个小节") }
                if tableCount > 0 { PlanTitleFact(value: tableCount, unit: "张表格") }
                PlanTitleFact(value: readingMinutes, unit: "分钟读完", prefix: "约")
            }
        }
        .padding(.top, 8)
        .padding(.horizontal, 4)
    }

    private var tableCount: Int {
        blocks.filter { block in
            if case .table = block { return true }
            return false
        }.count
    }

    /// 中文阅读速度按每分钟 400 字估算
    private var readingMinutes: Int {
        let characters = blocks.reduce(0) { total, block in
            switch block {
            case .text(let text): return total + text.count
            case .heading(let heading): return total + heading.title.count
            case .table: return total
            }
        }
        return max(1, Int((Double(characters) / 400).rounded()))
    }
}

private struct PlanTitleFact: View {
    let value: Int
    let unit: String
    var prefix: String? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            if let prefix {
                Text(prefix).font(.caption).foregroundStyle(.secondary)
            }
            Text("\(value)")
                .font(.system(.title3, design: .rounded).weight(.bold))
                .monospacedDigit()
            Text(unit)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}

/// 页内目录：默认只列一级标题，可展开看全部
private struct PlanContentsCard: View {
    let outline: [PlanOutlineItem]
    let onJump: (Int) -> Void
    @State private var expanded = false

    var body: some View {
        let primary = outline.filter { $0.heading.level == 1 }
        let collapsed = primary.isEmpty ? Array(outline.prefix(8)) : primary
        let visible = expanded ? outline : collapsed
        let toggleTitle: String = expanded ? "收起" : "展开全部 \(outline.count) 项"
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("目录")
                    .font(.headline)
                Spacer()
                Text("\(outline.count) 项")
                    .font(.subheadline)
                    .monospacedDigit()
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
                    withAnimation(.easeInOut(duration: 0.25)) { expanded.toggle() }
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
                .lineLimit(1)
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
    let model: PlanTableModel

    var body: some View {
        HStack(spacing: 14) {
            PlanTableThumbnail(model: model)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.title)
                    .font(.body.weight(.semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text("\(model.rowCount) 行 × \(model.columnCount) 列")
                    .font(.caption)
                    .monospacedDigit()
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
        let rows = min(model.rowCount, 5)
        let columns = min(model.columnCount, 4)
        VStack(spacing: 3) {
            ForEach(0..<rows, id: \.self) { row in
                HStack(spacing: 3) {
                    ForEach(0..<columns, id: \.self) { column in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(shade(for: model.cellAt(row, column)))
                    }
                }
            }
        }
        .padding(7)
        .frame(width: 66, height: 54)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.fiveEggsSystemGroupedBackground))
        .accessibilityHidden(true)
    }

    private func shade(for cell: PlanCellInfo?) -> Color {
        if cell?.isHeader == true { return Color.accentColor.opacity(0.7) }
        if let text = cell?.text, !text.isEmpty { return Color.secondary.opacity(0.35) }
        return Color.secondary.opacity(0.12)
    }
}

private enum PlanTableDensity: CaseIterable, Hashable {
    case compact, regular, relaxed

    var title: String {
        switch self {
        case .compact: return "紧凑"
        case .regular: return "标准"
        case .relaxed: return "宽松"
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
    let model: PlanTableModel
    @State private var density: PlanTableDensity = .regular

    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                ForEach(0..<model.rowCount, id: \.self) { row in
                    GridRow {
                        ForEach(0..<model.columnCount, id: \.self) { column in
                            let cell = model.cellAt(row, column)
                            if cell == nil || cell?.column == column {
                                let span = min(model.columnCount - column, max(1, cell?.span ?? 1))
                                PlanTableCell(
                                    text: cell?.row == row ? (cell?.text ?? "") : "",
                                    isHeader: cell?.isHeader == true,
                                    drawsTopEdge: cell == nil || cell?.row == row,
                                    isStriped: (cell?.row ?? row) % 2 == 1,
                                    span: span,
                                    columnWidth: density.columnWidth
                                )
                                .gridCellColumns(span)
                            }
                        }
                    }
                }
            }
            .background(Color.fiveEggsSecondarySystemGroupedBackground)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color.fiveEggsSeparator, lineWidth: 0.5)
            }
            .padding()
            .animation(.easeInOut(duration: 0.25), value: density)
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

private struct PlanTableCell: View {
    let text: String
    let isHeader: Bool
    /// 跨行单元格的续行不画上边线，视觉上合并成一格
    let drawsTopEdge: Bool
    /// 斑马纹按单元格所在的起始行算，跨行单元格整块同色
    let isStriped: Bool
    let span: Int
    let columnWidth: CGFloat

    var body: some View {
        Text(text)
            .font(isHeader ? Font.footnote.weight(.semibold) : Font.footnote)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .frame(width: CGFloat(span) * columnWidth)
            .background(cellFill)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.fiveEggsSeparator).frame(width: 0.5)
            }
            .overlay(alignment: .top) {
                if drawsTopEdge {
                    Rectangle().fill(Color.fiveEggsSeparator).frame(height: 0.5)
                }
            }
            .textSelection(.enabled)
    }

    private var cellFill: Color {
        if isHeader { return Color.accentColor.opacity(0.12) }
        return isStriped ? Color.secondary.opacity(0.05) : Color.clear
    }
}
