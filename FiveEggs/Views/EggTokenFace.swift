import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
import UniformTypeIdentifiers
#endif

struct StudySky: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let accent = palette.accent(in: scheme)
        let base = palette.background(in: scheme)
        LinearGradient(stops: [
            .init(color: base.mix(with: accent, by: scheme == .dark ? 0.14 : 0.13), location: 0),
            .init(color: base, location: 0.55)
        ], startPoint: .top, endPoint: .bottom)
        .ignoresSafeArea()
    }
}

struct EggTokenPanel<Content: View>: View {
    let open: Bool
    @ViewBuilder let content: () -> Content
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 520
            ScrollView {
                VStack(spacing: 0) {
                    mascot(size: compact ? 128 : 194)
                    VStack(spacing: 16, content: content)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, proxy.size.width < 360 ? 18 : 28)
                        .padding(.top, 36)
                        .padding(.bottom, 28)
                        .background(Color.fiveEggsSecondarySystemGroupedBackground,
                                    in: RoundedRectangle(cornerRadius: 32, style: .continuous))
                }
                .frame(maxWidth: 380)
                .padding(.horizontal, 22)
                .padding(.top, compact ? 4 : max(16, (proxy.size.height - 525) * 0.33))
                .padding(.bottom, 24)
                .frame(maxWidth: .infinity)
            }
        }
        .background(StudySky())
    }

    private func mascot(size: CGFloat) -> some View {
        ZStack {
            Ellipse()
                .fill(.black.opacity(0.12))
                .frame(width: size * 0.56, height: 12)
                .blur(radius: 7).offset(y: size * 0.41)
            Image(open ? "TokenShown" : "TokenHiding")
                .resizable().scaledToFit()
                .frame(width: size, height: size)
                .id(open)
                .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: open)
        .offset(y: 15)
        .padding(.bottom, -16)
        .zIndex(1)
        .accessibilityHidden(true)
    }
}

struct TokenButtonStyle: ButtonStyle {
    var secondary = false
    @Environment(\.appPalette) private var palette
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 52)
            .foregroundStyle(secondary ? Color.primary : .white)
            .background(secondary ? Color.fiveEggsTertiarySystemFill : palette.buttonFill, in: Capsule())
            .contentShape(Capsule())
            .opacity(!enabled ? 0.58 : configuration.isPressed ? 0.8 : 1)
    }
}

struct EggTokenFace: View {
    @Environment(\.appPalette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var copyID: UUID?
    let token: TokenPresentation
    let action: () -> Void

    var body: some View {
        EggTokenPanel(open: token.visible) {
            if token.isDemo {
                Text("演示动态口令")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary.opacity(0.72))
            }
            digits
            if token.isDemo {
                Text("演示模式").font(.footnote).foregroundStyle(.secondary)
            } else {
                countdown
            }
            Button(action: action) {
                if token.authenticating {
                    HStack(spacing: 8) {
                        ProgressView().tint(.white)
                        Text("正在验证身份…")
                    }
                } else if token.visible {
                    Label("隐藏验证码", systemImage: "eye.slash")
                } else {
                    Label("验证并查看", systemImage: token.symbol)
                }
            }
            .buttonStyle(TokenButtonStyle(secondary: token.visible))
            .disabled(token.authenticating)
            .accessibilityIdentifier("token.toggle")
        }
        .overlay(alignment: .bottom) {
            ZStack {
                if copyID != nil && token.visible {
                    copyConfirmation
                        .transition(reduceMotion ? .opacity : .asymmetric(
                            insertion: .offset(y: 14).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
            }
            .animation(.easeOut(duration: 0.22), value: copyID != nil)
            .padding(.bottom, 44)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: copyID) { _, newID in
            newID != nil
        }
    }

    @ViewBuilder private var copyConfirmation: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        let label = Label("已复制", systemImage: "checkmark.circle")
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
        #if os(visionOS)
        label.glassBackgroundEffect(in: shape)
        #else
        if #available(iOS 26, macOS 26, *) {
            label.glassEffect(.regular, in: shape)
        } else {
            label.background(.regularMaterial, in: shape)
        }
        #endif
    }

    @ViewBuilder private var digits: some View {
        let row = TokenDigits(token: token)
            .foregroundStyle(token.visible ? Color.primary : Color.secondary)
        if !token.visible {
            Button(action: action) {
                row.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(token.authenticating)
            .accessibilityLabel("验证并查看")
            .accessibilityValue("验证码已隐藏")
            .accessibilityIdentifier("token.dots")
        } else {
            Button(action: copyCode) {
                row.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("复制验证码")
            .accessibilityValue(token.spokenCode)
            .accessibilityIdentifier("token.copy")
            .task(id: copyID) {
                guard copyID != nil else { return }
                do { try await Task.sleep(for: .seconds(1)) }
                catch { return }
                copyID = nil
            }
            .onDisappear { copyID = nil }
            .onChange(of: token.expiresAt) { copyID = nil }
        }
    }

    private func copyCode() {
        guard let code = token.code, token.isDemo || (token.expiresAt ?? .distantPast) > .now else { return }
        #if os(macOS)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        guard pasteboard.setString(code, forType: .string) else { return }
        #else
        var options: [UIPasteboard.OptionsKey: Any] = [.localOnly: true]
        if let expiry = token.expiresAt { options[.expirationDate] = expiry }
        UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: code]], options: options)
        #endif
        copyID = UUID()
        AccessibilityNotification.Announcement(String(localized: "已复制")).post()
    }

    private var countdown: some View {
        Capsule()
            .fill(.quaternary)
            .frame(height: 4)
            .overlay(alignment: .leading) {
                if token.visible {
                    TimelineView(.animation(minimumInterval: reduceMotion ? 1 : 1.0 / 30)) { context in
                        Capsule()
                            .fill(palette.accent(in: scheme))
                            .scaleEffect(x: token.fraction(at: context.date), y: 1, anchor: .leading)
                    }
                }
            }
            .accessibilityHidden(true)
    }
}
