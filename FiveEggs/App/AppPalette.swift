import SwiftUI

enum AppPalette: String, CaseIterable {
    nonisolated static let storageKey = "appPalette"

    case single
    case pomegranate
    case jadeMountain
    case snowViolet
    case begonia
    case skyNavy
    case autumnBamboo
    case brocadeInk
    case roseMars
    case pineBamboo
    case creamTiffany
    case cloudDawn
    case prussian
    case sunset
    case peachBellflower
    case craneRed
    case fadedRose
    case khakiBrown
    case daylilyPine
    case porcelain

    static var twoColorPresets: [AppPalette] { allCases.filter { $0 != .single } }

    var presetName: LocalizedStringKey { preset?.name ?? "系统蓝" }

    private var preset: Preset? {
        switch self {
        case .single: nil
        case .pomegranate: Preset("明月珰 × 石榴裙", light: 0xD6D4CD, dark: 0xB3392F)
        case .jadeMountain: Preset("玉色 × 碧山", light: 0xFAF8F4, dark: 0x8BAF56)
        case .snowViolet: Preset("雪青 × 紫罗兰", light: 0xBDB5D7, dark: 0x7356B1)
        case .begonia: Preset("粉红 × 海棠红", light: 0xFFC4BB, dark: 0xE36F85)
        case .skyNavy: Preset("碧落 × 绀宇", light: 0xAFD0F2, dark: 0x003C75)
        case .autumnBamboo: Preset("秋波蓝 × 若竹", light: 0xA5CCDC, dark: 0x84BB9F)
        case .brocadeInk: Preset("十样锦 × 烟墨色", light: 0xFAC7B7, dark: 0x5D4F57)
        case .roseMars: Preset("玫瑰粉 × 马尔斯绿", light: 0xFAD2E8, dark: 0x018081)
        case .pineBamboo: Preset("浅松绿 × 竹色", light: 0xA0CDCC, dark: 0x20BBA1)
        case .creamTiffany: Preset("奶酪色 × 蒂芙尼蓝", light: 0xFBF7D8, dark: 0x81D8D1)
        case .cloudDawn: Preset("浅云 × 东方既白", light: 0xEDEDF4, dark: 0x8EA4CA)
        case .prussian: Preset("雾灰色 × 普鲁士蓝", light: 0xE3DAD6, dark: 0x013054)
        case .sunset: Preset("甘石粉 × 落霞红", light: 0xEEE3DF, dark: 0xDA5917)
        case .peachBellflower: Preset("桃夭 × 桔梗色", light: 0xF8CED7, dark: 0x6966B6)
        case .craneRed: Preset("女贞黄 × 鹤顶红", light: 0xFBEEAF, dark: 0xD44636)
        case .fadedRose: Preset("退红 × 西子", light: 0xF1D9E8, dark: 0xA2CFD5)
        case .khakiBrown: Preset("浅卡其色 × 凡戴克棕", light: 0xD6C3B2, dark: 0x4B2C23)
        case .daylilyPine: Preset("萱草黄 × 松绿", light: 0xC29E64, dark: 0x4C7543)
        case .porcelain: Preset("凝脂 × 天水碧", light: 0xF7F3EB, dark: 0x5BA5B2)
        }
    }

    func accent(in scheme: ColorScheme, contrast: ColorSchemeContrast = .standard) -> Color {
        if contrast == .increased {
            if scheme == .dark {
                return (preset?.dark.color ?? .blue).mix(with: .white, by: 0.76, in: .device)
            }
            let background = preset?.light.luminance ?? 0.9
            return (preset?.dark ?? RGB(0x0066CC)).dimmed(to: (background + 0.05) / 7 - 0.05)
        }
        guard let preset else { return .blue }
        if scheme == .light { return preset.lightAccent }
        return preset.dark.color.mix(with: .white, by: 0.55, in: .device)
    }

    func background(in scheme: ColorScheme) -> Color {
        let systemBackground = Color.fiveEggsSystemGroupedBackground
        guard let preset else { return systemBackground }
        return scheme == .dark
            ? systemBackground.mix(with: preset.light.color, by: 0.08, in: .device)
            : preset.light.color
    }

    /// 给固定白字的实心按钮提供足够的对比度。
    var buttonFill: Color {
        preset?.lightAccent ?? Color.blue.mix(with: .black, by: 0.24, in: .device)
    }

    var swatch: (light: Color, dark: Color) {
        guard let preset else { return (.fiveEggsSystemGroupedBackground, .blue) }
        return (preset.light.color, preset.dark.color)
    }

    private struct Preset {
        let name: LocalizedStringKey
        let light: RGB
        let dark: RGB

        init(_ name: LocalizedStringKey, light: UInt32, dark: UInt32) {
            self.name = name
            self.light = RGB(light)
            self.dark = RGB(dark)
        }

        var lightAccent: Color {
            // 原色保留给色卡与背景。小字号强调文字需要与背景至少有 4.5:1 的对比度。
            let ceiling = (light.luminance + 0.05) / 4.5 - 0.05
            return dark.dimmed(to: ceiling)
        }
    }

    private struct RGB {
        let red: Double
        let green: Double
        let blue: Double

        init(_ hex: UInt32) {
            red = Double((hex >> 16) & 0xff) / 255
            green = Double((hex >> 8) & 0xff) / 255
            blue = Double(hex & 0xff) / 255
        }

        var color: Color { Color(.sRGB, red: red, green: green, blue: blue) }

        var luminance: Double {
            0.2126 * Self.linear(red) + 0.7152 * Self.linear(green) + 0.0722 * Self.linear(blue)
        }

        func dimmed(to ceiling: Double) -> Color {
            let luminance = luminance
            guard luminance > ceiling else { return color }
            let intensity = max(0, ceiling) / luminance
            return Color(
                .sRGBLinear,
                red: Self.linear(red) * intensity,
                green: Self.linear(green) * intensity,
                blue: Self.linear(blue) * intensity
            )
        }

        private static func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
    }
}

extension EnvironmentValues {
    @Entry var appPalette: AppPalette = .single

    var destructiveForeground: Color {
        guard colorSchemeContrast == .increased else { return .red }
        return colorScheme == .dark ? Color(red: 1, green: 0.52, blue: 0.5) : Color(red: 0.69, green: 0.08, blue: 0.09)
    }
}

struct AppPaletteBackground: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color {
        environment.appPalette.background(in: environment.colorScheme)
    }
}

extension View {
    func fiveEggsPalette(_ palette: AppPalette) -> some View {
        modifier(AppPaletteModifier(palette: palette))
    }

    func fiveEggsListBackground() -> some View {
        modifier(AppPaletteListBackground())
    }
}

private struct AppPaletteModifier: ViewModifier {
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.colorScheme) private var scheme
    let palette: AppPalette

    func body(content: Content) -> some View {
        let accent = palette.accent(in: scheme, contrast: contrast)
        content
            .environment(\.appPalette, palette)
            .accentColor(accent)
            .tint(accent)
    }
}

private struct AppPaletteListBackground: ViewModifier {
    @Environment(\.appPalette) private var palette

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(palette == .single ? .automatic : .hidden)
            .background {
                if palette != .single {
                    Rectangle().fill(AppPaletteBackground()).ignoresSafeArea()
                }
            }
    }
}
