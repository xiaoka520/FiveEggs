import SwiftUI

#if os(macOS)
import AppKit
typealias FiveEggsPlatformView = NSViewRepresentable
#else
import UIKit
typealias FiveEggsPlatformView = UIViewRepresentable
#endif

extension Animation {
    static var adaptiveLayout: Animation { .smooth(duration: 0.25) }
}

private struct AdaptiveLayoutThreshold: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var wide: Bool
    let matches: @Sendable (CGSize) -> Bool

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Bool.self) { [matches] in matches($0.size) } action: { old, new in
            // 首次测量直接排版，之后只在跨过分界点时过渡。
            withAnimation(old != new && !reduceMotion ? .adaptiveLayout : nil) { wide = new }
        }
    }
}

extension View {
    func adaptiveLayout(_ wide: Binding<Bool>, when matches: @escaping @Sendable (CGSize) -> Bool) -> some View {
        modifier(AdaptiveLayoutThreshold(wide: wide, matches: matches))
    }

    /// Mac 由 NavigationStack 在标题栏提供返回按钮，根页面和弹窗不额外占行。
    @ViewBuilder
    func fiveEggsInlineTitle() -> some View {
        #if os(macOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
        #endif
    }

    func fiveEggsSheetTitle() -> some View {
        fiveEggsInlineTitle()
    }

    @ViewBuilder
    func fiveEggsNoCapitalization() -> some View {
        #if os(macOS)
        self
        #else
        textInputAutocapitalization(.never)
        #endif
    }
}

#if os(macOS)
struct DesktopCardHover: ViewModifier {
    var radius: CGFloat
    var enabled = true
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var hovering = false

    func body(content: Content) -> some View {
        let active = enabled && hovering
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .overlay {
                shape.fill(Color.accentColor.opacity(active ? 0.065 : 0))
                    .overlay {
                        if contrast == .increased && active {
                            shape.strokeBorder(Color.primary, lineWidth: 1)
                        }
                    }
                    .allowsHitTesting(false)
            }
            .onHover { hovering = $0 }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: active)
    }
}
#endif

extension Color {
    #if os(macOS)
    static var fiveEggsSystemGroupedBackground: Color { Color(nsColor: .windowBackgroundColor) }
    static var fiveEggsSecondarySystemGroupedBackground: Color { Color(nsColor: .controlBackgroundColor) }
    static var fiveEggsTertiarySystemFill: Color { Color.primary.opacity(0.07) }
    static var fiveEggsSeparator: Color { Color(nsColor: .separatorColor) }
    #else
    static var fiveEggsSystemGroupedBackground: Color { Color(uiColor: .systemGroupedBackground) }
    static var fiveEggsSecondarySystemGroupedBackground: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    static var fiveEggsTertiarySystemFill: Color { Color(uiColor: .tertiarySystemFill) }
    static var fiveEggsSeparator: Color { Color(uiColor: .separator) }
    #endif
}

extension View {
    @ViewBuilder
    func desktopToolWidth(_ width: CGFloat = 760) -> some View {
        #if os(macOS)
        frame(maxWidth: width).frame(maxWidth: .infinity)
        #else
        self
        #endif
    }

    @ViewBuilder
    func fiveEggsGroupedList() -> some View {
        #if os(macOS)
        listStyle(.inset).fiveEggsListBackground()
        #else
        listStyle(.insetGrouped).fiveEggsListBackground()
        #endif
    }
}

extension View {
    @ViewBuilder
    func fiveEggsSettingsForm() -> some View {
        #if os(macOS)
        formStyle(.grouped)
            .environment(\.defaultMinListRowHeight, 42)
            .fiveEggsListBackground()
        #else
        fiveEggsListBackground()
        #endif
    }
}

struct AccessibleDetailLayout: ViewModifier {
    @Environment(\.dynamicTypeSize) private var size

    func body(content: Content) -> some View {
        if size.isAccessibilitySize {
            content.labeledContentStyle(StackedDetailStyle())
        } else {
            content
        }
    }

    private struct StackedDetailStyle: LabeledContentStyle {
        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                configuration.label.labelStyle(.titleOnly).font(.caption).foregroundStyle(.secondary)
                configuration.content.font(.subheadline).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}

extension View {
    /// 网页和相机没有固有内容高度，交给系统按当前窗口和键盘调整可用视口。
    @ViewBuilder
    func viewportSheet() -> some View {
        #if os(iOS)
        presentationSizing(.page)
        #else
        self
        #endif
    }
}

struct ViewportNavigationSheet<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        NavigationStack { content() }.viewportSheet()
    }
}

/// 内容根节点为单个 ScrollView、Form 或 List 的底部弹窗。
struct ContentSizedSheet<Content: View>: View {
    var resizeAnimation: Animation? = nil
    @ViewBuilder let content: () -> Content
    #if os(iOS)
    @State private var height: CGFloat?
    #endif

    var body: some View {
        NavigationStack {
            content()
                #if os(iOS)
                // 顶部包含导航栏，底部键盘和安全区由系统处理。
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    ceil(geometry.contentSize.height + geometry.contentInsets.top)
                } action: { _, target in
                    guard target > 0, height != target else { return }
                    if let resizeAnimation, height != nil {
                        withAnimation(resizeAnimation) { height = target }
                    } else {
                        height = target
                    }
                }
                #endif
        }
        #if os(iOS)
        .presentationDetents([height.map { .height($0) } ?? .medium, .large])
        #endif
    }
}

/// Mac 的普通列表没有 iOS 分组卡片和内容宽度限制。
struct FiveEggsGroupedPage<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(macOS)
        Form { content() }
            .fiveEggsSettingsForm()
            .background(AppPaletteBackground())
        #else
        List { content() }
            .fiveEggsGroupedList()
        #endif
    }
}
