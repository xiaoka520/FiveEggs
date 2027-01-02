import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct DiagnosticsMenu: View {
    var body: some View {
        FiveEggsGroupedPage {
            Section {
                NavigationLink {
                    DiagnosticsLogView.appLogs
                } label: {
                    Label("诊断日志", systemImage: "doc.text.magnifyingglass")
                }
            } footer: {
                Text("仅保留本次运行最近 1,000 条日志。分享前请检查内容。")
            }
            #if DEBUG
            Section {
                NavigationLink {
                    DiagnosticsLogView(title: "用机诊断日志", empty: "暂无日志",
                                       read: { LaundryDiagnostics.entries }, clear: LaundryDiagnostics.clear)
                } label: {
                    Label("用机诊断日志", systemImage: "washer")
                }
                NavigationLink {
                    EvaluationDiagnosticsView()
                } label: {
                    Label("评价诊断日志", systemImage: "checklist")
                }
            }
            #endif
        }
        .navigationTitle("日志")
    }
}

struct DiagnosticsLogView: View {
    static var appLogs: Self {
        Self(title: "诊断日志", empty: "暂无日志", read: { AppDebug.entries }, clear: AppDebug.clear)
    }

    let title: LocalizedStringKey
    let empty: LocalizedStringKey
    let read: () -> [String]
    let clear: () -> Void

    @State private var entries: [String] = []
    @State private var search = ""
    @State private var document: LogFile?
    @State private var exporting = false
    @State private var exportFailed = false
    @State private var confirmingClear = false
    @State private var copied = false

    var body: some View {
        let matches = search.isEmpty ? entries : entries.filter { $0.localizedCaseInsensitiveContains(search) }
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(matches.indices.reversed(), id: \.self) { index in
                    let fields = matches[index].split(separator: " ", maxSplits: 1)
                    VStack(alignment: .leading, spacing: 3) {
                        if fields.count == 2 {
                            Text(verbatim: String(fields[0]))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        Text(verbatim: fields.last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "")
                            .font(.footnote.monospaced())
                    }
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding()
        }
        .overlay {
            if entries.isEmpty {
                ContentUnavailableView(empty, systemImage: "doc.text")
            } else if matches.isEmpty {
                ContentUnavailableView.search(text: search)
            }
        }
        .navigationTitle(title)
        .searchable(text: $search, prompt: "搜索日志或请求编号")
        .toolbar {
            Button {
                document = LogFile(lines: matches)
                exporting = true
            } label: {
                Text(search.isEmpty ? "导出日志" : "导出搜索结果")
            }
            .disabled(matches.isEmpty)
            Menu {
                Button {
                    copy(matches.joined(separator: "\n"))
                } label: {
                    Label(search.isEmpty ? "复制全部日志" : "复制搜索结果", systemImage: "doc.on.doc")
                }
                .disabled(matches.isEmpty)
                ShareLink(item: matches.joined(separator: "\n"))
                    .disabled(matches.isEmpty)
                Button("清空全部日志", systemImage: "trash", role: .destructive) {
                    confirmingClear = true
                }
            } label: {
                Label("更多操作", systemImage: "ellipsis.circle")
            }
            .disabled(entries.isEmpty)
            .confirmationDialog("清空全部日志？", isPresented: $confirmingClear, titleVisibility: .visible) {
                Button("清空", role: .destructive) {
                    clear()
                    entries = read()
                    search = ""
                }
            }
        }
        .task {
            while !Task.isCancelled {
                let latest = read()
                if latest != entries { entries = latest }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentType: .plainText,
                      defaultFilename: "FiveEggs-\(Int(Date.now.timeIntervalSince1970))") { result in
            document = nil
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                exportFailed = true
            }
        }
        .alert("日志导出失败", isPresented: $exportFailed) {}
        .alert("已复制", isPresented: $copied) {}
    }

    private func copy(_ text: String) {
        copied = copyLocalDiagnostic(text)
    }
}

@MainActor
private func copyLocalDiagnostic(_ text: String) -> Bool {
    #if os(macOS)
    NSPasteboard.general.prepareForNewContents(with: .currentHostOnly)
    return NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: [.localOnly: true])
    return true
    #endif
}

struct CampusReportView: View {
    let report: CampusReadReport
    @State private var copied = false

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                Text(verbatim: report.summary).font(.caption.monospaced()).textSelection(.enabled)
                Button {
                    copied = copyLocalDiagnostic(report.code)
                } label: {
                    Label(copied ? "已复制" : "复制错误代码", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .accessibilityIdentifier("diagnostic.copy")
                ShareLink(item: report.summary) {
                    Label("分享诊断报告", systemImage: "square.and.arrow.up")
                }
                .accessibilityIdentifier("diagnostic.share")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .buttonStyle(.borderless)
        } label: {
            Label("诊断报告", systemImage: "doc.text.magnifyingglass")
        }
        .font(.footnote)
        .id(report.summary)
    }
}

private struct LogFile: FileDocument {
    static let readableContentTypes: [UTType] = [.plainText]
    let data: Data

    init(lines: [String]) { data = Data(lines.joined(separator: "\n").utf8) }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
