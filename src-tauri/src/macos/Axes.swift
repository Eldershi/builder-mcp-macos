import SwiftUI
import simd

fileprivate enum DirectionAxis: Int, CaseIterable, Identifiable {
    case x, y, z
    var id: Self { self }
    var color: Color {
        let rgb = [UInt32(0xF37F94), 0xFCB315, 0xB2B73E][rawValue]
        return Color(.sRGB, red: Double(rgb >> 16) / 255,
                     green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
    }
    var label: String { ["X", "Y", "Z"][rawValue] }
    var preset: String { ["right", "top", "front"][rawValue] }
    var unit: SIMD3<Float> {
        var value = SIMD3<Float>.zero
        value[rawValue] = 1
        return value
    }
}

struct AxesWidget: View {
    @ObservedObject var world: StudioWorld
    let model: StudioModel
    let canvasHeight: CGFloat
    @State private var lastDrag = CGSize.zero

    private let center = CGPoint(x: 32, y: 32)

    private func endpoint(_ axis: DirectionAxis) -> CGPoint {
        let v = world.orientation.inverse.act(axis.unit)
        return CGPoint(x: center.x + CGFloat(v.x) * 22, y: center.y - CGFloat(v.y) * 22)
    }

    var body: some View {
        ZStack {
            Canvas { context, _ in
                for axis in DirectionAxis.allCases {
                    var line = Path()
                    line.move(to: center)
                    line.addLine(to: endpoint(axis))
                    context.stroke(line, with: .color(axis.color), lineWidth: 1.5)
                }
            }
            .contentShape(Circle())
            .gesture(DragGesture(minimumDistance: 2, coordinateSpace: .global)
                .onChanged { drag in
                    let offset = drag.translation
                    model.send("camera", ["mode":"orbit", "dx":offset.width - lastDrag.width,
                                          "dy":offset.height - lastDrag.height, "height":canvasHeight])
                    lastDrag = offset
                }
                .onEnded { _ in lastDrag = .zero })
            .help("拖动旋转视角，点按轴端切换视图")
            ForEach(DirectionAxis.allCases) { axis in
                Button {
                    model.send("view", ["name": axis.preset])
                } label: {
                    Text(axis.label)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 14, height: 14)
                        .background(axis.color, in: Circle())
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(axis.label + " 轴视角")
                .help(axis.label + " 轴视角")
                .position(endpoint(axis))
            }
        }
        .frame(width: 64, height: 64)
    }
}
