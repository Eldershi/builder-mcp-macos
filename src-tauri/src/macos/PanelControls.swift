import SwiftUI

extension View {
    func panelValueField() -> some View {
        frame(height: 24)
            .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct PanelTabs<ID: Hashable>: View {
    let items: [(ID, String, String)]
    @Binding var selection: ID
    @Namespace private var animation
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    private var textOnly: Bool { items.allSatisfy { $0.2.isEmpty } }
    var body: some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.0) { key, title, symbol in
                let active = selection == key
                Button {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) { selection = key }
                } label: {
                    Group {
                        if symbol.isEmpty {
                            Text(title).fontWeight(active ? .semibold : .regular)
                                .foregroundStyle(active ? Color.white : Color.primary)
                        } else {
                            Image(systemName: symbol).font(.system(size: 15, weight: .medium))
                        }
                    }.frame(maxWidth: .infinity, minHeight: textOnly ? 28 : 25).contentShape(Capsule())
                     .background {
                         if active {
                             Capsule().fill(symbol.isEmpty ? Color.accentColor :
                                 Color.white.opacity(scheme == .dark ? 0.23 : 0.94))
                                 .matchedGeometryEffect(id: "selection", in: animation)
                         }
                     }
                }.buttonStyle(.plain).accessibilityLabel(title).help(title)
                    .accessibilityAddTraits(active ? .isSelected : [])
            }
        }.padding(textOnly ? 0 : 3).background(.secondary.opacity(0.14), in: Capsule())
    }
}

struct PanelSlider: View {
    let title: String
    let range: ClosedRange<Double>
    @Binding var value: Double
    var decimals = 0
    var unit = "%"
    var tint: Color? = nil
    var compact = false

    @Environment(\.isEnabled) private var enabled
    private enum Focus { case track, number }
    @FocusState private var focus: Focus?
    @State private var draft: String?
    @State private var editingValue: Double?

    private var display: String { String(format: "%.*f", decimals, value) }
    private var step: Double { pow(10, -Double(decimals)) }
    private var sliderBinding: Binding<Double> { Binding(get: { value }, set: set) }

    private func set(_ next: Double) {
        draft = nil
        editingValue = nil
        guard enabled, next.isFinite else { return }
        let scale = pow(10, Double(decimals))
        let rounded = (next * scale).rounded() / scale
        let clamped = min(range.upperBound, max(range.lowerBound, rounded))
        if clamped != value { value = clamped }
    }

    private func commit() {
        defer { draft = nil; editingValue = nil }
        // A reset or a change in the other inspector must supersede stale edits.
        guard editingValue == value, var text = draft?.trimmingCharacters(in: .whitespaces) else { return }
        if !unit.isEmpty && text.hasSuffix(unit) { text.removeLast(unit.count) }
        if let number = Double(text.replacingOccurrences(of: ",", with: ".")) { set(number) }
    }

    private var number: some View {
        HStack(spacing: 0) {
            TextField(title, text: Binding(get: { draft ?? display }, set: { text in
                if draft == nil { editingValue = value }
                draft = text
            }))
            .focused($focus, equals: .number).textFieldStyle(.plain)
            .multilineTextAlignment(.trailing)
            .onSubmit { commit(); focus = nil }
            .onChange(of: focus) { previous, _ in if previous == .number { commit() } }
            .onChange(of: value) { _, _ in draft = nil; editingValue = nil }
            if !unit.isEmpty { Text(unit) }
        }
        .monospacedDigit().fontWeight(compact ? .semibold : .regular)
        .padding(.horizontal, compact ? 0 : 6)
        .frame(width: compact ? 48 : 56)
    }

    private var track: some View {
        GeometryReader { proxy in
            let span = max(1, proxy.size.width - 10)
            let lower = range.lowerBound
            let extent = range.upperBound - lower
            let fraction = extent > 0 ? min(1, max(0, (value - lower) / extent)) : 0
            let offset = span * fraction
            ZStack(alignment: .leading) {
                Capsule().fill(.secondary.opacity(0.22)).frame(height: 4)
                Capsule().fill(tint ?? .accentColor).frame(width: offset + 5, height: 4)
                Capsule().fill(.white).frame(width: 10, height: 18).offset(x: offset)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { event in
                guard enabled else { return }
                if focus != .track { focus = .track }
                set(lower + (event.location.x - 5) / span * extent)
            })
        }
        .frame(minWidth: 40, maxWidth: .infinity, minHeight: 24, maxHeight: 24)
        .focusable(enabled).focused($focus, equals: .track)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow, .home, .end]) { key in
            guard enabled else { return .ignored }
            switch key.key {
            case .home: set(range.lowerBound)
            case .end: set(range.upperBound)
            default:
                let amount = step * (key.modifiers.contains(.shift) ? 10 : 1)
                set(value + (key.key == .leftArrow || key.key == .downArrow ? -amount : amount))
            }
            return .handled
        }
        .accessibilityRepresentation {
            Slider(value: sliderBinding, in: range, step: step) { Text(title) }
                .accessibilityValue(display + unit)
        }
    }

    var body: some View {
        Group {
            if compact {
                HStack(spacing: 10) {
                    Text(title).lineLimit(1).frame(width: 78, alignment: .trailing).accessibilityHidden(true)
                    track
                    number
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title).lineLimit(1).accessibilityHidden(true)
                    HStack(spacing: 16) {
                        track
                        HStack(spacing: 3) {
                            number.panelValueField()
                            Stepper(title, value: sliderBinding, in: range, step: step)
                                .labelsHidden().controlSize(.regular).fixedSize()
                        }
                    }
                }
            }
        }.opacity(enabled ? 1 : 0.52)
    }
}

struct PanelGroup<Content: View>: View {
    let title: String
    @State var expanded: Bool
    @ViewBuilder let content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack {
                    Text(title).fontWeight(.semibold)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold))
                        .rotationEffect(.degrees(expanded ? 90 : 0)).foregroundStyle(.secondary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityValue(expanded ? "展开" : "折叠")
            if expanded { content() }
        }
    }
}

struct PanelMenu<Value: Hashable>: View {
    let label: String
    let choices: [(Value, String)]
    @Binding var value: Value
    var full = false
    var body: some View {
        Menu {
            ForEach(choices, id: \.0) { key, title in
                Button {
                    value = key
                } label: {
                    if key == value {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(verbatim: title)
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(choices.first { $0.0 == value }?.1 ?? "—").lineLimit(1)
                if full { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
            }.padding(.horizontal, 9).panelValueField().contentShape(Rectangle())
        }.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).accessibilityLabel(label)
    }
}
