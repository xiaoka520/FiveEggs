import SwiftUI

struct UJingSavedDevices: View {
    @State private var managing = false
    @State private var editing: UJingSavedWasher?
    let preferences: LaundryPreferences

    var body: some View {
        Section {
            ForEach(preferences.savedWashers) { washer in
                HStack {
                    Button {
                        editing = washer
                    } label: {
                        HStack {
                            UJingWasherLabel(washer: washer)
                            Spacer()
                            Image(systemName: "pencil").font(.subheadline).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    if managing {
                        Button("删除", role: .destructive) {
                            preferences.removeWasher(id: washer.id)
                        }
                        .buttonStyle(.borderless)
                    }
                }
                .swipeActions {
                    Button("删除", role: .destructive) { preferences.removeWasher(id: washer.id) }
                }
            }
        } header: {
            HStack {
                Text("我的设备")
                Spacer()
                Button(managing ? "完成" : "管理") { managing.toggle() }
                    .font(.subheadline)
            }
        }
        .sheet(item: $editing) { washer in
            UJingWasherEditor(washer: washer, preferences: preferences)
        }
    }
}

private struct UJingWasherLabel: View {
    let washer: UJingSavedWasher

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "washer")
                .font(.title2)
                .foregroundStyle(.tint)
                .frame(width: 42, height: 42)
                .background(.tint.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 3) {
                if washer.note.isEmpty {
                    Text("\(washer.deviceNo) 号机").font(.body.weight(.medium))
                    Text(washer.storeName).font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Text(washer.note).font(.body.weight(.medium))
                    Text("\(washer.storeName) \(washer.deviceNo) 号机").font(.subheadline).foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
        .accessibilityElement(children: .combine)
    }
}

private struct UJingWasherEditor: View {
    let washer: UJingSavedWasher
    @Environment(\.dismiss) private var dismiss
    @State private var note: String

    let preferences: LaundryPreferences

    init(washer: UJingSavedWasher, preferences: LaundryPreferences) {
        self.washer = washer
        self.preferences = preferences
        _note = State(initialValue: washer.note)
    }

    var body: some View {
        ContentSizedSheet {
            FiveEggsGroupedPage {
                Section {
                    UJingWasherLabel(washer: washer)
                }
                Section("设备备注") {
                    TextField("设备备注", text: $note)
                }
            }
            .navigationTitle("我的设备")
            .fiveEggsInlineTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("保存") {
                        var value = washer
                        value.note = note
                        preferences.saveWasher(value)
                        dismiss()
                    }
                }
            }
        }
        #if !os(iOS)
        .frame(minWidth: 360, minHeight: 220)
        #endif
    }
}
