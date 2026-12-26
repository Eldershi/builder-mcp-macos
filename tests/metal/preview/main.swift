import AppKit
import MetalKit
import simd
import CryptoKit

func box(_ scale: SIMD3<Float>, uvHeight: Float) -> ModelShape {
    var shape = ModelShape(points: [], colors: [], uv: [], normals: [], faceLight: [], indices: [])
    for i in 0..<3 {
        for sign: Float in [-1,1] {
            var n=SIMD3<Float>.zero
            n[i]=sign
            let x = i == 1 ? SIMD3<Float>(1,0,0) : simd_cross(SIMD3<Float>(0,1,0),n)
            let y = simd_cross(n,x)
            let a = UInt32(shape.points.count/3)
            for corner in [n-x+y,n-x-y,n+x-y,n+x+y] {
                let p = 0.5 + scale * corner * 0.5
                shape.points += [p.x,p.y,p.z]
                shape.normals += [n.x,n.y,n.z]
                shape.colors += [1,1,1]
            }
            shape.indices += [a,a+1,a+2,a,a+2,a+3]
            shape.uv += [0,1, 0,1-uvHeight, 1,1-uvHeight, 1,1]
            shape.faceLight.append(1)
        }
    }
    return shape
}
func test() throws {
    let argv = CommandLine.arguments
    let dir=URL(fileURLWithPath:argv[1],isDirectory:true)
    let fixture=URL(fileURLWithPath:argv[2],isDirectory:true)
    let out=URL(fileURLWithPath:argv[3],isDirectory:true)
    try FileManager.default.createDirectory(at:out,withIntermediateDirectories:true)
    let device = MTLCreateSystemDefaultDevice()!
    let data=try Data(contentsOf:dir.appendingPathComponent("manifest.json"))
    let profile=try JSONDecoder().decode(MetalProfile.self,from:data)
    let renderer=try MetalRenderer(device:device,profile:profile,directory:dir)
    let width=640, height=440
    let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:false)
    desc.storageMode = .shared
    desc.usage = [.renderTarget,.shaderRead]
    let texture=device.makeTexture(descriptor:desc)!
    let blocks=try JSONDecoder().decode([String:[Int32]].self,from:Data(contentsOf:fixture.appendingPathComponent("blocks.json")))
    var meshes=[MetalMesh]()
    for id in blocks.keys.sorted() {
        let name=String(id.split(separator:":")[1])
        let png=try Data(contentsOf:fixture.appendingPathComponent(name+".png"))
        let tile=NSBitmapImageRep(data:png)!
        let scale: SIMD3<Float> = name=="chain" ? [0.22,1,0.22] : name=="lantern" ? [0.48,0.75,0.48] : [1,1,1]
        let shape=box(scale,uvHeight:Float(tile.pixelsWide)/Float(tile.pixelsHigh))
        let bitmap = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:tile.pixelsWide,pixelsHigh:tile.pixelsHigh,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:tile.pixelsWide*4,bitsPerPixel:32)!
        let context = NSGraphicsContext(bitmapImageRep:bitmap)!
        context.cgContext.draw(tile.cgImage!, in:CGRect(x:0,y:0,width:tile.pixelsWide,height:tile.pixelsHigh))
        let rgba=bitmap.representation(using:.png,properties:[:])!
        print("Texture",id,rgba.count)
        try renderer.updateTextures([id:rgba],reset:false)
        meshes.append(MetalMesh(shapeID:id,shape:shape,texture:id,cells:blocks[id]!,emission:name.contains("lantern") ? 15:0,marker:false,translucent:false))
    }
    let geometry = try MetalSceneBuffers.prepare(device:device,chunks:["frame":meshes],cached:[:],translucent:[])
    let center=SIMD3<Float>(4.5,2.6,2.5), z=simd_normalize(SIMD3<Float>(0.69,0.68,1))
    let x=simd_normalize(simd_cross(SIMD3<Float>(0,1,0),z)), y=simd_cross(z,x)
    let eye=center+z*24
    let camera=simd_float4x4(columns:(SIMD4(x,0),SIMD4(y,0),SIMD4(z,0),SIMD4(eye,1)))
    let projection=simd_float4x4(diagonal:[Float(height)/Float(width)/5.5,1.0/5.5,-1.0/40,1])
    let plane=PreviewFloorPlane(eye:eye,target:center,base:0,projection:projection)!
    let floor=try MetalBatch.floor(device:device,plane:plane)
    let profiles=MetalLook.load(from:dir)
    var rows=[[String:Any]]()
    for style in profiles {
        var hashes = [String]()
        for (index,kind) in [CanvasFloor.checkerboard,.checkerboard,.grass,.stoneBricks,.oak,.none].enumerated() {
            try autoreleasepool {
                if let image=kind.texturePNG() {
                    try renderer.updateTextures([CanvasFloor.textureID:image],reset:false)
                }
                let minutes = index == 1 ? 0 : 870
                let options = MetalOptions(minutes:minutes,exposure:1,shadows:index != 4,style:style)
                let frame=MetalFrame(cameraTransform:camera,projection:projection,center:center,radius:6,width:width,height:height,options:options,tilt:profile.sunPathRotation)
                let cmd=try renderer.renderTexture(frame:frame,batches:geometry.batches + (kind == .none ? [] : [floor]),lines:[],texture:texture)
                cmd.commit()
                cmd.waitUntilCompleted()
                if let error=cmd.error { throw error }
                let image = NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:width,pixelsHigh:height,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:width*4,bitsPerPixel:32)!
                let pixels=image.bitmapData!
                texture.getBytes(pixels,bytesPerRow:width*4,from:MTLRegionMake2D(0,0,width,height),mipmapLevel:0)
                var lit=0
                for n in stride(from:0,to:width*height*4,by:4) {
                    let blue=pixels[n]
                    pixels[n]=pixels[n+2]
                    pixels[n+2]=blue
                    if max(blue,pixels[n],pixels[n+1]) > 15 {lit+=1}
                }
                guard lit>width*height/10 else { throw MetalPreviewError.render }
                let bytes=Data(bytes:pixels,count:width*height*4)
                hashes.append(SHA256.hash(data:bytes).map {String(format:"%02x",$0)}.joined())
                let imageData=image.representation(using:.png,properties:[:])!
                try imageData.write(to:out.appendingPathComponent("\(style.id)-\(index).png"))
            }
        }
        guard Set(hashes).count == 6 else { throw MetalPreviewError.render }
        rows.append(["name":style.name, "id":style.id, "version":style.version, "detail":style.detail,"hashes":hashes])
        print(style.id,style.name,hashes[0].prefix(12))
    }
    let distinct=Set(rows.compactMap{($0["hashes"] as? [String])?.first})
    print(device.name,profiles.count,"styles",profiles.count*6,"frames",distinct.count,"different daytime images")
    try JSONSerialization.data(withJSONObject:rows,options:[.prettyPrinted,.sortedKeys]).write(to:out.appendingPathComponent("results.json"))
}
do { try test() } catch {
    print(error)
    exit(1)
}
