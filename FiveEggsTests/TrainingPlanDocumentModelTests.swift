import Foundation
import Testing
import WUSTFoundation
@testable import FiveEggs

struct TrainingPlanDocumentModelTests {
    @Test func documentPreparationBuildsOutlineStatsAndThumbnailsOnce() async throws {
        let table = TrainingPlanTable(caption: " 课程计划 ", rowCount: 6, columnCount: 6, cells: [
            TrainingPlanCell(row: 0, column: 0, columnSpan: 2, isHeader: true, blocks: [.paragraph(text: "课程")]),
            TrainingPlanCell(row: 1, column: 1, rowSpan: 2, blocks: [.paragraph(text: "跨行跨列值")])
        ])
        let blocks: [TrainingPlanBlock] = [
            .paragraph(text: " 一、培养目标 "),
            .paragraph(text: "掌握计算机基础。"),
            .paragraph(text: "（二）课程设置"),
            .paragraph(text: String(repeating: "字", count: 800)),
            .table(value: table),
            .paragraph(text: "三、说明")
        ]
        let clock = ContinuousClock()
        let start = clock.now
        let model = await Task.detached(priority: .userInitiated) {
            TrainingPlanDocumentModel(plan: TrainingPlan(title: "计划", blocks: blocks))
        }.value
        #expect(start.duration(to: clock.now) < .seconds(5))

        #expect(model.outline.map(\.index) == [0, 2, 5])
        #expect(model.outline.map { $0.heading.level } == [1, 2, 1])
        #expect(model.collapsedOutline.map(\.index) == [0, 5])
        #expect(model.sectionCount == 3 && model.tableCount == 1)
        #expect(model.readingMinutes == 2)
        guard case .table(let tableModel) = model.blocks[4] else { Issue.record("missing table"); return }
        #expect(tableModel.title == "课程计划")
        #expect(tableModel.thumbnail.count == 5 && tableModel.thumbnail.allSatisfy { $0.count == 4 })
        #expect(tableModel.thumbnail[0][0] == .header)
        #expect(tableModel.thumbnail[1][1] == .content)
        #expect(tableModel.row(at: 5).count == 6)
    }

    @Test func tableRowsKeepSpansAndOmitContinuationText() throws {
        let table = TrainingPlanTable(caption: nil, rowCount: 3, columnCount: 4, cells: [
            TrainingPlanCell(row: 0, column: 0, columnSpan: 2, isHeader: true, blocks: [.paragraph(text: "跨列表头")]),
            TrainingPlanCell(row: 1, column: 1, rowSpan: 2, blocks: [.paragraph(text: "跨行正文")])
        ])
        let model = PlanTableModel(table: table)
        let header = try #require(model.row(at: 0).first)
        #expect(model.row(at: 0).count == 3)
        #expect(header.span == 2 && header.text == "跨列表头" && header.isHeader)
        #expect(model.row(at: 1).count == 4)
        #expect(model.row(at: 1)[1].text == "跨行正文")
        #expect(model.row(at: 2)[1].text.isEmpty)
        #expect(model.row(at: 2)[1].isStriped == model.row(at: 1)[1].isStriped)
        #expect(model.row(at: 2)[1].drawsTopEdge == false)
        #expect(model.row(at: 3).isEmpty)
    }
}

extension TrainingPlanDocumentModelTests {
    @Test func singlePlanCacheAndMultiplePlansRemainReadable() throws {
        let first = TrainingPlan(title: "原专业", blocks: [.paragraph(text: "实习")])
        let second = TrainingPlan(title: "新专业", blocks: [.paragraph(text: "毕业设计")])
        let decoder = JSONDecoder()
        let legacy = try JSONEncoder().encode(first)
        #expect(try decoder.decode(TrainingPlanCollection.self, from: legacy).plans == [first])
        let current = try JSONEncoder().encode(TrainingPlanCollection([first, second]))
        #expect(try decoder.decode(TrainingPlanCollection.self, from: current).plans == [first, second])
        #expect(throws: DecodingError.self) {
            try decoder.decode(TrainingPlanCollection.self, from: Data("[]".utf8))
        }
    }
}
