import SwiftUI
import UniformTypeIdentifiers

struct CalendarSettingsView: View {
    let sync: CalendarSync
    @State private var document: CalendarFile?
    @State private var exporting = false
    @State private var showRemovalSuccess = false
    @State private var exportFailed = false

    var body: some View {
        Form {
            Section {
                Toggle("课程与自定义课程", isOn: Binding(get: { sync.courses }, set: { sync.select(.course, enabled: $0) }))
                Toggle("考试安排", isOn: Binding(get: { sync.exams }, set: { sync.select(.exam, enabled: $0) }))
                if sync.busy {
                    ProgressView("正在更新日程")
                } else {
                    if sync.courses {
                        count("课程", term: sync.preview.courseTerm, kind: .course)
                    }
                    if sync.exams {
                        count("考试", term: sync.preview.examTerm, kind: .exam)
                    }
                    if sync.preview.skipped > 0 {
                        Text("时间待定，已跳过 \(sync.preview.skipped) 项。").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("日程内容")
            } footer: {
                Text("使用当前学期已缓存的课表、考试安排和本机所有自定义考试。取消勾选或关闭同步会保留已写入的日程。")
            }
            Section {
                Toggle("自动同步到日历", isOn: Binding(get: { sync.enabled }, set: {
                    if $0 { sync.refresh(enable: true) } else { sync.disable() }
                }))
                .disabled(!sync.enabled && (sync.busy || (!sync.courses && !sync.exams)))
                if sync.enabled {
                    Button("立即同步") { sync.refresh() }.disabled(sync.busy || (!sync.courses && !sync.exams))
                }
                if let date = sync.lastSync {
                    LabeledContent("上次同步") { Text(date.formatted(date: .abbreviated, time: .shortened)) }
                    TwoTapConfirmationButton("移除已同步的日程", confirmation: "再次点击确认移除", role: .destructive,
                                             message: "移除本机为当前校园账号同步的日程并关闭自动同步？") {
                        sync.refresh(remove: true)
                    }
                    .disabled(sync.busy)
                } else if showRemovalSuccess && !sync.busy && sync.message == nil {
                    Text("已移除同步的日程").foregroundStyle(.secondary)
                }
                if let message = sync.message { Text(message).foregroundStyle(.secondary) }
            } footer: {
                Text("开启后申请日历完全访问权限，在默认日历账户中创建「五颗蛋课表」。仅管理本机为当前校园账号写入的日程。打开应用或更新课表时同步。若日历账户已跨设备同步，请只在一台设备开启。")
            }
            Section {
                Button {
                    document = CalendarFile(events: sync.preview.ordered)
                    exporting = true
                } label: {
                    Label("导出 .ics 文件", systemImage: "square.and.arrow.up")
                }
                .disabled(sync.busy || sync.preview.events.isEmpty)
            } footer: {
                Text("无需日历权限。文件包含所选日程的时间、地点和备注。导入后不会自动更新，重复导入可能产生重复日程。")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("系统日历")
        .onAppear { if !sync.busy { sync.refresh(previewOnly: true) } }
        .onChange(of: sync.lastSync) { previous, current in
            showRemovalSuccess = previous != nil && current == nil
        }
        .onDisappear { showRemovalSuccess = false }
        .fileExporter(isPresented: $exporting, document: document, contentType: CalendarFile.type,
                      defaultFilename: String(localized: "五颗蛋课表")) { result in
            document = nil
            if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled { exportFailed = true }
        }
        .alert("日历文件导出失败", isPresented: $exportFailed) {}
    }

    private func count(_ title: LocalizedStringKey, term: String?, kind: AcademicEvent.Kind) -> some View {
        LabeledContent {
            if let term {
                Text("\(term) · \(sync.preview.ordered.count { $0.kind == kind }) 项")
            } else {
                Text("暂无缓存")
            }
        } label: { Text(title) }
    }
}

private struct CalendarFile: FileDocument {
    static let type = UTType(filenameExtension: "ics") ?? .calendarEvent
    static var readableContentTypes: [UTType] { [type] }
    let data: Data

    init(events: [AcademicEvent]) { data = ICalendar.data(events) }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
