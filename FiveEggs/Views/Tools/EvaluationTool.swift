import SwiftUI
import WUSTFoundation

struct EvaluationTool: View {
    let source: EvaluationSource
    @State private var batches: [EvaluationBatch]?
    @State private var coursesByBatch: [UUID: [EvaluationCourse]] = [:]
    @State private var revision = 0
    @State private var pendingRefresh: Set<UUID> = []
    @State private var loading = false
    @State private var issue: Error?
    @Environment(\.toolReauthenticate) private var reauthenticate

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(batches ?? []) { batch in
                    NavigationLink {
                        EvaluationCourses(source: source, batch: batch, courses: $coursesByBatch[batch.id])
                    } label: {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Label(batch.term, systemImage: "calendar")
                                    .font(.subheadline.weight(.medium)).foregroundStyle(.tint)
                                Spacer()
                                if batch.available {
                                    #if os(macOS)
                                    Label("评价课程", systemImage: "chevron.right.circle.fill")
                                        .font(.callout.weight(.medium)).foregroundStyle(.tint)
                                    #else
                                    Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                                    #endif
                                } else { Text("暂未开放").font(.caption) }
                            }
                            Text(batch.name).font(.title3.bold())
                            HStack {
                                Text(batch.category).foregroundStyle(.secondary)
                                if let courses = coursesByBatch[batch.id], !courses.isEmpty,
                                   courses.allSatisfy(\.submitted) {
                                    Spacer()
                                    Label("已完成", systemImage: "checkmark.circle.fill")
                                        .foregroundStyle(.tint)
                                }
                            }
                            .font(.subheadline)
                            Divider()
                            Text(verbatim: "\(batch.start) – \(batch.end)")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }
                        .multilineTextAlignment(.leading)
                        .academicCard(padding: 20, glow: .accentColor)
                    }
                    .buttonStyle(.plain)
                    .disabled(!batch.available)
                    .accessibilityIdentifier("evaluation.batch")
                    .task(id: revision) {
                        guard batch.available else { return }
                        let previous = coursesByBatch[batch.id]
                        guard previous == nil || pendingRefresh.contains(batch.id) else { return }
                        guard let courses = try? await source.loadCourses(batch), !Task.isCancelled,
                              coursesByBatch[batch.id]?.map(\.id) == previous?.map(\.id) else { return }
                        pendingRefresh.remove(batch.id)
                        coursesByBatch[batch.id] = courses.matchingRows(in: previous ?? [], by: \.rowKey, id: \.id)
                    }
                }
                if loading && batches == nil { ProgressView().frame(maxWidth: .infinity) }
                else if let issue {
                    ToolIssueView(error: issue, compact: batches != nil, reauthenticate: { reauthenticate() }) {
                        Task { await load(manual: true) }
                    }
                } else if batches?.isEmpty == true {
                    ContentUnavailableView("暂无评价批次", systemImage: "calendar")
                }
                Text("仅显示教务系统返回的第一页，目前支持数值评分问卷。")
                    .font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
            .padding(16)
            .desktopToolWidth()
        }
        .academicPage()
        .navigationTitle("学生评价")
        .task { if batches == nil { await load() } }
        .refreshable { await load(manual: true) }
    }

    private func load(manual: Bool = false) async {
        guard !loading else { return }
        if !manual, case .school(let campus) = source, let cached = campus.evaluationBatches {
            batches = cached
            return
        }
        loading = true
        defer { loading = false }
        do {
            let refreshed = try await CampusSession.$isManualRefresh.withValue(manual) {
                try await EvaluationDiagnostics.trace(.batches, demo: source.simulated) {
                    try await source.batches()
                }
            }
            guard !Task.isCancelled else { return }
            let updated = refreshed.matchingRows(in: batches ?? [], by: \.rowKey, id: \.id)
            let available = Set(updated.filter(\.available).map(\.id))
            coursesByBatch = coursesByBatch.filter { available.contains($0.key) }
            batches = updated
            pendingRefresh = Set(coursesByBatch.keys)
            revision += 1
            issue = nil
        } catch {
            issue = error
        }
    }
}

private extension EvaluationSource {
    func loadCourses(_ batch: EvaluationBatch, manual: Bool = false,
                     step: EvaluationDiagnostics.Step = .courses, id: UUID = UUID()) async throws -> [EvaluationCourse] {
        try await CampusSession.$isManualRefresh.withValue(manual) {
            try await EvaluationDiagnostics.trace(step, demo: simulated, id: id) {
                try await courses(batch)
            }
        }
    }
}

private struct EvaluationCourses: View {
    let source: EvaluationSource
    let batch: EvaluationBatch
    @Binding var courses: [EvaluationCourse]?
    @State private var sheet: EvaluationSheet?
    @State private var busy = false
    @State private var spinner: UUID?
    @State private var message: LocalizedStringKey?
    @State private var issue: Error?
    @Environment(\.toolReauthenticate) private var reauthenticate

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                if let message {
                    Text(message).font(.callout).accessibilityAddTraits(.isHeader)
                        .academicCard(padding: 14)
                }
                if let issue {
                    ToolIssueView(error: issue, compact: courses != nil, reauthenticate: { reauthenticate() }) {
                        Task { await reload(manual: true) }
                    }
                }
                if courses?.isEmpty == false || (courses == nil && issue == nil) {
                    let entries = courses ?? []
                    let count = entries.filter(\.submitted).count
                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(batch.name).font(.title3.bold())
                            (courses == nil ? Text("—") : Text("本页已提交 \(count) / \(entries.count)")).rollingValue()
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        AcademicRing(progress: Double(count) / Double(max(1, entries.count)), lineWidth: 5) {
                            Image(systemName: "checklist").foregroundStyle(.tint).font(.system(size: 21))
                        }
                        .frame(width: 54, height: 54).accessibilityHidden(true)
                    }
                    .academicCard(glow: .accentColor)
                    ForEach(entries) { course in
                        Button { Task { await open(course) } } label: {
                            EvaluationCourseCard(course: course, loading: spinner == course.id)
                        }
                        .buttonStyle(EvaluationButtonStyle())
                        .disabled(!course.editable || issue != nil || busy)
                        .accessibilityValue(spinner == course.id ? Text("正在获取") : Text(""))
                        .accessibilityInputLabels([Text("\(course.name) \(course.teacher)"), Text(course.teacher)])
                        .accessibilityIdentifier(source.simulated ? "evaluation.course." + course.teacher : "evaluation.course")
                    }
                } else if courses?.isEmpty == true {
                    ContentUnavailableView("暂无待评价课程", systemImage: "checklist")
                }
            }
            .padding(16)
            .desktopToolWidth()
        }
        .academicPage()
        .navigationTitle("评价课程")
        .task { if courses == nil { await reload() } }
        .refreshable { await reload(manual: true) }
        .sheet(item: $sheet) { item in
            EvaluationEditor(sheet: item, simulated: source.simulated) { input, comment, submit in
                await write(item, input, comment, submit)
            }
        }
    }

    private func reload(manual: Bool = false, step: EvaluationDiagnostics.Step = .courses, id: UUID = UUID()) async {
        guard !busy, sheet == nil else { return }
        busy = true
        issue = nil
        defer { busy = false }
        do {
            let updated = try await source.loadCourses(batch, manual: manual, step: step, id: id)
            guard !Task.isCancelled else { return }
            courses = updated.matchingRows(in: courses ?? [], by: \.rowKey, id: \.id)
            issue = nil
        } catch {
            issue = error
        }
    }

    private func open(_ course: EvaluationCourse) async {
        guard !busy, issue == nil, sheet == nil, courses?.contains(where: { $0.id == course.id }) == true else { return }
        busy = true
        // Keep the list geometry unchanged while the questionnaire is in flight.
        let indicator = Task { @MainActor in
            try await Task.sleep(for: .milliseconds(300))
            try Task.checkCancellation()
            spinner = course.id
        }
        defer {
            indicator.cancel()
            spinner = nil
        }
        do {
            sheet = try await CampusSession.$isManualRefresh.withValue(true) {
                try await EvaluationDiagnostics.trace(.questionnaire, demo: source.simulated, id: course.id) {
                    try await source.sheet(course)
                }
            }
        } catch {
            busy = false
            if WUSTOperation.evaluation.failure(for: error).code == .staleSession {
                message = "登录状态已变化，请重新选择课程并核对问卷。"
                await reload(step: .refreshAfterStale, id: course.id)
            } else if error is TeachingEvaluationError {
                message = "无法读取问卷，请刷新或在教务系统查看题型和开放时间。"
            } else {
                issue = error
            }
            return
        }
        busy = false
    }

    private func write(_ item: EvaluationSheet, _ input: [String: String], _ comment: String, _ submit: Bool) async {
        guard !busy, sheet?.id == item.id else { return }
        busy = true
        let receipt = await EvaluationReceipt.performOnce {
            try await EvaluationDiagnostics.trace(submit ? .submit : .draft, demo: source.simulated, id: item.course.id) {
                try await source.write(item, input: input, comment: comment, submit: submit)
            }
        }
        switch receipt {
        case .confirmed:
            message = submit ? "评价已提交，不可修改。" : "已暂存，可重新打开问卷核对。"
        case .stale:
            message = "登录状态已变化，请重新选择课程并核对问卷。"
        case .unconfirmed:
            message = "写入结果尚未确认。请核对最新课程状态和问卷，勿重复操作。"
        }
        sheet = nil
        busy = false
        await reload(step: .refreshAfterWrite, id: item.course.id)
    }
}

// Keep submitted results readable even when the action is disabled.
private struct EvaluationButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.75 : 1)
    }
}

private struct EvaluationCourseInfo: View {
    let course: EvaluationCourse

    private var fields: some View {
        Group {
            if !course.teacher.isEmpty { Text(course.teacher) }
            if !course.code.isEmpty { Text(course.code) }
            if !course.category.isEmpty { Text(course.category) }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { fields }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { fields }
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}

private struct EvaluationCourseCard: View {
    let course: EvaluationCourse
    let loading: Bool
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text(course.name).font(.headline).foregroundStyle(Color.primary)
                Spacer(minLength: 4)
                Image(systemName: course.editable ? "chevron.right" : "lock.fill")
                    .font(.footnote.bold()).foregroundStyle(.secondary)
                    .opacity(loading ? 0 : 1)
                    .frame(minWidth: 20, minHeight: 20)
                    .overlay {
                        if loading { ProgressView().controlSize(.small) }
                    }
                    .accessibilityHidden(true)
            }
            EvaluationCourseInfo(course: course)
            let layout = size.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Text(course.evaluated ? "已评" : "未评").foregroundStyle(.secondary)
                Label(course.submitted ? "已提交" : "未提交",
                      systemImage: course.submitted ? "checkmark.circle.fill" : "circle.dashed")
                    .foregroundStyle(AcademicInk(tint: course.submitted ? .green : .orange))
                if !size.isAccessibilitySize { Spacer(minLength: 0) }
                if !course.total.isEmpty { Text("总评分 \(course.total)").rollingValue() }
                if !course.editable && !course.submitted { Text("暂不可编辑") }
            }
            .font(.footnote.weight(.medium))
        }
        .multilineTextAlignment(.leading)
        .academicCard()
        .contentShape(Rectangle())
    }
}

private struct EvaluationEditor: View {
    @Environment(\.dynamicTypeSize) private var size
    @Environment(\.appPalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.layoutDirection) private var direction
    @FocusState private var focused: String?
    let sheet: EvaluationSheet
    let simulated: Bool
    let write: ([String: String], String, Bool) async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var input: [String: String]
    @State private var comment: String
    @State private var reviewing = false
    @State private var confirming = false
    @State private var writing = false

    init(sheet: EvaluationSheet, simulated: Bool, write: @escaping ([String: String], String, Bool) async -> Void) {
        self.sheet = sheet
        self.simulated = simulated
        self.write = write
        _input = State(initialValue: Dictionary(uniqueKeysWithValues: sheet.questions.map {
            ($0.id, $0.score.map { NSDecimalNumber(decimal: $0).stringValue } ?? "")
        }))
        _comment = State(initialValue: sheet.comment)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                form
                    .id(reviewing)
                    .transition(pageTransition)
            }
            .clipped()
            .disabled(writing || (!sheet.canSave && !sheet.canSubmit))
            #if !os(visionOS)
            .scrollDismissesKeyboard(.interactively)
            #endif
            .academicPage()
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !size.isAccessibilitySize {
                    actions.padding(16).background(.regularMaterial)
                }
            }
            .navigationTitle(reviewing ? "核对评价" : "填写评价")
            .fiveEggsSheetTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(reviewing ? "返回修改" : "关闭") {
                        if reviewing { setReviewing(false) } else { dismiss() }
                    }.disabled(writing)
                }
            }
            .alert("确认正式提交？", isPresented: $confirming) {
                Button("取消", role: .cancel) {}
                Button("确认提交", role: .destructive) { perform(true) }
            } message: { Text("正式提交后不可修改，请核对教师、评分和意见。") }
        }
        .interactiveDismissDisabled(writing)
        #if os(macOS)
        .frame(minWidth: 460, minHeight: 520)
        #endif
    }

    private var pageTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let offset: CGFloat = direction == .rightToLeft ? -16 : 16
        return .offset(x: reviewing ? offset : -offset).combined(with: .opacity)
    }

    private func setReviewing(_ value: Bool) {
        focused = nil
        withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .easeInOut(duration: 0.24)) {
            reviewing = value
        }
    }

    private var form: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(sheet.course.name).font(.title2.bold())
                    EvaluationCourseInfo(course: sheet.course)
                    if simulated {
                        Label("演示问卷，仅在本次演示中生效", systemImage: "info.circle")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    HStack {
                        Text("逐项评分（必填）").font(.headline)
                        Spacer()
                        let completed = sheet.questions.filter { $0.parse(input[$0.id] ?? "") != nil }.count
                        Text("\(completed) / \(sheet.questions.count)").rollingValue()
                            .font(.subheadline.monospacedDigit()).foregroundStyle(.tint)
                    }
                    .padding(.bottom, 14)
                    ForEach(Array(sheet.questions.enumerated()), id: \.element.id) { index, item in
                        Divider()
                        question(item, number: index + 1)
                            .padding(.vertical, 14)
                    }
                }
                .padding(.horizontal, 16).padding(.top, 16)
                .academicCard(padding: 0)
                VStack(alignment: .leading, spacing: 12) {
                    Text(sheet.prompt).font(.headline)
                    if reviewing {
                        Text(comment.isEmpty ? String(localized: "未填写意见") : comment)
                            .foregroundStyle(comment.isEmpty ? Color.secondary : Color.primary)
                    } else {
                        TextField("填写你的建议", text: $comment, axis: .vertical)
                            .textFieldStyle(.plain)
                            .lineLimit(3...10)
                            .accessibilityLabel(sheet.prompt)
                            .accessibilityIdentifier("evaluation.comment")
                    }
                }
                .academicCard()
                if reviewing {
                    Label("正式提交后不可修改，请核对教师、评分和意见。", systemImage: "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if size.isAccessibilitySize { actions }
            }
            .padding(16)
        }
    }

    private func question(_ item: EvaluationQuestion, number: Int) -> some View {
        let value = input[item.id] ?? ""
        let invalid = !value.isEmpty && item.parse(value) == nil
        let layout = size.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        return VStack(alignment: .leading, spacing: 8) {
            layout {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(number, format: .number).font(.subheadline.bold())
                        .foregroundStyle(.tint).accessibilityHidden(true)
                    Text(item.prompt).fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 6) {
                    if reviewing {
                        Text(value).font(.headline).foregroundStyle(.tint)
                            .frame(width: size.isAccessibilitySize ? nil : 68)
                            .frame(minHeight: 44)
                    } else {
                        TextField("—", text: Binding(get: { input[item.id] ?? "" }, set: { input[item.id] = $0 }))
                            #if os(iOS) || os(visionOS)
                            .keyboardType(.decimalPad)
                            #endif
                            .focused($focused, equals: item.id)
                            .textFieldStyle(.plain).multilineTextAlignment(.center)
                            .frame(width: size.isAccessibilitySize ? nil : 68, height: nil)
                            .frame(minHeight: 44)
                            .background(Color.primary.opacity(0.055), in: .rect(cornerRadius: 12))
                            .overlay {
                                RoundedRectangle(cornerRadius: 12)
                                    .strokeBorder(invalid ? Color.red : (focused == item.id ? .accentColor : .secondary.opacity(0.3)))
                            }
                            .accessibilityLabel(item.prompt)
                            .accessibilityHint("满分 \(item.maximum.formatted())")
                            .accessibilityIdentifier("evaluation.score." + item.id)
                    }
                    Text(verbatim: "/ \(item.maximum.formatted())").font(.subheadline).foregroundStyle(.secondary)
                }
                .monospacedDigit().layoutPriority(1)
            }
            if invalid {
                Label("请填写零至满分之间的数值，最多两位小数。", systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder private var actions: some View {
        if writing {
            ProgressView("正在处理评价").frame(maxWidth: .infinity)
        } else if !sheet.canSave && !sheet.canSubmit {
            Text("暂不可编辑")
        } else {
            let ready = sheet.answers(input) != nil
            let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
                if !reviewing && sheet.canSave {
                    Button { perform(false) } label: {
                        Text("暂存").font(.headline)
                            .frame(minWidth: 88, minHeight: 50)
                            .foregroundStyle(ready ? Color.accentColor : Color.secondary)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    .accessibilityIdentifier("evaluation.save")
                }
                if sheet.canSubmit {
                    Button {
                        if reviewing { confirming = true } else { setReviewing(true) }
                    } label: {
                        Text(reviewing ? "正式提交" : "核对并提交")
                            .contentTransition(.opacity)
                            .font(.headline).frame(maxWidth: .infinity, minHeight: 50)
                            .foregroundStyle(ready ? Color.white : Color.secondary)
                            .background(ready ? palette.buttonFill : Color.primary.opacity(0.09), in: Capsule())
                    }
                    .accessibilityIdentifier(reviewing ? "evaluation.submit" : "evaluation.review")
                }
            }
            .buttonStyle(EvaluationButtonStyle())
            .disabled(!ready)
        }
    }

    private func perform(_ submit: Bool) {
        guard !writing, submit == reviewing, sheet.answers(input) != nil else { return }
        writing = true
        Task { await write(input, comment, submit) }
    }
}

#Preview("学生评价") {
    NavigationStack { EvaluationTool(source: .demo(DemoEvaluations())) }
}
