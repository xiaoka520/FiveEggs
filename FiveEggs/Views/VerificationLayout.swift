import SwiftUI

struct VerificationMethodOption<Value: Hashable> {
    let value: Value
    let title: LocalizedStringKey
    let symbol: String
}

struct VerificationMethodSelector<Value: Hashable>: View {
    let options: [VerificationMethodOption<Value>]
    @Binding var selection: Value
    var body: some View {
        Picker("验证方式", selection: $selection) {
            ForEach(options, id: \.value) { option in
                Label(option.title, systemImage: option.symbol).tag(option.value)
            }
        }
        .pickerStyle(.segmented)
    }
}

/// Keeps the entry and delivery action on one row; only accessibility sizes use two rows.
struct VerificationCodeEntry<Action: View>: View {
    let title: LocalizedStringKey
    @Binding var code: String
    @ViewBuilder var action: () -> Action
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 10) { field; action() }
        } else {
            HStack(spacing: 10) { field; action().fixedSize(horizontal: true, vertical: false) }
        }
    }

    private var field: some View {
        TextField(title, text: $code)
            .textFieldStyle(.plain)
            .font(.title3.monospacedDigit())
            .textContentType(.oneTimeCode)
            .autocorrectionDisabled()
            #if !os(macOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.numberPad)
            #endif
            .privacySensitive()
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14))
    }
}
