//
//  StudentInfoView.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/27.
//

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct StudentInfoView: View {
    let student: StudentProfile
    @Binding var avatar: StudentAvatar?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        List {
            Section {
                VStack(spacing: 14) {
                    StudentAvatarView(avatar: avatar, size: 104)
                        .overlay {
                            Circle().strokeBorder(.background, lineWidth: 3)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("学生头像")

                    Text(student.name)
                        .font(.title.bold())
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
                .listRowInsets(EdgeInsets())
                .listRowBackground(avatarBackground)
            }

            Section("学籍信息") {
                detail("学号", value: student.studentID, icon: "number")
                    .monospacedDigit()
                    .textSelection(.enabled)
                detail("班级", value: student.className, icon: "person.2")
                detail("学院", value: student.college, icon: "building.columns")
            }
        }
        .fiveEggsGroupedList()
        .navigationTitle("学生信息")
        .fiveEggsInlineTitle()
    }

    private var avatarBackground: some View {
        let primary = avatar?.tones.first ?? .accentColor
        let secondary = avatar?.tones.dropFirst().first ?? primary
        let gradient: Gradient
        if colorScheme == .dark {
            gradient = Gradient(stops: [
                .init(color: darkTone(primary, brightness: 0.46), location: 0),
                .init(color: darkTone(primary, brightness: 0.34), location: 0.58),
                .init(color: darkTone(secondary, brightness: 0.26), location: 1)
            ])
        } else {
            gradient = Gradient(colors: [primary.opacity(0.36), secondary.opacity(0.22), .clear])
        }

        return LinearGradient(
            gradient: gradient,
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        .background(Color.fiveEggsSecondarySystemGroupedBackground)
    }

    private func darkTone(_ color: Color, brightness: CGFloat) -> Color {
        #if !os(macOS)
        let tone = UIColor(color).resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        #endif
        var hue: CGFloat = 0
        var saturation: CGFloat = 0
        #if os(macOS)
        guard let tone = NSColor(color).usingColorSpace(.sRGB) else { return Color(white: brightness) }
        tone.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil)
        #else
        guard tone.getHue(&hue, saturation: &saturation, brightness: nil, alpha: nil) else {
            return Color(white: brightness)
        }
        #endif
        if saturation > 0 {
            saturation = min(1, 0.44 + saturation * 0.65)
        }
        return Color(hue: hue, saturation: saturation, brightness: brightness)
    }

    private func detail(_ title: LocalizedStringKey, value: String, icon: String) -> some View {
        LabeledContent {
            if value.isEmpty {
                Text("暂无")
            } else {
                Text(value)
            }
        } label: {
            Label(title, systemImage: icon)
        }
        .modifier(AccessibleDetailLayout())
        .padding(.vertical, 4)
    }
}

#if DEBUG
#Preview {
    NavigationStack {
        StudentInfoView(student: .preview, avatar: .constant(nil))
    }
}
#endif
