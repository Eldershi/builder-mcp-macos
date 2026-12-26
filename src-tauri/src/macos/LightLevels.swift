import SwiftUI

struct LightLevels: Equatable {
    var black: Double = 0
    var midpoint: Double = 0.5
    var white: Double = 1
    var uniforms: SIMD3<Float> { [Float(black),Float(white),Float(log(0.5)/log(midpoint))] }

    func position(_ index: Int) -> Double {
        switch index {
        case 0: black
        case 1: black + midpoint * (white-black)
        default: white
        }
    }
    func moving(_ index:Int, to target:Double) -> Self {
        guard target.isFinite else { return self }
        let point = (min(1,max(0,target))*100).rounded()/100
        var next = self
        switch index {
        case 0: next.black = min(point,white-0.12)
        case 1: next.midpoint = max(0.1,min(0.9,(point-black)/(white-black)))
        default: next.white = max(point,black+0.12)
        }
        return next
    }
}

@MainActor final class HistogramReadout: ObservableObject {
    @Published var sample: LightHistogram?
}

struct LightLevelsView: View {
    @ObservedObject var readout: HistogramReadout
    @Binding var levels: LightLevels
    @State private var active: Int?
    private let names = ["黑点","中间调","白点"]

    private var histogram: some View {
        let sample = readout.sample
        return Canvas { context,size in
            guard let sample, sample.count > 0 else { return }
            let peak = max(1,sample.red.max() ?? 0,sample.green.max() ?? 0,sample.blue.max() ?? 0)
            let colors: [Color] = [.red,.green,.blue]
            for (i,bins) in [sample.red,sample.green,sample.blue].enumerated() {
                var path = Path()
                path.move(to:CGPoint(x:0,y:size.height))
                for (x,value) in bins.enumerated() {
                    let height = sqrt(CGFloat(value)/CGFloat(peak))
                    path.addLine(to:CGPoint(x:size.width*CGFloat(x)/255, y:size.height*(1-0.95*height)))
                }
                path.addLine(to:CGPoint(x:size.width,y:size.height))
                path.closeSubpath()
                context.fill(path,with:.color(colors[i].opacity(0.72)))
            }
        }
        .frame(height:92)
        .background(.secondary.opacity(0.45),in:RoundedRectangle(cornerRadius:5))
        .clipShape(RoundedRectangle(cornerRadius:5))
        .overlay {
            if let sample, sample.count == 0 { Text("没有可采样的方块").foregroundStyle(.secondary) }
        }
        .accessibilityLabel("画布 RGB 直方图")
    }

    private var scale: some View {
        GeometryReader { proxy in
            let width = max(1,proxy.size.width-9)
            ZStack(alignment:.leading) {
                Capsule().fill(.secondary.opacity(0.23)).frame(height:4)
                Capsule().fill(Color.accentColor).frame(width:width*(levels.white-levels.black),height:4)
                    .offset(x:4.5+width*levels.black)
                ForEach(0..<3, id:\.self) { i in
                    Capsule().fill(Color(white:[0.32,0.59,1][i])).frame(width:9,height:17)
                        .offset(x:width*levels.position(i))
                        .accessibilityLabel(names[i])
                        .accessibilityValue("\(Int((levels.position(i)*100).rounded()))%")
                        .accessibilityAdjustableAction { step in
                            levels = levels.moving(i,to:levels.position(i)+(step == .increment ? 0.01 : -0.01))
                        }
                }
            }.frame(height:24).contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:0).onChanged { event in
                    let point = (event.location.x-4.5)/width
                    let index = active ?? (0..<3).min { abs(levels.position($0)-point) < abs(levels.position($1)-point) } ?? 1
                    active = index
                    levels = levels.moving(index,to:point)
                }.onEnded { _ in active = nil })
        }.frame(height:24)
    }

    var body: some View {
        VStack(spacing:0) {
            histogram.padding(.bottom,6)
            scale
            HStack {
                Text("\(Int((levels.black*100).rounded()))%")
                Spacer()
                Text("\(Int((levels.white*100).rounded()))%")
            }.overlay { Text("色阶") }.monospacedDigit()
        }.contextMenu { Button("还原色阶") { levels = LightLevels() } }
    }
}
