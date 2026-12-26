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

    var body: some View {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            padInfo
        } else {
            infoList
        }
        #else
        infoList
        #endif
    }

    private var profileHeader: some View {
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
    }

    #if os(iOS)
    private var padInfo: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                profileHeader
                    .background(StudentAvatarBackground(avatar: avatar))
                    .clipShape(RoundedRectangle(cornerRadius: 26))
                StudentAcademicCards(student: student)
            }
            .padding(20)
        }
        .scrollBounceBehavior(.basedOnSize)
        .academicPage()
        .navigationTitle("个人资料")
        .onAppear { AppDebug.log("screen.open 个人资料") }
        .fiveEggsInlineTitle()
    }

    #endif

    private var infoList: some View {
        List {
            Section {
                profileHeader
                .listRowInsets(EdgeInsets())
                .listRowBackground(StudentAvatarBackground(avatar: avatar))
            }

            Section("学籍信息") {
                detail("学号", value: student.studentID, icon: "number")
                    .monospacedDigit()
                    .textSelection(.enabled)
                detail("班级", value: student.className, icon: "person.2")
                detail("专业", value: student.major, icon: "graduationcap")
                detail("学院", value: student.college, icon: "building.columns")
            }
        }
        .fiveEggsGroupedList()
        .desktopToolWidth()
        .navigationTitle("学生信息")
        .onAppear { AppDebug.log("screen.open 学生信息") }
        .fiveEggsInlineTitle()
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

#if os(iOS) || os(macOS)
struct StudentAcademicCards: View {
    let student: StudentProfile
    @ScaledMetric(relativeTo: .title3) private var minimumCardWidth: CGFloat = 250
    @State private var fitsFourCards = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("学籍信息")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            let fields = [
                ("学号", student.studentID, "number"),
                ("班级", student.className, "person.2"),
                ("专业", student.major, "graduationcap"),
                ("学院", student.college, "building.columns")
            ]
            if fitsFourCards {
                Grid(horizontalSpacing: 16) {
                    GridRow {
                        ForEach(fields.indices, id: \.self) { index in
                            infoCard(fields[index])
                        }
                    }
                }
            } else {
                AcademicTwoColumnGrid(fields, spacing: 16) { infoCard($0) }
            }
        }
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= 4 * minimumCardWidth + 3 * 16
        } action: { fitsFourCards = $0 }
    }

    private func infoCard(_ field: (String, String, String)) -> some View {
        let (title, value, icon) = field
        return VStack(alignment: .leading, spacing: 14) {
            Label(LocalizedStringKey(title), systemImage: icon)
                .font(.headline)
                .foregroundStyle(Color.accentColor)
            Text(value.isEmpty ? String(localized: "暂无") : value)
                .font(.title3.weight(.semibold))
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, minHeight: 80, maxHeight: .infinity, alignment: .leading)
        .academicCard(padding: 20, radius: 20)
        .accessibilityElement(children: .combine)
    }
}
#endif

struct StudentAvatarBackground: View {
    let avatar: StudentAvatar?
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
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
}

#if DEBUG
#Preview {
    NavigationStack {
        StudentInfoView(student: .preview, avatar: .constant(nil))
    }
}
#endif
