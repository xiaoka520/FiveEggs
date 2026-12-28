import SwiftUI

#if os(macOS)
import AppKit
typealias FiveEggsPlatformView = NSViewRepresentable
#else
import UIKit
typealias FiveEggsPlatformView = UIViewRepresentable
#endif

extension View {
    @ViewBuilder
    func fiveEggsInlineTitle() -> some View {
        #if os(macOS)
        self
            .navigationBarBackButtonHidden()
            .safeAreaInset(edge: .top, alignment: .leading, spacing: 0) {
                FiveEggsBackButton()
                    .padding(.leading, 12)
                    .padding(.vertical, 8)
            }
        #else
        navigationBarTitleDisplayMode(.inline)
        #endif
    }

    /// 以 sheet 呈现的页面用这个：sheet 自带关闭方式，不要再加「上一级」。
    @ViewBuilder
    func fiveEggsSheetTitle() -> some View {
        #if os(macOS)
        self
        #else
        navigationBarTitleDisplayMode(.inline)
        #endif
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
/// 页面顶部左侧的「上一级」。只用于二级页面，根页面不调用 `fiveEggsInlineTitle()`。
private struct FiveEggsBackButton: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Button {
            dismiss()
        } label: {
            Label("上一级", systemImage: "chevron.backward")
        }
        .labelStyle(.iconOnly)
        .help("返回上一级")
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
        formStyle(.grouped).fiveEggsListBackground()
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
