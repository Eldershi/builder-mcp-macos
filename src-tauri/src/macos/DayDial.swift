import SwiftUI

enum DayClock {
    static func wrapped(_ value: Int) -> Int { (value % 1440 + 1440) % 1440 }

    static func text(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    static func parse(_ input: String) -> Int? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":")
        guard !text.isEmpty, text.allSatisfy({ $0 == ":" || $0.isNumber }) else { return nil }
        let fields = text.split(separator: ":", omittingEmptySubsequences: false)
        let hour: Int?, minute: Int?
        if fields.count == 2 && fields[0].count <= 2 && fields[1].count <= 2 {
            hour = Int(fields[0])
            minute = Int(fields[1])
        } else if fields.count == 1 && text.count <= 4 {
            hour = text.count > 2 ? Int(text.dropLast(2)) : Int(text)
            minute = text.count > 2 ? Int(text.suffix(2)) : 0
        } else { return nil }
        guard let hour, let minute, minute < 60 else { return nil }
        if hour == 24 && minute == 0 { return 0 }
        return hour < 24 ? hour * 60 + minute : nil
    }

    // Noon sits at the top, with sunrise to the left and sunset to the right.
    static func angle(_ minutes: Int) -> Double { Double(minutes - 720) * .pi / 720 }
    static func minutes(dx: CGFloat, dy: CGFloat) -> Int? {
        guard hypot(dx, dy) >= 4 else { return nil }
        return wrapped(720 + Int((atan2(dx, -dy) * 720 / .pi).rounded()))
    }
}

private struct DayDial: View {
    @Binding var minutes: Int
    @Environment(\.isEnabled) private var enabled
    @FocusState private var focused: Bool
    private let radius: CGFloat = 17
    private var symbol: String {
        switch minutes {
        case 330..<390: return "sunrise.fill"
        case 390..<1050: return "sun.max.fill"
        case 1050..<1110: return "sunset.fill"
        default: return "moon.fill"
        }
    }

    var body: some View {
        ZStack {
            Circle().fill(.secondary.opacity(0.13))
            ForEach(0..<8, id: \.self) { tick in
                Capsule().fill(.secondary.opacity(0.55))
                    .frame(width: 1.2, height: tick.isMultiple(of: 2) ? 3 : 1.5)
                    .offset(y: -13).rotationEffect(.degrees(Double(tick) * 45))
            }
            Image(systemName: symbol).font(.system(size: 12, weight: .medium))
            Capsule().fill(Color.accentColor).frame(width: 3.5, height: 7)
                .offset(y: -12.5).rotationEffect(.radians(DayClock.angle(minutes)))
        }
        .frame(width: radius * 2, height: radius * 2).contentShape(Circle())
        .opacity(enabled ? 1 : 0.45).focusable().focused($focused)
        .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
            guard enabled, let time = DayClock.minutes(dx: drag.location.x - radius, dy: drag.location.y - radius) else { return }
            focused = true
            minutes = time
        })
        .onMoveCommand { direction in
            guard enabled else { return }
            switch direction {
            case .up, .right: minutes = DayClock.wrapped(minutes + 1)
            case .down, .left: minutes = DayClock.wrapped(minutes - 1)
            @unknown default: break
            }
        }
        .accessibilityElement(children: .ignore).accessibilityLabel("昼夜旋钮")
        .accessibilityValue(DayClock.text(minutes))
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            minutes = DayClock.wrapped(minutes + (direction == .increment ? 1 : -1))
        }
        .help("拖动调节时间，上方为正午，下方为午夜")
    }
}

struct DayTimeControl: View {
    @Binding var minutes: Int
    @State private var draft: String?
    @State private var original: Int?
    @FocusState private var editing: Bool

    private var input: Binding<String> {
        Binding(get: { draft ?? DayClock.text(minutes) }, set: { text in
            if draft == nil { original = minutes }
            draft = text
        })
    }
    private func commit() {
        defer { draft = nil; original = nil }
        guard original == minutes, let draft, let time = DayClock.parse(draft) else { return }
        minutes = time
    }
    private func step(_ change: Int) {
        commit()
        minutes = DayClock.wrapped(minutes + change)
    }

    var body: some View {
        HStack(spacing: 9) {
            Menu {
                ForEach([("清晨",360),("正午",720),("午后",870),("黄昏",1080),("深夜",0)],id:\.0) { title, value in
                    Button(title) { minutes = value }
                }
            } label: {
                HStack(spacing: 4) {
                    Text("时间")
                    Image(systemName:"chevron.down").font(.system(size: 10,weight:.semibold)).foregroundStyle(.secondary)
                }.frame(height: 24).contentShape(Rectangle())
            }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("时段预设").help("时段预设")
            Spacer(minLength: 0)
            DayDial(minutes: $minutes)
            HStack(spacing: 3) {
                TextField("时间",text:input)
                    .textFieldStyle(.plain).monospacedDigit().multilineTextAlignment(.trailing)
                    .focused($editing).padding(.horizontal, 6).frame(width: 60).panelValueField()
                    .onChange(of:minutes) { _, _ in draft = nil; original = nil }
                    .onSubmit { commit(); editing = false }
                    .onChange(of:editing) { _, focused in if !focused { commit() } }
                    .help("输入 24 小时制时间，例如 16:30")
                Stepper("时间", onIncrement: { step(1) }, onDecrement: { step(-1) })
                    .labelsHidden().controlSize(.regular).fixedSize()
                    .accessibilityValue(DayClock.text(minutes))
            }
        }
    }
}
