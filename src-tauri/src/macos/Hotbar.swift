import SwiftUI
import AppKit

extension BlockArt {
    // A block can have transparent borders and dark shading on just one face.
    // Sample the visible silhouette where the material actually meets the selection disc.
    static func lightBacking(for image: NSImage) -> Bool? {
        let side = 32
        guard let bitmap=image.cgImage(forProposedRect:nil,context:nil,hints:nil),
              let space=CGColorSpace(name:CGColorSpace.sRGB) else {return nil}
        var pixels=[UInt8](repeating:0,count:side*side*4)
        let drew=pixels.withUnsafeMutableBytes { bytes -> Bool in
            guard let ctx=CGContext(data:bytes.baseAddress,width:side,height:side,bitsPerComponent:8,bytesPerRow:side*4,space:space,bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else {return false}
            ctx.interpolationQuality = .none
            ctx.draw(bitmap,in:CGRect(x:0,y:0,width:side,height:side))
            return true
        }
        guard drew else {return nil}
        func linear(_ s:Double)->Double {s<=0.04045 ? s/12.92 : pow((s+0.055)/1.055,2.4)}
        func contrast(_ a:Double,_ b:Double)->Double {(max(a,b)+0.05)/(min(a,b)+0.05)}
        var edgeScore=0.0, totalScore=0.0, edgeCount=0, count=0
        func visible(_ x:Int,_ y:Int)->Bool {
            (0..<side).contains(x) && (0..<side).contains(y) && pixels[(y*side+x)*4+3]>95
        }
        for y in 0..<side {for x in 0..<side where visible(x,y) {
            let i=(y*side+x)*4, alpha=Double(pixels[i+3])
            let luma=0.2126*linear(Double(pixels[i])/alpha)+0.7152*linear(Double(pixels[i+1])/alpha)+0.0722*linear(Double(pixels[i+2])/alpha)
            let difference=log(min(8,contrast(luma,1)))-log(min(8,contrast(luma,0)))
            totalScore+=difference;count+=1
            if !visible(x-1,y) || !visible(x+1,y) || !visible(x,y-1) || !visible(x,y+1) {
                edgeScore+=difference;edgeCount+=1
            }
        }}
        guard count>0 else{return nil}
        let average=totalScore/Double(count)
        return (edgeCount==0 ? average : 0.75*edgeScore/Double(edgeCount)+0.25*average)>0
    }
}

struct HotbarButton<Content:View>: View {
    @Environment(\.colorScheme) private var scheme
    @ObservedObject var art: BlockArt
    let label: String
    let selected: Bool
    let action: () -> Void
    @ViewBuilder var content: () -> Content
    var body: some View {
        Button(action:action) {
            content()
                .frame(width:34,height:34)
                .background {
                    if selected {
                        let useWhite = art.lightSelection ?? (scheme == .light)
                        Circle().fill(useWhite ? Color.white : Color.black)
                    }
                }
                .contentShape(Circle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
            .accessibilityAddTraits(selected ? .isSelected:[])
    }
}
