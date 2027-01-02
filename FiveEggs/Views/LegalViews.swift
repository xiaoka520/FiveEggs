//
//  LegalViews.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/29.
//

import SwiftUI

// MARK: - 文档入口

enum LegalDocument {
    // Change either revision to invalidate the pair, including legacy privacy-only approvals.
    static let privacyVersion = "2027-01-03"
    static let termsVersion = "2027-01-03"
    static let acceptanceKey = "acceptedLegalRevisions"
    static var revisions: String { "privacy=\(privacyVersion)&terms=\(termsVersion)" }
}

struct LegalUpdateView: View {
    let accept: () -> Void
    let decline: () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text("本次更新说明了一卡通交易与支付设置、失物招领和 Apple Watch 查询涉及的数据。拷贝安全令牌设置 URL 后，应用不会自动清除剪贴板，请在导入后及时覆盖。")
                    NavigationLink("用户服务协议") { TermsView() }
                    NavigationLink("隐私政策") { PrivacyPolicyView() }
                }
                Section {
                    Button("我已阅读并同意", action: accept)
                    Button("不同意，返回登录页", action: decline)
                } footer: {
                    Text("同意后将恢复校园账号。返回登录页会清除本机校园会话，保留已保存的密码。")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("协议已更新")
        }
    }
}

/// 协议页统一从 bundle 读 Markdown / 纯文本，再用原生控件排版
struct LegalDocumentView: View {
    let title: LocalizedStringKey
    let resource: String
    var englishResource: String?
    /// 许可证原文这类不含 Markdown 的文件：等宽、保留空行、不解析任何标记
    var plainText = false

    @State private var content: LegalDocumentStore.Content?

    var body: some View {
        Group {
            switch content {
            case nil:
                ProgressView()
            case .plain(let text):
                ScrollView {
                    Text(text)
                        .font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: 760, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 24)
                        .frame(maxWidth: .infinity)
                }
            case .markdown(let blocks):
                MarkdownView(blocks: blocks)
            case .missing:
                ContentUnavailableView(
                    "无法载入文档",
                    systemImage: "doc.questionmark",
                    description: Text("请重新安装应用后再试。")
                )
            }
        }
        .navigationTitle(title)
        .fiveEggsInlineTitle()
        .task(id: resource) {
            let result = await LegalDocumentStore.shared.document(
                resource: resource, englishResource: englishResource, plainText: plainText
            )
            guard !Task.isCancelled else { return }
            content = result
        }
    }
}

// 仅缓存随应用发布的固定文档，离开页面后再次打开可复用解析结果。
private actor LegalDocumentStore {
    static let shared = LegalDocumentStore()

    enum Content: Sendable {
        case plain(String)
        case markdown([MarkdownView.Block])
        case missing
    }

    private var cache: [String: Content] = [:]

    func document(resource: String, englishResource: String?, plainText: Bool) -> Content {
        let preferred = Bundle.main.preferredLocalizations.first == "en" ? englishResource : nil
        let key = preferred ?? resource
        if let cached = cache[key] { return cached }
        guard let text = preferred.flatMap(Self.load) ?? Self.load(resource) else { return .missing }
        let result: Content
        if plainText {
            result = .plain(text)
        } else {
            var parser = Parser(text)
            result = .markdown(parser.parse())
        }
        cache[key] = result
        return result
    }

    private static func load(_ resource: String) -> String? {
        guard let url = Bundle.main.url(forResource: resource, withExtension: nil)
                ?? Bundle.main.url(forResource: resource, withExtension: "md")
                ?? Bundle.main.url(forResource: resource, withExtension: "txt"),
              let data = try? Data(contentsOf: url) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct TermsView: View {
    private enum Reference: String, Identifiable {
        case privacy, license
        var id: Self { self }
    }
    @State private var reference: Reference?

    var body: some View {
        LegalDocumentView(title: "用户服务协议", resource: "TERMS.md", englishResource: "TERMS.en.md")
            .environment(\.openURL, OpenURLAction { url in
                switch url.absoluteString {
                case "PRIVACY.md", "PRIVACY.en.md": reference = .privacy
                case "AGPL-3.0.txt": reference = .license
                default: return .systemAction
                }
                return .handled
            })
            .sheet(item: $reference) { item in
                ContentSizedSheet {
                    Group {
                        switch item {
                        case .privacy: PrivacyPolicyView()
                        case .license: AGPLLicenseView()
                        }
                    }
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("完成") { reference = nil }
                        }
                    }
                }
            }
    }
}

struct PrivacyPolicyView: View {
    var body: some View {
        LegalDocumentView(title: "隐私政策", resource: "PRIVACY.md", englishResource: "PRIVACY.en.md")
    }
}

struct LicenseExceptionView: View {
    var body: some View {
        LegalDocumentView(title: "App Store 分发例外", resource: "LICENSE-EXCEPTION.md")
    }
}

struct AGPLLicenseView: View {
    var body: some View {
        // FSF 要求许可证全文逐字分发，不做任何排版改写
        LegalDocumentView(title: "GNU AGPL v3", resource: "AGPL-3.0.txt", plainText: true)
    }
}

// MARK: - Markdown 渲染

/// 轻量 Markdown 排版：标题、段落、无序列表、表格、分隔线。
/// 行内的粗体、斜体、链接交给 AttributedString 解析；表格转成“类别 → 内容”的分组列表
struct MarkdownView: View {
    let blocks: [Block]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    blockView(block)
                }
            }
            .frame(maxWidth: 680, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            .textSelection(.enabled)
        }
    }

    @ViewBuilder
    private func blockView(_ block: Block) -> some View {
        switch block {
        case .heading(let level, let inline):
            Text(inline.attributed)
                .font(Self.headingFont(level))
                .foregroundStyle(.primary)
                .padding(.top, level == 1 ? 0 : 8)
                .accessibilityAddTraits(.isHeader)
        case .paragraph(let inline):
            Text(inline.attributed)
                .font(.body)
        case .list(let items):
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Circle()
                            .fill(.secondary)
                            .frame(width: 5, height: 5)
                            .accessibilityHidden(true)
                        Text(item.attributed)
                            .font(.body)
                    }
                    .padding(.leading, 6)
                }
            }
        case .table(let header, let rows):
            table(header: header, rows: rows)
        case .rule:
            Divider()
        }
    }

    private func table(header: [Inline], rows: [[Inline]]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !rows.isEmpty, !header.isEmpty {
                // 每一行是“表头: 单元格”的纵向小卡，手机上不会被挤成三列
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(row.enumerated()), id: \.offset) { column, cell in
                                if column < header.count {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(header[column].attributed)
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                        Text(cell.attributed)
                                            .font(.subheadline)
                                    }
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 14)
                        .overlay(alignment: .bottom) {
                            if index < rows.count - 1 {
                                Divider()
                            }
                        }
                    }
                }
                .background(
                    Color.fiveEggsSecondarySystemGroupedBackground,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
        }
    }

    private static func headingFont(_ level: Int) -> Font {
        switch level {
        case 1: .title2.bold()
        case 2: .headline
        default: .subheadline.weight(.semibold)
        }
    }
}

// MARK: 块与行内

extension MarkdownView {
    nonisolated enum Block: Sendable {
        case heading(level: Int, Inline)
        case paragraph(Inline)
        case list([Inline])
        case table(header: [Inline], rows: [[Inline]])
        case rule
    }

    nonisolated struct Inline: Sendable {
        let attributed: AttributedString

        init(raw: String) {
            attributed = (try? AttributedString(
                markdown: raw,
                options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)
            )) ?? AttributedString(raw)
        }
    }
}

// MARK: - 解析

nonisolated private struct Parser {
    private let lines: [Substring]
    private var index = 0
    private var blocks: [MarkdownView.Block] = []

    init(_ text: String) {
        lines = text.split(separator: "\n", omittingEmptySubsequences: false)
    }

    mutating func parse() -> [MarkdownView.Block] {
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.isEmpty {
                index += 1
                continue
            }

            if trimmed == "---" {
                blocks.append(.rule)
                index += 1
                continue
            }

            if let heading = Self.headingLevel(trimmed) {
                blocks.append(.heading(level: heading, MarkdownView.Inline(raw: String(trimmed.dropFirst(heading + 1)))))
                index += 1
                continue
            }

            if trimmed.hasPrefix("|") {
                parseTable(trimmed)
                continue
            }

            if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                parseList(trimmed)
                continue
            }

            parseParagraph(trimmed)
        }
        return blocks
    }

    private static func headingLevel(_ line: String) -> Int? {
        var level = 0
        for char in line {
            if char == "#" { level += 1 } else { break }
        }
        guard level > 0, line.dropFirst(level).hasPrefix(" ") else { return nil }
        return level
    }

    private mutating func parseList(_ first: String) {
        var items: [MarkdownView.Inline] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") else { break }
            items.append(.init(raw: trimmed.dropFirst(2).trimmingCharacters(in: .whitespaces)))
            index += 1
        }
        blocks.append(.list(items))
    }

    private mutating func parseParagraph(_ first: String) {
        var buffer = [String(first)]
        index += 1
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || Self.headingLevel(trimmed) != nil
                || trimmed.hasPrefix("|") || trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed == "---" {
                break
            }
            buffer.append(trimmed)
            index += 1
        }
        blocks.append(.paragraph(.init(raw: buffer.joined(separator: "\n"))))
    }

    private mutating func parseTable(_ first: String) {
        var rows: [[String]] = []
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("|") else { break }
            let cells = trimmed.split(separator: "|", omittingEmptySubsequences: false)
                .dropFirst()
                .dropLast()
                .map { $0.trimmingCharacters(in: .whitespaces) }
            rows.append(cells)
            index += 1
        }
        guard rows.count >= 2 else {
            blocks.append(.paragraph(.init(raw: first)))
            return
        }
        let header = rows[0]
        // 第二行是 |---|---| 对齐行，跳过
        let body = rows[1].allSatisfy { $0.isEmpty || $0.allSatisfy { c in c == "-" || c == ":" } }
            ? Array(rows.dropFirst(2))
            : Array(rows.dropFirst(1))
        blocks.append(.table(
            header: header.map { .init(raw: $0) },
            rows: body.map { $0.map { .init(raw: $0) } }
        ))
    }
}

#Preview {
    NavigationStack {
        PrivacyPolicyView()
    }
}
