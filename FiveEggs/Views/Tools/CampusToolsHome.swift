import SwiftUI
import WUSTFoundation
#if os(iOS)
import UIKit
#endif

private let toolReorderHoldDuration: TimeInterval = 0.5
private let toolEditingHoldDuration: TimeInterval = 0.12

struct CampusToolsHome: View {
    let toolTransition: Namespace.ID
    let tools: [CampusTool]
    let campus: CampusSession?
    let showsSignIn: Bool
    let onSignIn: () -> Void
    let onSelect: (CampusTool) -> Void

    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var scheme
    @Environment(\.appPalette) private var palette
    @Environment(\.dynamicTypeSize) private var type
    @AppStorage("tools.cardOrder.v1") private var savedOrder = ""

    @Namespace private var gridSpace
    @State private var frames: [CampusTool: CGRect] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var drag: Lift?
    @State private var editing = false
    @State private var pressed: CampusTool?
    @State private var platformPosition = ScrollPosition(edge: .leading)
    @State private var platformOffset: CGFloat = 0

    private var background: Color {
        if palette != .single { return palette.background(in: scheme) }
        return scheme == .dark ? .black : .white
    }

    private var cardColor: Color {
        if palette != .single { return .fiveEggsSecondarySystemGroupedBackground }
        return Color(white: scheme == .dark ? 0.133 : 0.95)
    }

    var body: some View {
        TimelineView(.everyMinute) { context in
            grid(now: max(context.date, Date.now))
        }
            .task(id: scenePhase == .active ? campus.map(ObjectIdentifier.init) : nil) {
                guard scenePhase == .active, let campus else { return }
                while !Task.isCancelled {
                    await campus.checkEvaluations()
                    let delay = campus.nextEvaluationCheck?.timeIntervalSinceNow ?? 900
                    try? await Task.sleep(for: .seconds(max(1, min(delay, 900))))
                }
            }
            .task(id: tools.contains(.chaoxing) ? campus.map { ObjectIdentifier($0) } : nil) {
                guard tools.contains(.chaoxing), let store = campus?.chaoxingTasks,
                      store.deadlines == nil else { return }
                _ = await store.cached()
            }
            .background(background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) {
                if editing {
                    Button("完成", action: finishEditing)
                        .buttonStyle(.borderedProminent)
                        .tint(palette.buttonFill)
                        .foregroundStyle(.white)
                        .accessibilityIdentifier("tools.done")
                        .padding(.bottom, 6)
                        .frame(maxWidth: .infinity)
                        .background {
                            Color.clear.contentShape(Rectangle()).onTapGesture { finishEditing() }
                        }
                }
            }
            .onDisappear { finishEditing() }
            .onChange(of: tools) { finishEditing() }
            #if os(macOS)
            .navigationTitle("工具")
            #endif
    }

    private func finishEditing() {
        drag = nil
        pressed = nil
        editing = false
    }

    private func platforms(_ order: ToolOrder, now: Date) -> [CampusTool] {
        let items = order.platforms(tools)
        if let drag, drag.tool.usesMiniCard { return drag.items }
        guard let campus, !editing else { return items }
        // Stable sorting keeps the saved order for ties and undated platforms.
        return items.map { tool -> (tool: CampusTool, due: Date) in
            (tool, campus.upcomingDeadlines(for: tool, now: now).min() ?? .distantFuture)
        }.sorted { $0.due < $1.due }.map(\.tool)
    }

    private func grid(now: Date) -> some View {
        GeometryReader { geometry in
            let columnCount = type.isAccessibilitySize ? 1 : min(4, max(2, Int(geometry.size.width / 200)))
            let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: columnCount)
            #if os(macOS)
            let split = geometry.size.width >= 720 && type <= .xLarge
            let wide = split && geometry.size.width >= 980
            #endif
            let order = drag?.order ?? ToolOrder(savedOrder)
            let shortcuts = platforms(order, now: now)
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if showsSignIn { signIn }
                    if type.isAccessibilitySize && !shortcuts.isEmpty {
                        toolGrid(shortcuts, columns: columns)
                            .accessibilityIdentifier("tools.platforms")
                    } else if !shortcuts.isEmpty {
                        #if os(macOS)
                        let available = min(geometry.size.width, 1050) - 44
                        let count = min(shortcuts.count, max(1, Int((available + 14) / 150)))
                        let platformColumns = Array(repeating: GridItem(.flexible(maximum: 200), spacing: 14), count: count)
                        toolGrid(shortcuts, columns: platformColumns)
                            .accessibilityIdentifier("tools.platforms")
                        #else
                        ScrollView(.horizontal) {
                            reorderable(shortcuts) {
                                HStack(spacing: 12) {
                                    ForEach(shortcuts) { tool in toolLink(tool, in: shortcuts) }
                                }
                                .scrollTargetLayout()
                            }
                        }
                        .contentMargins(.horizontal, 22, for: .scrollContent)
                        .scrollTargetBehavior(.viewAligned)
                        .scrollPosition($platformPosition)
                        .onScrollGeometryChange(for: CGFloat.self) { geometry in
                            geometry.contentOffset.x + geometry.contentInsets.leading
                        } action: { _, offset in
                            platformOffset = offset
                            if let drag, drag.tool.usesMiniCard, !drag.landing {
                                move(to: drag.pointer)
                            }
                        }
                        .task(id: platformEdge(width: min(geometry.size.width, 1050) - 44)) {
                            let direction = platformEdge(width: min(geometry.size.width, 1050) - 44)
                            guard direction != 0 else { return }
                            while !Task.isCancelled {
                                do { try await Task.sleep(for: .milliseconds(25)) } catch { return }
                                guard let drag, !drag.landing else { return }
                                let next = max(0, platformOffset + direction * 6)
                                guard next != platformOffset else { return }
                                platformPosition.scrollTo(x: next)
                            }
                        }
                        .scrollIndicators(.hidden)
                        .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                        .padding(.horizontal, -22)
                        .accessibilityIdentifier("tools.platforms")
                        #endif
                    }
                    #if os(macOS)
                    if split {
                        let academicCount = min(wide ? 6 : 3, max(1, order.visible(tools, in: .academics).count))
                        category(.academics, order: order, columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: academicCount))
                        let column = GridItem(.flexible(), spacing: 14)
                        let pair = [column, column]
                        let lifeCount = order.visible(tools, in: .life).count
                        let splitFive = wide && lifeCount == 3 && order.visible(tools, in: .services).count == 2
                        let available = min(geometry.size.width, 1050) - 44
                        HStack(alignment: .top, spacing: 14) {
                            category(.life, order: order, columns: splitFive ? [column, column, column] : pair)
                                .frame(width: splitFive ? (available + 14) * 3 / 5 - 14 : nil)
                            category(.services, order: order, columns: pair)
                        }
                    } else {
                        categories(order: order, columns: columns)
                    }
                    #else
                    categories(order: order, columns: columns)
                    #endif
                }
                #if os(macOS)
                .animation(reduceMotion ? nil : .adaptiveLayout, value: split)
                .animation(reduceMotion ? nil : .adaptiveLayout, value: wide)
                #endif
                .onChange(of: geometry.size.width) { drag = nil }
                .padding(.horizontal, 22)
                #if os(macOS)
                .padding(.top, 18)
                #else
                .padding(.top, 10)
                #endif
                .padding(.bottom, 20)
                .frame(maxWidth: 1050)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height, alignment: .top)
                .overlay(alignment: .topLeading) {
                    if let drag {
                        CampusToolCard(tool: drag.tool, background: cardColor)
                            .frame(width: drag.origin.width, height: drag.origin.height)
                            .modifier(ToolLiftEffect(raised: !drag.landing, reduceMotion: reduceMotion))
                            .position(drag.center)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
                .simultaneousGesture(
                    SpatialTapGesture(coordinateSpace: .named(gridSpace)).onEnded { tap in
                        guard editing, drag == nil,
                              !tools.contains(where: { frames[$0]?.contains(tap.location) == true }) else { return }
                        finishEditing()
                    }, isEnabled: editing
                )
                .coordinateSpace(name: gridSpace)
            }
            .scrollDisabled(drag != nil)
            #if os(iOS)
            .scrollIndicatorsFlash(onAppear: true)
            #endif
        }
    }

    private func platformEdge(width: CGFloat) -> CGFloat {
        guard let drag, drag.tool.usesMiniCard, !drag.landing else { return 0 }
        let left = drag.slots[0].minX + drag.initialOffset
        let right = left + width
        if drag.pointer.x < left + 28, platformOffset > 1 { return -1 }
        let shift = platformOffset - drag.initialOffset
        if drag.pointer.x > right - 28, let last = drag.slots.last, last.maxX - shift > right + 1 { return 1 }
        return 0
    }

    private func categories(order: ToolOrder, columns: [GridItem]) -> some View {
        ForEach(CampusTool.Category.allCases, id: \.self) { group in
            category(group, order: order, columns: columns)
        }
    }

    @ViewBuilder
    private func category(_ group: CampusTool.Category, order: ToolOrder, columns: [GridItem]) -> some View {
        let items = order.visible(tools, in: group)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text(group.title)
                    #if os(macOS)
                    .font(.headline)
                    #else
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    #endif
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
                toolGrid(items, columns: columns)
            }
        }
    }

    private func toolGrid(_ items: [CampusTool], columns: [GridItem]) -> some View {
        reorderable(items) {
            LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
                ForEach(items) { tool in toolLink(tool, in: items) }
            }
            .animation(reduceMotion || editing ? nil : .adaptiveLayout, value: columns.count)
        }
    }

    private func reorderable<Content: View>(_ items: [CampusTool], @ViewBuilder content: () -> Content) -> some View {
        #if os(iOS)
        content().gesture(ToolLiftGesture(space: gridSpace, editing: editing, onPress: { point in
            pressed = point.flatMap { location in items.first { frames[$0]?.contains(location) == true } }
        }) { state, point in
            switch state {
            case .began: if items.count > 1 { lift(at: point, in: items) }
            case .changed: move(to: point)
            case .ended: move(to: point); drop()
            case .failed, .cancelled: drag = nil
            default: break
            }
        })
        #else
        content().simultaneousGesture(
            LongPressGesture(minimumDuration: toolReorderHoldDuration)
                .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .named(gridSpace)))
                .onChanged { phase in
                    guard case .second(true, let value?) = phase else { return }
                    if drag == nil { lift(at: value.startLocation, in: items) }
                    move(to: value.location)
                }
                .onEnded { _ in drop() }, isEnabled: items.count > 1
        )
        #endif
    }

    private func toolLink(_ tool: CampusTool, in items: [CampusTool]) -> some View {
        let lifted = drag?.tool == tool
        let pressing = pressed == tool && drag == nil
        let feedback: Animation = pressing ? .easeOut(duration: 0.12) : .spring(duration: 0.23, bounce: 0.23)
        return CampusToolCard(tool: tool, background: cardColor)
            #if os(macOS)
            .modifier(DesktopCardHover(radius: type.isAccessibilitySize ? 18 : (tool.usesMiniCard ? 14 : 22),
                                       enabled: !editing && drag == nil))
            #endif
            .modifier(ToolWiggle(active: editing && !lifted && !pressing && !reduceMotion, tool: tool))
            .modifier(ToolLiftEffect(raised: pressing, reduceMotion: reduceMotion))
            .animation(reduceMotion ? nil : feedback, value: pressing)
            .opacity(lifted ? 0 : 1)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(gridSpace)) } action: {
                frames[tool] = $0
            }
            .contentShape(Rectangle())
            #if os(iOS)
            .matchedTransitionSource(id: tool, in: toolTransition)
            #endif
            .onTapGesture { if !editing && drag == nil { onSelect(tool) } }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(tool.title))
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("tools." + tool.rawValue)
            .accessibilityInputLabels(tool.inputLabels)
            .accessibilityAction {
                guard drag == nil else { return }
                if editing { finishEditing() } else { onSelect(tool) }
            }
            .accessibilityHint(editing ? Text("结束排序") : Text(""))
            .accessibilityActions {
                if let index = items.firstIndex(of: tool), drag == nil {
                    if index > 0 {
                        Button("前移一位") { moveCard(tool, in: items, to: index - 1) }
                    }
                    if index + 1 < items.count {
                        Button("后移一位") { moveCard(tool, in: items, to: index + 1) }
                    }
                }
            }
    }

    private func moveCard(_ tool: CampusTool, in items: [CampusTool], to index: Int) {
        let others = items.filter { $0 != tool }
        var order = ToolOrder(savedOrder)
        order.move([tool], before: index < others.count ? others[index] : nil, in: items)
        // Keep the manual order visible until Done restores deadline sorting.
        editing = true
        savedOrder = order.stored
        AccessibilityNotification.Announcement(String(localized: "已移至第 \(index + 1) 位，共 \(items.count) 项")).post()
    }

    private struct Lift {
        let tool: CampusTool
        let start: CGPoint
        var pointer: CGPoint
        let initialOffset: CGFloat
        let origin: CGRect
        // Fixed slots keep hit testing independent of the animated cards underneath.
        let slots: [CGRect]
        var items: [CampusTool]
        var order: ToolOrder
        var center: CGPoint
        var landing = false
    }

    private func lift(at point: CGPoint, in items: [CampusTool]) {
        let slots = items.compactMap { frames[$0] }
        guard drag == nil, slots.count == items.count,
              let index = slots.firstIndex(where: { $0.contains(point) }) else { return }
        let origin = slots[index]
        drag = Lift(tool: items[index], start: point, pointer: point, initialOffset: platformOffset,
                    origin: origin, slots: slots, items: items,
                    order: ToolOrder(savedOrder), center: CGPoint(x: origin.midX, y: origin.midY))
        #if os(iOS)
        editing = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        #endif
    }

    private func move(to point: CGPoint) {
        guard var lifted = drag, !lifted.landing else { return }
        let center = CGPoint(x: lifted.origin.midX + point.x - lifted.start.x,
                             y: lifted.origin.midY + point.y - lifted.start.y)
        lifted.pointer = point
        lifted.center = center
        drag = lifted
        let shift = lifted.tool.usesMiniCard ? platformOffset - lifted.initialOffset : 0
        let hit = CGPoint(x: center.x + shift, y: center.y)
        guard let from = lifted.items.firstIndex(of: lifted.tool),
              let to = lifted.slots.firstIndex(where: { $0.contains(hit) }), from != to else { return }
        let next = to + (from < to ? 1 : 0)
        let target = next < lifted.items.count ? lifted.items[next] : nil
        lifted.order.move([lifted.tool], before: target, in: lifted.items)
        lifted.items.remove(at: from)
        lifted.items.insert(lifted.tool, at: to)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) { drag = lifted }
        #if os(iOS)
        UISelectionFeedbackGenerator().selectionChanged()
        #endif
    }

    private func drop() {
        guard let lifted = drag, !lifted.landing, let index = lifted.items.firstIndex(of: lifted.tool) else { return }
        savedOrder = lifted.order.stored
        let shift = lifted.tool.usesMiniCard ? platformOffset - lifted.initialOffset : 0
        let slot = lifted.slots[index].offsetBy(dx: -shift, dy: 0)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2), completionCriteria: .removed) {
            drag?.landing = true
            drag?.center = CGPoint(x: slot.midX, y: slot.midY)
        } completion: {
            if drag?.landing == true { drag = nil }
        }
    }

    private var signIn: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("教务和校园服务需要学校账号").font(.headline)
            Text("登录后可以查成绩、考试安排和图书馆。").font(.subheadline).foregroundStyle(.secondary)
            Button("登录学校账号", action: onSignIn)
                .buttonStyle(.borderedProminent)
                .tint(palette.buttonFill)
                .foregroundStyle(.white)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardColor, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct CampusToolCard: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var typeSize
    let tool: CampusTool
    let background: Color

    @ScaledMetric(relativeTo: .subheadline) private var iconSize = 22.0

    private var artwork: (symbol: String, color: Color) {
        switch tool {
        case .laundry: ("washer.fill", .cyan)
        case .campusCard: ("creditcard.fill", .teal)
        case .chaoxing: ("checkmark.circle.fill", Color(red: 0.62, green: 0.32, blue: 0.98))
        case .zhihuishu: ("tree.fill", .mint)
        case .pta: ("terminal", .indigo)
        case .educg: ("chevron.left.forwardslash.chevron.right", .orange)
        case .weLearn: ("book.pages.fill", .blue)
        case .grades: ("chart.bar.fill", Color(red: 0.68, green: 0.36, blue: 1))
        case .exams: ("calendar", .cyan)
        case .credits: ("chart.pie.fill", .green)
        case .training: ("list.clipboard.fill", .orange)
        case .secondClass: ("star.bubble.fill", .pink)
        case .evaluation: ("checklist", .teal)
        case .library: ("books.vertical.fill", .indigo)
        case .shuttle: ("bus.fill", .yellow)
        case .notices: ("megaphone.fill", .red)
        }
    }

    @ViewBuilder var body: some View {
        if typeSize.isAccessibilitySize {
            HStack(spacing: 12) {
                icon(size: 26)
                Text(tool.title).font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { cardBackground(RoundedRectangle(cornerRadius: 18)) }
        } else if tool.usesMiniCard {
            miniCard
        } else {
            regularCard
        }
    }

    private func cardBackground(_ shape: RoundedRectangle) -> some View {
        shape.fill(background)
            .overlay {
                if contrast == .increased {
                    shape.strokeBorder(Color.primary.opacity(0.55), lineWidth: 1)
                }
            }
    }

    private var iconStyle: AnyShapeStyle {
        let color = artwork.color
        guard contrast == .increased else { return AnyShapeStyle(color.gradient) }
        let dark = scheme == .dark
        return AnyShapeStyle(color.mix(with: dark ? .white : .black, by: dark ? 0.32 : 0.5, in: .device))
    }

    private func icon(size: CGFloat) -> some View {
        Image(systemName: artwork.symbol)
            .font(.system(size: size, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(iconStyle)
            .frame(width: size + 2, height: size + 2, alignment: .leading)
            .accessibilityHidden(true)
    }

    private var miniCard: some View {
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return HStack(spacing: 9) {
            icon(size: iconSize * 0.82)
            Text(tool.title)
                .font(.subheadline.weight(.medium))
                #if os(macOS)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                #else
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: true)
                #endif
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        #if os(macOS)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        #else
        .frame(minWidth: 150, minHeight: 46, alignment: .leading)
        #endif
        .background { cardBackground(shape) }
        .contentShape(shape)
    }

    private var regularCard: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            Text(tool.title)
                #if os(macOS)
                .font(.body.weight(.semibold))
                #else
                .font(.subheadline.weight(.medium))
                #endif
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 16)
            icon(size: iconSize)
        }
        .padding(18)
        .frame(maxWidth: .infinity, minHeight: 106, alignment: .leading)
        .background { cardBackground(shape) }
        .contentShape(shape)
    }
}

#if os(iOS)
private struct ToolLiftGesture: UIGestureRecognizerRepresentable {
    let space: Namespace.ID
    let editing: Bool
    let onPress: (CGPoint?) -> Void
    let action: (UIGestureRecognizer.State, CGPoint) -> Void

    final class Recognizer: UILongPressGestureRecognizer {
        var touch: ((Bool) -> Void)?

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            super.touchesBegan(touches, with: event)
            if state == .possible { touch?(true) }
        }

        override func reset() {
            touch?(false)
            super.reset()
        }
    }

    func makeUIGestureRecognizer(context: Context) -> Recognizer {
        let gesture = Recognizer()
        gesture.touch = { [converter = context.converter] down in
            onPress(down ? converter.location(in: .named(space)) : nil)
        }
        gesture.minimumPressDuration = editing ? toolEditingHoldDuration : toolReorderHoldDuration
        return gesture
    }

    func updateUIGestureRecognizer(_ gesture: Recognizer, context: Context) {
        if gesture.state == .possible { gesture.minimumPressDuration = editing ? toolEditingHoldDuration : toolReorderHoldDuration }
    }

    func handleUIGestureRecognizerAction(_ gesture: Recognizer, context: Context) {
        if gesture.state == .began { onPress(nil) }
        action(gesture.state, context.converter.location(in: .named(space)))
    }
}
#endif

// Start lifting on touch-down. The drag overlay takes over at the same scale
// once the long press is recognized, without replaying the lift animation.
private struct ToolLiftEffect: ViewModifier {
    let raised: Bool
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        content
            .scaleEffect(raised && !reduceMotion ? 1.09 : 1)
            .shadow(color: .black.opacity(raised ? 0.24 : 0), radius: 12, y: 6)
    }
}

private struct ToolWiggle: ViewModifier {
    let active: Bool
    let tool: CampusTool

    func body(content: Content) -> some View {
        let phase = Double(CampusTool.allCases.firstIndex(of: tool) ?? 0) * 2.4
        // Sample the angle only while editing. No repeating animation survives Done.
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            content.rotationEffect(.degrees(active ? 0.95 * sin(time * 22 + phase) : 0))
        }
    }
}


extension CampusSession {
    func upcomingDeadlines(for tool: CampusTool, now: Date) -> [Date] {
        let dates: [Date]
        switch tool {
        case .chaoxing: dates = chaoxingTasks.deadlines ?? []
        case .zhihuishu: dates = zhihuishu.tasks?.compactMap(\.deadline) ?? []
        case .weLearn: dates = weLearn.tasks?.compactMap(\.deadline) ?? []
        case .educg: dates = educg.entry?.tasks.map(\.deadline) ?? []
        case .pta:
            dates = pta.entry?.rows.compactMap {
                $0.status(at: now) == .closed ? nil : ($0.submitDeadline ?? $0.deadline)
            } ?? []
        default: return []
        }
        return dates.filter { $0 > now }
    }
}
