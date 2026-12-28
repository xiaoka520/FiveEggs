import SwiftUI

struct WatchExamTicket: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    let exam: WatchSnapshot.Exam
    let now: Date
    let color: WatchSnapshot.TicketColor?
    let prominent: Bool

    private var fill: Color {
        guard let color else { return .blue.mix(with: .black, by: 0.24, in: .device) }
        return Color(.sRGB, red: Double(color.red), green: Double(color.green), blue: Double(color.blue))
    }

    var body: some View {
        VStack(spacing: 0) {
            let layout = typeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 4))
            layout {
                VStack(alignment: .leading, spacing: 2) {
                    Text(exam.name).font(.headline).fixedSize(horizontal: false, vertical: true)
                    if let start = exam.start {
                        Text(start.formatted(campusDate(.dateTime.month().day())))
                        Text(clockRange(start)).monospacedDigit().foregroundStyle(.secondary)
                            .minimumScaleFactor(0.8)
                    } else {
                        Text(exam.time ?? String(localized: "时间待定")).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if prominent, let start = exam.start {
                    countdown(start).fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(fill.mix(with: .white, by: 0.5, in: .device))
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)

            if exam.location != nil || exam.seat != nil {
                stub
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(prominent ? fill : Color.clear)
                    .overlay(alignment: .top) {
                        Canvas { context, size in
                            var line = Path()
                            line.move(to: CGPoint(x: 10, y: 6))
                            line.addLine(to: CGPoint(x: size.width - 10, y: 6))
                            context.stroke(line, with: .color(.white.opacity(0.48)),
                                           style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                            for x in [CGFloat.zero, size.width] {
                                context.fill(Path(ellipseIn: CGRect(x: x - 6, y: 0, width: 12, height: 12)),
                                             with: .color(.black))
                            }
                        }.frame(height: 12).offset(y: -6)
                    }
            }
        }
        .font(.caption2)
        .foregroundStyle(.white)
        .background(Color(white: 0.115))
        .clipShape(RoundedRectangle(cornerRadius: 19))
        .accessibilityElement(children: .combine)
    }

    private func clockRange(_ start: Date) -> String {
        func clock(_ date: Date) -> String {
            let calendar = WatchSnapshot.calendar
            return String(format: "%02d:%02d", calendar.component(.hour, from: date), calendar.component(.minute, from: date))
        }
        guard let end = exam.end else { return clock(start) }
        return clock(start) + "–" + clock(end)
    }

    @ViewBuilder
    private func countdown(_ start: Date) -> some View {
        if start <= now {
            Text("考试中").bold()
        } else {
            let calendar = WatchSnapshot.calendar
            let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                               to: calendar.startOfDay(for: start)).day ?? 0
            let minutes = max(1, Int(start.timeIntervalSince(now) / 60))
            VStack(alignment: .trailing, spacing: 0) {
                Text(String(days > 0 ? days : minutes >= 60 ? minutes / 60 : minutes))
                    .rollingValue().font(.system(.title2, design: .rounded, weight: .heavy))
                Text(days > 0 ? LocalizedStringKey("天后") : minutes >= 60 ? "小时后" : "分钟后")
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
    }

    // 只拆分末尾明确的房间号，其他格式保留整个考场名。
    private var venue: (label: String, value: String?) {
        let location = exam.location ?? ""
        if let range = location.range(of: #"[A-Za-z]?[0-9]{3,4}[A-Za-z]?$"#, options: .regularExpression),
           range.lowerBound == location.startIndex || "楼栋馆区室 ".contains(location[location.index(before: range.lowerBound)]) {
            let building = location[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
            return (building, String(location[range]))
        }
        return ("", exam.location)
    }

    private var stub: some View {
        let place = venue
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 6))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                if !place.label.isEmpty { Text(place.label).minimumScaleFactor(0.8) }
                if let room = place.value {
                    Text(room).font(room.count <= 5 ? .system(.title2, design: .rounded, weight: .bold) : .headline)
                        .minimumScaleFactor(0.65)
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if let seat = exam.seat {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("座位")
                    Text(seat).font(.system(.title2, design: .rounded, weight: .bold))
                        .minimumScaleFactor(0.65)
                }
            }
        }
    }
}
