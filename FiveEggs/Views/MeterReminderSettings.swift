import SwiftUI
import UserNotifications

struct MeterReminderSettings: View {
    let studentID: String
    let session: CampusCardSession
    @Environment(\.scenePhase) private var phase
    @State private var histories: [MeterHistory] = []
    @State private var permission: UNAuthorizationStatus?
    @State private var requestingPermission = false

    var body: some View {
        Section {
            if histories.isEmpty {
                Text("在一卡通中保存电表并成功查询后，可开启提醒。")
                    .foregroundStyle(.secondary)
            }
            ForEach(histories, id: \.reminderID) { history in
                if let reminder = history.reminder {
                    MeterReminderToggle(reminder: reminder, samples: history.samples, session: session, permission: $permission)
                }
            }
            if !histories.isEmpty {
                if permission == .denied {
                    Text("本机通知权限已关闭，请在系统设置中允许通知。")
                        .foregroundStyle(.secondary)
                } else if permission == .notDetermined, histories.contains(where: { $0.reminder?.enabled == true }) {
                    Button("允许本机通知") { requestingPermission = true }
                        .disabled(requestingPermission)
                }
            }
        } header: {
            Text("宿舍电费提醒")
        } footer: {
            if !histories.isEmpty {
                Text("预计电量耗尽前 24 小时提醒。若首次预测时已不足 24 小时，将立即提醒。")
            }
        }
        .task(id: phase) {
            if phase == .active { await refreshPermission() }
        }
        .task(id: requestingPermission) {
            guard requestingPermission else { return }
            defer { requestingPermission = false }
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            await refreshPermission()
        }
        .onAppear(perform: reload)
        .onChange(of: session.historyRevision) { reload() }
        .onChange(of: phase) { if phase == .active { reload() } }
        .onChange(of: session.summary.meters.map { $0.history?.samples.last?.date }) { reload() }
    }

    private func refreshPermission() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        guard !Task.isCancelled, !session.closed else { return }
        permission = status
        guard status == .authorized || status == .provisional,
              !CampusCardSync(studentID: studentID).explicitlySignedOut else { return }
        for history in histories where history.reminder?.enabled == true {
            history.reminder?.update(history.samples)
        }
    }

    private func reload() {
        guard !session.closed,
              let data = try? CampusMeterPreferences.item(for: studentID).read(),
              let saved = try? JSONDecoder().decode(CampusMeterPreferences.self, from: data),
              let stored = try? MeterHistory.read(studentID) else {
            histories = []
            return
        }
        histories = [saved.primary, saved.additional].compactMap { meter in
            stored.first { $0.account == saved.account && $0.meter == meter && $0.reminderID != nil }
        }
    }
}

private struct MeterReminderToggle: View {
    let reminder: MeterReminder
    let samples: [MeterSample]
    let session: CampusCardSession
    @Binding var permission: UNAuthorizationStatus?
    @State private var enabled = false
    @State private var requesting = false
    @State private var denied = false

    var body: some View {
        let style = MeterStyle(reminder.address)
        Toggle(isOn: Binding(get: { enabled }, set: { value in
            if value {
                requesting = true
            } else {
                change(false)
            }
        })) {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(style.title)
                    Text(reminder.address).font(.caption).foregroundStyle(.secondary)
                }
            } icon: {
                Image(systemName: style.symbol).foregroundStyle(style.color)
            }
        }
        .disabled(requesting)
        .onAppear { enabled = reminder.enabled }
        .onChange(of: session.historyRevision) { enabled = reminder.enabled }
        .task(id: requesting) {
            guard requesting else { return }
            defer { requesting = false }
            let granted = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            guard !Task.isCancelled else { return }
            permission = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            guard !Task.isCancelled else { return }
            guard granted == true else {
                denied = true
                return
            }
            change(true)
        }
        .alert("未能开启提醒，请检查系统通知权限。", isPresented: $denied) {
            Button("好", role: .cancel) {}
        }
    }

    private func change(_ value: Bool) {
        guard !session.closed else { return }
        reminder.apply(.init(value: value, modifiedAt: .now))
        enabled = value
        if value && !CampusCardSync(studentID: session.studentID).explicitlySignedOut {
            reminder.update(samples)
        }
        session.onHistoryChange?()
    }
}
