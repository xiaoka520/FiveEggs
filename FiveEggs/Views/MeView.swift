//
//  MeView.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/28.
//

import CoreImage
import SwiftUI
import WUSTFoundation
#if os(iOS)
import UIKit
#endif

struct MeView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let student: StudentProfile
    @Binding var avatar: StudentAvatar?
    @Binding var theme: AppTheme
    @Binding var showsIdentityCode: Bool
    let campus: CampusSession?
    let onReauthenticate: () -> Void
    let onSignOut: () -> Void
    var isDemo = false

    #if os(macOS)
    @Environment(\.colorScheme) private var colorScheme
    #endif
    @Environment(\.scenePhase) private var scenePhase
    @State private var showsLogs = AppDebug.enabled
    @State private var showsReviewGuide = false
    @State private var showsStudentInfo = false
    @State private var needsPasskeySetup = false
    @State private var showsPasskeySettings = false

    private func refreshPasskeySetup() {
        guard campus != nil, !isDemo else {
            needsPasskeySetup = false
            return
        }
        do {
            guard try SchoolPasskey.binding(studentID: student.studentID) == nil else {
                needsPasskeySetup = false
                return
            }
            needsPasskeySetup = try CampusOTPSecretStore()
                .load(account: student.studentID, host: WUSTLoginClient.otpHost) == nil
        } catch {
            // An inaccessible keychain doesn't tell us that setup is missing.
            needsPasskeySetup = false
        }
    }

    private var passkeySetupLink: some View {
        Button {
            showsPasskeySettings = true
        } label: {
            PasskeySetupBanner()
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("profile.passkeySetup")
    }

    private var displayName: String {
        if let name = campus?.nickname?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        let name = student.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? String(localized: "校园账号") : name
    }

    var body: some View {
        #if os(macOS)
        adaptiveProfile
        #elseif os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            adaptiveProfile
        } else {
            profileNavigation()
        }
        #else
        profileNavigation()
        #endif
    }

    private func profileAvatar(size: CGFloat) -> some View {
        StudentAvatarView(avatar: avatar, size: size)
            #if os(macOS)
            .background(avatar == nil ? Color.accentColor : .clear, in: Circle())
            #endif
    }

    private var demoBadge: some View {
        Button {
            showsReviewGuide = true
        } label: {
            Label("演示账号", systemImage: "info.circle")
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.accentColor.opacity(0.1), in: Capsule())
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .accessibilityLabel("演示账号")
        .accessibilityHint("查看演示说明")
        .accessibilityInputLabels([Text("演示账号"), Text("演示说明")])
    }

    private var demoSettings: some View {
        SettingView(theme: $theme, studentID: "fiveeggs-review")
    }

    private enum ProfilePane { case settings, privacy, logs, about }
    @State private var pane: ProfilePane = .settings

    #if os(iOS)
    @State private var showsFullProfile = false
    #endif
    #if os(iOS) || os(macOS)
    @State private var expanded = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var profileMotion

    private var adaptiveProfile: some View {
        GeometryReader { proxy in
            #if os(macOS)
            let wide = proxy.size.width >= 800 && !typeSize.isAccessibilitySize
            let cardWidth = min(340, max(260, proxy.size.width * 0.30))
            #else
            let wide = proxy.size.width >= 940 && proxy.size.width > proxy.size.height && !typeSize.isAccessibilitySize
            let cardWidth = min(400, max(316, proxy.size.width * 0.33))
            #endif
            ZStack(alignment: .topLeading) {
                profileNavigation(wide: wide)
                    .frame(maxWidth: wide ? .infinity : 680)
                    .frame(maxWidth: .infinity)
                    .padding(.leading, wide ? cardWidth + 20 : 0)
                    .opacity(expanded ? 0 : 1)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15).delay(expanded ? 0 : 0.24), value: expanded)
                    .allowsHitTesting(!expanded)
                    .accessibilityHidden(expanded)
                if wide || expanded {
                    profileCard(compactWidth: cardWidth)
                        .frame(width: expanded ? proxy.size.width - 40 : cardWidth)
                        .padding(20)
                        .transition(.offset(x: -18).combined(with: .opacity))
                }
            }
            .animation(reduceMotion || expanded ? nil : .adaptiveLayout, value: wide)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(AppPaletteBackground())
            #if os(iOS)
            .fullScreenCover(isPresented: $showsFullProfile) { fullProfile }
            #endif
        }
    }

    private func expandProfile(_ value: Bool) {
        withAnimation(reduceMotion ? nil : .timingCurve(0.4, 0, 0.2, 1, duration: 0.44)) {
            expanded = value
        }
    }

    #if os(iOS)
    private var fullProfile: some View {
        NavigationStack {
            StudentInfoView(student: student, avatar: $avatar)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("关闭", systemImage: "xmark") { showsFullProfile = false }
                    }
                }
        }
    }

    #endif

    private var panelContentTransition: AnyTransition {
        guard !reduceMotion else { return .identity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.16).delay(0.24)),
            removal: .opacity.animation(.easeOut(duration: 0.09))
        )
    }

    private func profileCard(compactWidth: CGFloat) -> some View {
        ScrollView {
            VStack(spacing: 12) {
                // Keep a single header in the hierarchy as the card changes width.
                Button { expandProfile(true) } label: {
                    VStack(spacing: 12) {
                        profileAvatar(size: 96)
                            .scaleEffect(expanded ? 1.08 : 1)
                            .accessibilityHidden(true)
                        Text(expanded ? student.name : displayName)
                            .font(.title2.bold())
                            .multilineTextAlignment(.center)
                            .accessibilityAddTraits(.isHeader)
                        Text("学号 \(student.studentID)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .opacity(expanded ? 0 : 1)
                            .accessibilityHidden(expanded)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .allowsHitTesting(!expanded)
                .accessibilityRemoveTraits(expanded ? .isButton : [])
                .accessibilityHint(expanded ? Text("") : Text("查看个人资料"))
                .frame(maxWidth: .infinity)
                .padding(.top, expanded ? 32 : 16)
                .padding(.bottom, expanded ? 0 : 16)
                .background {
                    StudentAvatarBackground(avatar: avatar)
                        #if os(macOS)
                        .opacity(expanded ? 1 : 0.55)
                        #else
                        .opacity(expanded ? 1 : 0)
                        #endif
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                }
                if expanded {
                    StudentAcademicCards(student: student)
                        .transition(panelContentTransition)
                } else {
                    profileControls
                        .frame(width: compactWidth - 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .transition(panelContentTransition)
                }
            }
            .padding(expanded ? 0 : 16)
        }
        .scrollBounceBehavior(.basedOnSize)
        .safeAreaInset(edge: .bottom) {
            if !expanded {
                signOutButton
                    .frame(width: compactWidth)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
                    .transition(panelContentTransition)
            }
        }
        // Keep the moving surface opaque while the settings form fades behind it.
        .background(Color.fiveEggsSecondarySystemGroupedBackground.opacity(expanded ? 0 : 1))
        .background(AppPaletteBackground())
        .clipShape(RoundedRectangle(cornerRadius: expanded ? 0 : 24))
        .overlay(alignment: .topLeading) {
            if expanded {
                Button("关闭", systemImage: "xmark") { expandProfile(false) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                    .keyboardShortcut(.cancelAction)
                    .padding(12)
                    .accessibilitySortPriority(1)
            }
        }
        .accessibilityAction(.escape) { if expanded { expandProfile(false) } }
    }

    private var profileControls: some View {
        VStack(spacing: 12) {
            if isDemo { demoBadge }
            ViewThatFits(in: .horizontal) {
                HStack { profileActions }.fixedSize(horizontal: true, vertical: false)
                VStack { profileActions }
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
            if needsPasskeySetup { passkeySetupLink }
            Divider().padding(.vertical, 8)
            paneButton(.settings) { Label("设置", systemImage: "gearshape") }
            paneButton(.privacy) { Label("隐私与数据", systemImage: "hand.raised") }
                .accessibilityIdentifier("profile.privacy")
            if showsLogs { paneButton(.logs) { Label("日志", systemImage: "doc.text") } }
            paneButton(.about) {
                Label { Text("关于五颗蛋") } icon: { appIcon(size: 22) }
            }
        }
    }

    @ViewBuilder
    private var profileActions: some View {
        Button("个人资料", systemImage: "person.text.rectangle") { expandProfile(true) }
        Button("校园码", systemImage: "qrcode") { showsIdentityCode = true }
            .accessibilityLabel("校园身份二维码")
            .disabled(campus == nil && !isDemo)
    }

    private func paneButton<Content: View>(_ target: ProfilePane, @ViewBuilder label: () -> Content) -> some View {
        let selected = pane == target
        return Button {
            showsPasskeySettings = false
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) {
                pane = target
            }
        } label: {
            label()
                .font(.body.weight(selected ? .semibold : .regular))
                .foregroundStyle(selected ? Color.accentColor : Color.primary)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                .background {
                    if selected {
                        RoundedRectangle(cornerRadius: 14)
                            .fill(Color.accentColor.opacity(0.12))
                            .matchedGeometryEffect(id: "selectedPane", in: profileMotion)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        #if os(macOS)
        .modifier(DesktopCardHover(radius: 14, enabled: !selected))
        #endif
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
    #endif

    private var signOutButton: some View {
        TwoTapConfirmationButton("退出登录", confirmation: "再次点击退出登录",
                                 systemImage: "rectangle.portrait.and.arrow.right", role: .destructive,
                                 usesActionSheet: true) {
            onSignOut()
        }
        .frame(maxWidth: .infinity, alignment: .center)
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    @ViewBuilder
    private var settingsPage: some View {
        if isDemo {
            demoSettings
        } else {
            SettingView(theme: $theme, studentID: student.studentID, learningCampus: campus)
                .onDisappear(perform: refreshPasskeySetup)
        }
    }

    private var privacyPage: some View {
        PrivacyDataView(
            cache: isDemo ? nil : (campus?.cache ?? CampusCache(studentID: student.studentID)),
            studentID: isDemo ? nil : student.studentID,
            campus: isDemo ? nil : campus
        )
        .onDisappear(perform: refreshPasskeySetup)
    }

    @ViewBuilder
    private func profileRoot(wide: Bool) -> some View {
        #if os(iOS) || os(macOS)
        if wide {
            ZStack {
                switch pane {
                case .settings: settingsPage
                case .privacy: privacyPage
                case .logs: DiagnosticsMenu()
                case .about: AboutView()
                }
            }
            .id(pane)
            #if os(macOS)
            .transition(reduceMotion ? .identity : .asymmetric(
                insertion: .opacity.combined(with: .offset(y: 8)),
                removal: .opacity
            ))
            #else
            .transition(reduceMotion ? .identity : .asymmetric(
                insertion: .opacity.combined(with: .offset(x: -24)),
                removal: .opacity.combined(with: .offset(x: 24))
            ))
            .toolbar(.hidden, for: .navigationBar)
            #endif
        } else {
            profileContent.navigationTitle("我")
        }
        #else
        profileContent.navigationTitle("我")
        #endif
    }

    private func profileNavigation(wide: Bool = false) -> some View {
        NavigationStack {
            profileRoot(wide: wide)
                .task {
                    await AppDebug.waitForVerification()
                    showsLogs = AppDebug.enabled
                }
                .onAppear(perform: refreshPasskeySetup)
                .onChange(of: student.studentID) { _, _ in refreshPasskeySetup() }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active { refreshPasskeySetup() }
                }
                .navigationDestination(isPresented: $showsPasskeySettings) {
                    PasskeySettingsView(studentID: student.studentID, campus: campus)
                        .onDisappear(perform: refreshPasskeySetup)
                }
                .navigationDestination(isPresented: $showsStudentInfo) {
                    StudentInfoView(student: student, avatar: $avatar)
                }
                .sheet(isPresented: $showsReviewGuide) { ReviewGuideView() }
                .sheet(isPresented: $showsIdentityCode) {
                    if let campus {
                        CampusIdentityCodeView(campus: campus, student: student, avatar: avatar,
                                               onReauthenticate: onReauthenticate)
                    } else if isDemo {
                        CampusIdentityCodePreview()
                    }
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active else { return }
                    _ = try? await campus?.loadIdentityCode()
                }
                .task(id: scenePhase) {
                    guard scenePhase == .active, let campus else { return }
                    do {
                        if let updated = try await campus.refreshDisplayProfile() { avatar = updated }
                    } catch {
                        // Keep the last available display name when a refresh fails.
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    if !wide {
                        signOutButton
                            .padding(.horizontal, 20)
                            .padding(.bottom, 12)
                            .background(AppPaletteBackground())
                    }
                }
        }
    }

    private func openStudentInfo() {
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            showsFullProfile = true
            return
        }
        #endif
        showsStudentInfo = true
    }

    @ViewBuilder
    private var profileContent: some View {
        #if os(macOS)
        desktopProfile
        #else
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Button(action: openStudentInfo) {
                            let layout = typeSize.isAccessibilitySize
                                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 10))
                                : AnyLayout(HStackLayout(spacing: 16))
                            layout {
                                StudentAvatarView(avatar: avatar, size: 56)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(displayName).font(.title3.bold())
                                    if !typeSize.isAccessibilitySize {
                                        Text("学号 \(student.studentID)")
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityInputLabels([Text("个人资料"), Text(verbatim: displayName)])
                        .accessibilityHint("查看个人资料")

                        Button {
                            showsIdentityCode = true
                        } label: {
                            Image(systemName: "qrcode")
                                .font(typeSize.isAccessibilitySize ? .system(size: 26) : .title2)
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("校园身份二维码")
                        .accessibilityInputLabels([Text("校园身份二维码"), Text("校园码"), Text("身份码")])
                        .disabled(campus == nil && !isDemo)
                    }
                    if typeSize.isAccessibilitySize {
                        Text(student.studentID)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("学号 \(student.studentID)")
                    }
                    if isDemo { demoBadge }
                }
                .padding(.vertical, 12)
            }

            if needsPasskeySetup {
                Section {
                    passkeySetupLink
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(Color.clear)
                }
            }

            Section {
                NavigationLink {
                    settingsPage.fiveEggsInlineTitle()
                } label: {
                    Label("设置", systemImage: "gearshape")
                }
            }

            Section {
                NavigationLink {
                    privacyPage.fiveEggsInlineTitle()
                } label: {
                    Label("隐私与数据", systemImage: "hand.raised")
                }
                .accessibilityIdentifier("profile.privacy")
            }

            if showsLogs {
                Section {
                    NavigationLink {
                        DiagnosticsMenu().fiveEggsInlineTitle()
                    } label: {
                        Label("日志", systemImage: "doc.text")
                    }
                }
            }

            Section {
                NavigationLink {
                    AboutView().fiveEggsInlineTitle()
                } label: {
                    Label {
                        Text("关于五颗蛋")
                    } icon: {
                        appIcon(size: 22)
                    }
                }
            }
        }
        .fiveEggsGroupedList()
        #endif
    }

    private func appIcon(size: CGFloat) -> some View {
        Image("AppIconDisplay")
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.23))
            .accessibilityHidden(true)
    }

    #if os(macOS)
    private var desktopProfile: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 10) {
                    profileAvatar(size: 84)
                        .overlay { Circle().strokeBorder(Color.primary.opacity(0.1)) }
                        .accessibilityHidden(true)
                    Text(displayName)
                        .font(.system(size: 29, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .accessibilityAddTraits(.isHeader)
                    Text("学号 \(student.studentID)")
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)

                    if isDemo { demoBadge }
                    HStack(spacing: 10) {
                        Button("个人资料", systemImage: "person.text.rectangle") { showsStudentInfo = true }
                            .buttonStyle(.bordered)
                        Button("校园码", systemImage: "qrcode") { showsIdentityCode = true }
                            .buttonStyle(.borderedProminent)
                            .disabled(campus == nil && !isDemo)
                    }
                    .controlSize(.large)
                    .padding(.top, 6)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 26)
                .background {
                    let tones = avatar?.tones ?? []
                    let accent = Color.accentColor
                    RoundedRectangle(cornerRadius: 22)
                        .fill(
                            LinearGradient(
                                colors: [
                                    (tones.first ?? accent).opacity(colorScheme == .dark ? 0.24 : 0.15),
                                    (tones.dropFirst().first ?? accent).opacity(colorScheme == .dark ? 0.08 : 0.04)
                                ],
                                startPoint: .topLeading, endPoint: .bottomTrailing
                            )
                        )
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 22).strokeBorder(Color.primary.opacity(0.09))
                        .allowsHitTesting(false)
                }

                if needsPasskeySetup { passkeySetupLink }

                desktopMenuCard {
                    if isDemo {
                        NavigationLink {
                            demoSettings.fiveEggsInlineTitle()
                        } label: {
                            desktopRow("设置", symbol: "gearshape", trailingSymbol: "chevron.right")
                        }
                    } else {
                        SettingsLink {
                            desktopRow("设置", symbol: "gearshape", trailingSymbol: "arrow.up.right")
                        }
                    }
                }
                desktopMenuCard {
                    NavigationLink {
                        privacyPage.fiveEggsInlineTitle()
                    } label: {
                        desktopRow("隐私与数据", symbol: "hand.raised", trailingSymbol: "chevron.right")
                    }
                    .accessibilityIdentifier("profile.privacy")
                }
                if showsLogs {
                    desktopMenuCard {
                        NavigationLink {
                            DiagnosticsMenu().fiveEggsInlineTitle()
                        } label: {
                            desktopRow("日志", symbol: "doc.text", trailingSymbol: "chevron.right")
                        }
                    }
                }
                desktopMenuCard {
                    NavigationLink {
                        AboutView().fiveEggsInlineTitle()
                    } label: {
                        desktopRow("关于五颗蛋", symbol: nil, trailingSymbol: "chevron.right")
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 21)
        }
        .scrollBounceBehavior(.basedOnSize)
        .background(AppPaletteBackground())
    }

    private func desktopMenuCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .buttonStyle(.plain)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 16))
            .overlay {
                RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.09))
                    .allowsHitTesting(false)
            }
    }

    private func desktopRow(_ title: LocalizedStringKey, symbol: String?, trailingSymbol: String) -> some View {
        HStack(spacing: 12) {
            Group {
                if let symbol {
                    Image(systemName: symbol).font(.system(size: 17, weight: .medium))
                } else {
                    appIcon(size: 25)
                }
            }
            .frame(width: 26)
            .accessibilityHidden(true)
            Text(title).font(.body.weight(.medium))
            Spacer(minLength: 8)
            Image(systemName: trailingSymbol)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 15)
        .frame(minHeight: 50)
        .contentShape(Rectangle())
    }

    #endif

}

private struct PasskeySetupBanner: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.badge.key.fill")
                .font(.title3)
                .foregroundStyle(.red)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("请配置学校通行密钥")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("配置后可在校园会话过期时自动续登")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.red)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.red.opacity(0.13), in: RoundedRectangle(cornerRadius: 16))
        .overlay {
            RoundedRectangle(cornerRadius: 16).strokeBorder(.red.opacity(0.25))
                .allowsHitTesting(false)
        }
        .contentShape(RoundedRectangle(cornerRadius: 16))
        .accessibilityElement(children: .combine)
    }
}

private struct IdentityCountdownOutline: Shape {
    let cornerRadius: CGFloat

    func path(in rect: CGRect) -> Path {
        let radius = min(cornerRadius, rect.width / 2, rect.height / 2)
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                    tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: radius)
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY),
                    tangent2End: CGPoint(x: rect.midX, y: rect.minY), radius: radius)
        path.closeSubpath()
        return path
    }
}

private enum IdentityCodeFailure {
    case authentication
    case unavailable
}

private struct CampusIdentityCodeView: View {
    let campus: CampusSession
    let student: StudentProfile
    let avatar: StudentAvatar?
    let onReauthenticate: () -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var code: CampusIdentityCode?
    @State private var failure: IdentityCodeFailure?
    @State private var verification: SecondaryVerificationModel?
    @State private var retry = 0
    @State private var manualRefreshRequested = false

    init(campus: CampusSession, student: StudentProfile, avatar: StudentAvatar?,
         onReauthenticate: @escaping () -> Void) {
        self.campus = campus
        self.student = student
        self.avatar = avatar
        self.onReauthenticate = onReauthenticate
        _code = State(initialValue: campus.cachedIdentityCode)
    }

    var body: some View {
        IdentityPassSheet {
            let expiration = code?.expiresAt ?? campus.cachedIdentityCode?.expiresAt ?? .now
            TimelineView(.explicit([Date.now, expiration].sorted())) { context in
                let now = max(context.date, .now)
                // The next code may already be cached when a timeline tick beats the swap task.
                let visible = code.flatMap { $0.expiresAt > now ? $0 : nil } ?? campus.cachedIdentityCode
                let valid = scenePhase == .active ? visible : nil
                IdentityPassCard(student: student, avatar: avatar, code: valid,
                                 failure: scenePhase == .active ? failure : nil,
                                 isLoading: campus.pendingVerification == nil) {
                    requestManualRefresh()
                } signIn: {
                    dismiss()
                    onReauthenticate()
                }
            }
        } close: {
            dismiss()
        } refresh: {
            requestManualRefresh()
        }
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 440, minHeight: 470, idealHeight: 590)
        #else
        .presentationDetents([.large])
        #endif
        #if os(iOS)
        .background {
            IdentityCodeBrightness(isActive: scenePhase == .active && verification == nil)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        #endif
        .privacySensitive()
        .sheet(item: $verification) { model in
            SecondaryVerificationView(model: model)
        }
        .onChange(of: campus.requestedVerification?.id, initial: true) {
            verification = campus.requestedVerification
        }
        .task(id: scenePhase == .active ? retry : nil) { await refreshWhileActive() }
    }

    private func requestManualRefresh() {
        campus.retryFailedRecovery()
        manualRefreshRequested = true
        retry += 1
    }

    private func refreshWhileActive() async {
        guard scenePhase == .active, !Task.isCancelled else { return }
        let isManual = manualRefreshRequested
        manualRefreshRequested = false
        failure = nil
        do {
            var current = try await CampusSession.$isManualRefresh.withValue(isManual) {
                if !isManual, let cached = campus.cachedIdentityCode { return cached }
                do {
                    return try await campus.loadIdentityCode(refreshing: isManual ? code : nil)
                } catch is SecondaryVerificationRequired where isManual {
                    // A concurrent automatic request may have been waiting on the same request.
                    return try await campus.loadIdentityCode(refreshing: code)
                }
            }
            while true {
                try Task.checkCancellation()
                code = current
                let prefetch = campus.identityCodePrefetchDate(for: current)
                try await Task.sleep(for: .seconds(max(0, prefetch.timeIntervalSinceNow)))
                try Task.checkCancellation()

                // A transport error can follow a successful issuance. Only WF can
                // distinguish preparation from issuance, so don't replay here.
                let next = try await campus.loadIdentityCode(refreshing: current)
                try Task.checkCancellation()
                // Leave time for the UI to render before expiry. A late response is used immediately.
                let swap = min(current.expiresAt.addingTimeInterval(-0.75),
                               campus.identityCodePrefetchDate(for: next))
                try await Task.sleep(for: .seconds(max(0, swap.timeIntervalSinceNow)))
                try Task.checkCancellation()
                if next.expiresAt > .now {
                    current = next
                } else {
                    current = try await campus.loadIdentityCode(refreshing: next)
                }
            }
        } catch is SecondaryVerificationRequired {
            return
        } catch {
            guard !Task.isCancelled else { return }
            switch error {
            case WUSTLoginClientError.notAuthenticated,
                 PersonalCenterError.authenticationRequired, PersonalCenterError.unexpectedStatusCode(401):
                failure = .authentication
            default:
                failure = .unavailable
            }
        }
    }
}

#if os(iOS)
private struct IdentityCodeBrightness: UIViewRepresentable {
    let isActive: Bool

    func makeUIView(context: Context) -> BrightnessView {
        BrightnessView()
    }

    func updateUIView(_ view: BrightnessView, context: Context) {
        view.isActive = isActive
    }

    static func dismantleUIView(_ view: BrightnessView, coordinator: ()) {
        view.isActive = false
    }

    final class BrightnessView: UIView {
        var isActive = false {
            didSet { updateBrightness() }
        }

        private var previousBrightness: (screen: UIScreen, value: CGFloat)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            updateBrightness()
        }

        private func updateBrightness() {
            let screen = isActive ? window?.windowScene?.screen : nil
            if let previous = previousBrightness, previous.screen !== screen {
                previous.screen.brightness = previous.value
                previousBrightness = nil
            }
            if let screen, previousBrightness == nil {
                previousBrightness = (screen, screen.brightness)
                screen.brightness = 1
            }
        }
    }
}
#endif

private struct IdentityPassSheet<Content: View>: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @ViewBuilder let content: () -> Content
    let close: () -> Void
    var refresh: (() -> Void)? = nil

    var body: some View {
        ScrollView {
            content()
                .frame(maxWidth: 380)
                .padding(24)
                .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(spacing: 8) {
                Button(action: close) {
                    if typeSize.isAccessibilitySize {
                        Label("关闭", systemImage: "xmark").labelStyle(.iconOnly)
                    } else {
                        Text("关闭")
                    }
                }
                .keyboardShortcut(.cancelAction)
                .frame(width: typeSize.isAccessibilitySize ? 48 : 80, height: 44, alignment: .leading)

                Text("校园身份码")
                    .font(.headline)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .frame(maxWidth: .infinity)

                ZStack {
                    if let refresh {
                        Button("刷新校园身份码", systemImage: "arrow.clockwise", action: refresh)
                            .labelStyle(.iconOnly)
                    }
                }
                .frame(width: typeSize.isAccessibilitySize ? 48 : 80, height: 44, alignment: .trailing)
            }
            .buttonStyle(.bordered)
            .font(typeSize.isAccessibilitySize ? .system(size: 18, weight: .semibold) : .body)
            .padding(.horizontal, typeSize.isAccessibilitySize ? 12 : 24)
            .padding(.top, 8)
            .background(.regularMaterial)
        }
        .background {
            Color.fiveEggsSystemGroupedBackground
                .overlay(alignment: .top) {
                    LinearGradient(colors: [Color.indigo.opacity(0.16), .clear],
                                   startPoint: .top, endPoint: .bottom)
                        .frame(height: 450)
                }
                .ignoresSafeArea()
        }
    }
}

private struct IdentityPassCard: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.appPalette) private var palette
    let student: StudentProfile
    let avatar: StudentAvatar?
    let code: CampusIdentityCode?
    let failure: IdentityCodeFailure?
    var isLoading = true
    let retry: () -> Void
    let signIn: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            VStack(spacing: 18) {
                Label {
                    sceneTitle
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                } icon: {
                    Image(systemName: "checkmark.shield")
                        .accessibilityHidden(true)
                }
                .font(.headline)
                .foregroundStyle(.white)

                codeSurface
                    .frame(maxWidth: 264)
                if typeSize.isAccessibilitySize, let code {
                    countdownLabel(for: code)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
            .background {
                LinearGradient(colors: [
                    Color(red: 0.24, green: 0.21, blue: 0.52),
                    Color(red: 0.12, green: 0.13, blue: 0.30)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
            .clipShape(.rect(cornerRadius: 28))
            .shadow(color: .indigo.opacity(0.16), radius: 16, y: 8)

            HStack(spacing: 12) {
                if !typeSize.isAccessibilitySize {
                    StudentAvatarView(avatar: avatar, size: 42)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(student.name).font(.headline)
                    if typeSize.isAccessibilitySize {
                        Text(student.studentID)
                            .font(.footnote.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("学号 \(student.studentID)")
                    } else {
                        Text("学号 \(student.studentID)")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(16)
            .background(.background, in: .rect(cornerRadius: 20))
            .accessibilityElement(children: .combine)

            Text("请将二维码对准闸机扫码口")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var sceneTitle: Text {
        guard let name = code?.sceneName, !name.isEmpty else { return Text("扫码通行") }
        return Text(verbatim: name)
    }

    private var codeSurface: some View {
        ZStack {
            Color.clear.aspectRatio(1, contentMode: .fit)
            if let code {
                Image(code.image, scale: 1, label: Text("校园身份二维码"))
                    .resizable()
                    .interpolation(.none)
                    .scaledToFit()
                    .padding(16)
            } else if let failure {
                let message: LocalizedStringKey = failure == .authentication ? "学校登录已过期" : "暂时无法获取二维码"
                let action: LocalizedStringKey = failure == .authentication ? "重新登录" : "重试"
                VStack(spacing: 8) {
                    Image(systemName: "exclamationmark.circle")
                        .font(.title2)
                        .accessibilityHidden(true)
                    Text(message)
                        .font(.subheadline)
                        .multilineTextAlignment(.center)
                    Button(action, action: failure == .authentication ? signIn : retry)
                        .buttonStyle(.bordered)
                        .tint(palette.accent(in: .light))
                }
                .padding(8)
                .foregroundStyle(Color.black.opacity(0.82))
                .environment(\.colorScheme, .light)
            } else if isLoading {
                ProgressView("正在获取二维码")
                    .font(.subheadline)
                    .environment(\.colorScheme, .light)
            }
        }
        .background(.white, in: .rect(cornerRadius: 18))
        .overlay {
            if let code {
                countdownBorder(for: code)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottom) {
            if let code, !typeSize.isAccessibilitySize {
                countdownLabel(for: code)
                    .visualEffect { content, geometry in
                        content.offset(y: geometry.size.height / 2 + 3)
                    }
            }
        }
    }

    private func countdownBorder(for code: CampusIdentityCode) -> some View {
        let outline = IdentityCountdownOutline(cornerRadius: 21)
        let lifetime = code.expiresAt.timeIntervalSince(code.fetchedAt)

        return outline.stroke(.white.opacity(0.25), lineWidth: 3)
            .overlay {
                TimelineView(.animation(minimumInterval: reduceMotion ? 1 : nil)) { context in
                    let remaining = max(0, code.expiresAt.timeIntervalSince(context.date))
                    let fraction = lifetime > 0 ? min(1, remaining / lifetime) : 0
                    outline.trim(from: 0, to: fraction)
                        .stroke(countdownTint(remaining: remaining),
                                style: StrokeStyle(lineWidth: 3, lineCap: .round))
                }
            }
            .padding(-3)
    }

    private func countdownLabel(for code: CampusIdentityCode) -> some View {
        TimelineView(.periodic(from: code.fetchedAt, by: 1)) { context in
            let remaining = max(0, code.expiresAt.timeIntervalSince(context.date))
            let seconds = Int(ceil(remaining))

            Text("\(seconds) 秒").rollingValue()
                .font(.footnote.weight(.medium).monospacedDigit())
                .foregroundStyle(countdownTint(remaining: remaining))
                .padding(.horizontal, 10)
                .padding(.vertical, 3)
                .background(Color(red: 0.16, green: 0.15, blue: 0.36), in: Capsule())
                .accessibilityLabel("剩余 \(seconds) 秒")
        }
    }

    private func countdownTint(remaining: TimeInterval) -> Color {
        remaining <= 10 ? Color(red: 1, green: 0.78, blue: 0.49) : Color(red: 0.72, green: 0.78, blue: 1)
    }
}

#if DEBUG
#Preview {
    @Previewable @State var theme: AppTheme = .system
    MeView(student: .preview, avatar: .constant(nil), theme: $theme, showsIdentityCode: .constant(false), campus: nil,
           onReauthenticate: {}, onSignOut: {})
}

#endif

private struct CampusIdentityCodePreview: View {
    @Environment(\.dismiss) private var dismiss
    @State private var sample = Self.makeSample()

    var body: some View {
        IdentityPassSheet {
            TimelineView(.explicit([sample.fetchedAt, sample.expiresAt])) { context in
                let code = sample.expiresAt > context.date ? sample : nil
                IdentityPassCard(student: .demo, avatar: nil, code: code,
                                 failure: nil, retry: {}, signIn: {})
            }
        } close: { dismiss() }
    }

    private static func makeSample() -> CampusIdentityCode {
        let filter = CIFilter(name: "CIQRCodeGenerator")!
        filter.setValue(Data("FiveEggs preview".utf8), forKey: "inputMessage")
        let scaled = filter.outputImage!.transformed(by: CGAffineTransform(scaleX: 12, y: 12))
        let image = CIContext().createCGImage(scaled, from: scaled.extent)!
        return CampusIdentityCode(image: image, sceneName: String(localized: "扫码通行"),
                                  fetchedAt: .now, expiresAt: .now.addingTimeInterval(15))
    }
}

#if DEBUG
#Preview("校园身份码") {
    CampusIdentityCodePreview()
}
#endif
