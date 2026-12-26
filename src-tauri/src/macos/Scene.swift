import SwiftUI
import SceneKit
import MetalKit
import simd

private func unpack<T>(_ text: String, _ type: T.Type) -> [T] {
    guard let data=Data(base64Encoded:text) else{return []}
    return data.withUnsafeBytes { raw in Array(raw.bindMemory(to:T.self)) }
}
private func vector(_ values: [Double]) -> SCNVector3 {
    guard values.count == 3 else{return SCNVector3Zero}
    return SCNVector3(values[0],values[1],values[2])
}
extension ModelShape {
    init(_ data: Payload) {
        points=unpack(data.text("position"),Float.self); colors=unpack(data.text("color"),Float.self)
        normals=unpack(data.text("normal"),Float.self);faceLight=unpack(data.text("faceLight"),Float.self)
        uv=unpack(data.text("uv"),Float.self);indices=unpack(data.text("indices"),UInt32.self)
    }
    func mesh(at cells: [Int32], material: SCNMaterial) -> SCNGeometry? {
        let count=cells.count/3, vertices=points.count/3
        guard count>0, vertices>0, normals.count==points.count, colors.count==points.count, uv.count==vertices*2 else{return nil}
        var data=[Float](), elements=[UInt32]()
        data.reserveCapacity(count*vertices*12);elements.reserveCapacity(count*indices.count)
        for i in 0..<count {
            let x=Float(cells[3*i]),y=Float(cells[3*i+1]),z=Float(cells[3*i+2])
            for v in 0..<vertices {
                data.append(points[v*3]+x);data.append(points[v*3+1]+y);data.append(points[v*3+2]+z)
                data.append(colors[v*3]);data.append(colors[v*3+1]);data.append(colors[v*3+2])
                data.append(v/4 < faceLight.count ? faceLight[v/4] : 1)
                data.append(normals[v*3]);data.append(normals[v*3+1]);data.append(normals[v*3+2])
                data.append(uv[v*2]);data.append(1-uv[v*2+1])
            }
            let offset=UInt32(i*vertices)
            for vertex in indices { elements.append(vertex + offset) }
        }
        let buffer=data.withUnsafeBytes {Data($0)}
        func source(_ semantic:SCNGeometrySource.Semantic,_ n:Int,_ offset:Int)->SCNGeometrySource {
            SCNGeometrySource(data:buffer,semantic:semantic,vectorCount:count*vertices,usesFloatComponents:true,componentsPerVector:n,bytesPerComponent:4,dataOffset:offset,dataStride:48)
        }
        let g=SCNGeometry(sources:[source(.vertex,3,0),source(.color,4,12),source(.normal,3,28),source(.texcoord,2,40)],elements:[SCNGeometryElement(indices:elements,primitiveType:.triangles)])
        g.materials=[material];return g
    }
}
@MainActor final class StudioWorld: ObservableObject {
    let scene=SCNScene(), eye=SCNNode()
    private let grid=SCNNode(), selection=SCNNode(), hover=SCNNode(), matches=SCNNode()
    private let floorNode = SCNNode()
    private let floorMaterial = SCNMaterial()
    private let floorBlocks = SCNNode()
    private var floorPatch: FloorPatch?
    private var floorLayout: FloorLayout?
    private var floorSize = 0
    private var floorKey = ""
    private var floorMaterials: [SCNMaterial] = []
    private(set) var floorInstances: [MetalMesh] = []
    private(set) var floorRevision = 0
    private(set) var floorPlane: PreviewFloorPlane?
    private var floorBase: Float?
    var cameraFloor: Double? {
        floorPatch == nil ? nil : Double(floorBase ?? Float(workLayer))
    }
    private var cameraTarget = SIMD3<Float>.zero
    private var workLayer = 0
    private var chunks=[String:SCNNode](), shapes=[String:ModelShape](), materials=[String:[Int:SCNMaterial]]()
    private var gridData=""
    private(set) var metalChunks = [String: [MetalMesh]]()
    private(set) var metalTextures = [String: Data]()
    private(set) var translucentTextures = Set<String>()
    private(set) var geometryRevision = 0
    private(set) var textureGeneration = 0
    private(set) var projection = matrix_identity_float4x4
    private var gridPoints = [SIMD3<Float>]()
    private var matchPoints = [SIMD3<Float>]()
    var invalidateMetal: (() -> Void)?
    var changedTextures = Set<String>()
    var guides: [MetalGuide] {
        var result = [MetalGuide]()
        if !grid.isHidden {
            result.append(MetalGuide(points: gridPoints, color: [0.46,0.49,0.53,0.36]))
        }
        if !matchPoints.isEmpty {
            result.append(MetalGuide(points: matchPoints, color: [0.19,0.56,1,1]))
        }
        for node in [selection, hover] where !node.isHidden && node.geometry != nil {
            var points = [SCNVector3]()
            appendBox(center: node.position, size: node.scale, to: &points)
            let color = (node.geometry?.firstMaterial?.diffuse.contents as? NSColor)?.usingColorSpace(.sRGB) ?? .orange
            let rgb = SIMD4<Float>(Float(color.redComponent), Float(color.greenComponent), Float(color.blueComponent), 1)
            result.append(MetalGuide(points: points.map(SIMD3<Float>.init), color: rgb))
        }
        return result
    }
    func frame(width: Int, height: Int, options: MetalOptions, tilt: Float) -> MetalFrame {
        MetalFrame(cameraTransform: eye.simdTransform, projection: projection,
                   center: lightCenter, radius: lightRadius, width: width, height: height,
                   options: options, tilt: tilt)
    }
    @Published var orientation=simd_quatf(angle:0,axis:SIMD3<Float>(0,1,0))
    init() {
        for guide in [grid,selection,hover,matches] {guide.castsShadow = false}
        floorNode.castsShadow = false
        floorMaterial.diffuse.wrapS = .repeat
        floorMaterial.diffuse.wrapT = .repeat
        floorMaterial.diffuse.magnificationFilter = .nearest
        floorMaterial.diffuse.minificationFilter = .linear
        floorMaterial.diffuse.mipFilter = .linear
        configure(floorMaterial, emission: 0)
        scene.rootNode.addChildNode(floorNode)
        scene.rootNode.addChildNode(floorBlocks)
        grid.renderingOrder = 1
        eye.camera=SCNCamera();eye.camera?.automaticallyAdjustsZRange=false
        for n in [eye,grid,selection,hover,matches] {scene.rootNode.addChildNode(n)}
        eye.position=SCNVector3(14,10,17);eye.look(at:SCNVector3Zero)
    }
    private let sun = SCNNode(), sky = SCNNode()
    private var lit = false
    private var lightCenter = SIMD3<Float>.zero, lightRadius: Float = 8
    private var lightDirection = simd_normalize(SIMD3<Float>(1,1,1))

    func setFloor(_ patch: FloorPatch?, size: Int) {
        if let old = floorPatch {
            for id in old.textures.keys {
                metalTextures.removeValue(forKey: id)
                changedTextures.remove(id)
            }
        }
        floorKey = FloorPatch.prefix + UUID().uuidString
        floorPatch = patch
        floorSize = size
        floorMaterials = []
        let flat = patch?.distantTop
        metalTextures[CanvasFloor.textureID] = flat
        floorMaterial.diffuse.contents = flat.flatMap { NSImage(data: $0) }
        if flat == nil { changedTextures.remove(CanvasFloor.textureID) }
        else { changedTextures.insert(CanvasFloor.textureID) }
        if let patch {
            for (key, data) in patch.textures {
                metalTextures[key] = data
                changedTextures.insert(key)
            }
            for part in patch.parts {
                let mat = SCNMaterial()
                mat.diffuse.contents = patch.textures[part.texture].flatMap { NSImage(data: $0) }
                mat.diffuse.magnificationFilter = .nearest
                mat.diffuse.minificationFilter = .nearest
                mat.diffuse.mipFilter = .linear
                mat.isDoubleSided = part.doubleSided
                mat.transparencyMode = .aOne
                configure(mat, emission: Int(part.emission))
                floorMaterials.append(mat)
            }
        }
        updateFloor(force: true)
        invalidateMetal?()
    }

    private func updateFloor(force: Bool = false) {
        let next = floorPatch.map {
            FloorLayout(patch: $0, size: floorSize, eye: eye.simdPosition, target: cameraTarget,
                        origin: floorBase == nil ? .zero : lightCenter,
                        base: floorBase ?? Float(workLayer), projection: projection)
        }
        let old = floorLayout
        guard force || next != old else { return }
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        defer { SCNTransaction.commit() }
        floorLayout = next
        floorPlane = next?.distant
        floorRevision += 1
        floorInstances.removeAll(keepingCapacity: true)
        let rebuild = force || old?.radius != next?.radius || (old?.distant == nil) != (floorPlane == nil)
        if rebuild { floorBlocks.childNodes.forEach { $0.removeFromParentNode() } }
        if let plane = floorPlane {
            if rebuild || old?.distant?.radius != plane.radius {
                floorNode.geometry = plane.shape.mesh(at: [0,0,0], material: floorMaterial)
            }
            floorNode.simdPosition = plane.center
        } else { floorNode.geometry = nil }
        updateGrid()
        guard let next, let patch = floorPatch else { return }
        floorBlocks.simdPosition = SIMD3<Float>(next.anchor) - SIMD3(0, 0.002, 0)
        for (index, part) in patch.parts.enumerated() {
            let worldCells = next.cells(part.edge, local: false)
            guard !worldCells.isEmpty else { continue }
            floorInstances.append(MetalMesh(shapeID: floorKey + "/" + String(index),
                shape: part.shape, texture: part.texture, cells: worldCells, emission: part.emission,
                marker: false, translucent: part.translucent))
            if rebuild, let g = part.shape.mesh(at: next.cells(part.edge, local: true), material: floorMaterials[index]) {
                let node = SCNNode(geometry: g)
                node.castsShadow = false
                floorBlocks.addChildNode(node)
            }
        }
    }

    func fitLighting(minimum:[Double], size:[Double]) {
        let base = minimum.count == 3 ? Float(minimum[1]) : nil
        if floorBase != base {
            floorBase = base
            updateFloor()
            invalidateMetal?()
        }
        guard minimum.count == 3, size.count == 3 else {return}
        let center = SIMD3<Float>(Float(minimum[0]+size[0]/2),Float(minimum[1]+size[1]/2),Float(minimum[2]+size[2]/2))
        let radius = max(1, simd_length(SIMD3<Float>(Float(size[0]),Float(size[1]),Float(size[2]))) / 2)
        guard center != lightCenter || radius != lightRadius else {return}
        lightCenter = center; lightRadius = radius
        if floorSize > 0 { updateFloor() }
        invalidateMetal?()
        if lit {aimLight()}
    }
    private func aimLight() {
        sun.simdPosition = lightCenter + lightDirection * (2.5 * lightRadius + 1)
        sun.simdLook(at:lightCenter)
        sun.light?.orthographicScale = CGFloat(lightRadius * 1.1)
        sun.light?.zNear = CGFloat(max(0.1,lightRadius))
        sun.light?.zFar = CGFloat(4.5 * lightRadius + 2)
    }
    private func configure(_ m:SCNMaterial, emission:Int) {
        m.lightingModel = lit ? .lambert : .constant
        m.locksAmbientWithDiffuse = true
        // Vertex alpha carries the editor's baked face shade. Native lighting uses the original tint.
        let color = lit ? "_geometry.color.rgb /= max(_geometry.color.a, 0.01);" : ""
        var modifiers:[SCNShaderModifierEntryPoint:String] = [.geometry:color + "\n_geometry.color.a = 1.0;",
                             .fragment:"if (_output.color.a < 0.04) { discard_fragment(); }"]
        if lit && emission > 0 {
            modifiers[.surface] = "_surface.emission.rgb = _surface.diffuse.rgb * \(Double(min(emission,15))/15);"
        }
        m.shaderModifiers = modifiers
    }
    func applyLight(_ light:CanvasLightSample?) {
        SCNTransaction.begin(); SCNTransaction.disableActions = true
        defer {SCNTransaction.commit()}
        let active = light != nil
        if active != lit {
            lit = active
            configure(floorMaterial, emission: 0)
            if let floorPatch {
                for (part, mat) in zip(floorPatch.parts, floorMaterials) { configure(mat, emission: Int(part.emission)) }
            }
            for variants in materials.values {for (emission,m) in variants {configure(m,emission:emission)}}
            if active {
                let directional = SCNLight(); directional.type = .directional
                directional.automaticallyAdjustsShadowProjection = false
                directional.shadowMode = .forward; directional.shadowSampleCount = 4
                directional.shadowBias = 0.025; directional.shadowRadius = 1.5
                sun.light = directional
                let ambient = SCNLight(); ambient.type = .ambient; sky.light = ambient
                scene.rootNode.addChildNode(sky);scene.rootNode.addChildNode(sun)
            } else {
                sun.removeFromParentNode();sky.removeFromParentNode()
                sun.light = nil;sky.light = nil
            }
        }
        guard let light, let direct = sun.light, let ambient = sky.light else {return}
        direct.color = light.directColor; direct.intensity = light.directIntensity
        ambient.color = light.ambientColor; ambient.intensity = light.ambientIntensity
        let resolution = CGSize(width:light.mapSize,height:light.mapSize)
        if direct.shadowMapSize != resolution {direct.shadowMapSize = resolution}
        direct.castsShadow = light.shadows
        lightDirection = light.direction; aimLight()
    }
    private func updateGrid() {
        let distance = simd_distance(eye.simdPosition, cameraTarget)
        let step = max(1, pow(10, floor(log10(max(1, Double(distance) / 35)))))
        let cx = Int(floor(Double(cameraTarget.x) / step))
        let cz = Int(floor(Double(cameraTarget.z) / step))
        let onFloor = floorLayout != nil && (floorBase ?? Float(workLayer)) == Float(workLayer)
        let y = Double(workLayer) + (onFloor ? 0.003 : -0.012)
        let key = "\(cx) \(cz) \(step) \(y)"
        guard key != gridData else { return }
        gridData = key
        var points = [SCNVector3]()
        for i in -30...30 {
            let x = Double(cx+i) * step, z = Double(cz+i) * step
            points += [SCNVector3(x, y, Double(cz-30)*step), SCNVector3(x, y, Double(cz+30)*step),
                       SCNVector3(Double(cx-30)*step, y, z), SCNVector3(Double(cx+30)*step, y, z)]
        }
        gridPoints = points.map(SIMD3<Float>.init)
        grid.geometry = lines(points, NSColor(calibratedWhite: 0.32, alpha: 0.34))
    }

    func setGridVisible(_ visible: Bool) {
        SCNTransaction.begin()
        SCNTransaction.disableActions = true
        grid.isHidden = !visible
        invalidateMetal?()
        SCNTransaction.commit()
    }
    private func lines(_ points:[SCNVector3],_ color:NSColor, overlay:Bool=false)->SCNGeometry {
        let g=SCNGeometry(sources:[SCNGeometrySource(vertices:points)],elements:[SCNGeometryElement(indices:(0..<points.count).map(Int32.init),primitiveType:.line)])
        let m=SCNMaterial();m.lightingModel = .constant;m.diffuse.contents=color;m.readsFromDepthBuffer = !overlay;m.writesToDepthBuffer=false;g.materials=[m];return g
    }
    private static let boxEdges = [0,1, 2,3, 4,5, 6,7, 0,2, 1,3, 4,6, 5,7, 0,4, 1,5, 2,6, 3,7]
    private func appendBox(center: SCNVector3, size: SCNVector3, to points: inout [SCNVector3]) {
        let x = center.x - size.x / 2, x1 = center.x + size.x / 2
        let y = center.y - size.y / 2, y1 = center.y + size.y / 2
        let z = center.z - size.z / 2, z1 = center.z + size.z / 2
        let corners = [SCNVector3(x,y,z), SCNVector3(x1,y,z), SCNVector3(x,y1,z), SCNVector3(x1,y1,z),
                       SCNVector3(x,y,z1), SCNVector3(x1,y,z1), SCNVector3(x,y1,z1), SCNVector3(x1,y1,z1)]
        for index in Self.boxEdges { points.append(corners[index]) }
    }
    private func outline(_ node:SCNNode, _ data:Payload, _ color:NSColor) {
        guard !data.isEmpty else{node.isHidden=true;return}
        node.isHidden=false;node.renderingOrder=3
        if node.geometry == nil {
            var points = [SCNVector3]()
            appendBox(center:SCNVector3Zero, size:SCNVector3(1,1,1), to:&points)
            node.geometry=lines(points,color,overlay:true)
        }
        node.geometry?.firstMaterial?.diffuse.contents=color
        node.position=vector(data.numbers("center"))
        node.scale=vector(data.numbers("size"))
    }
    private func material(_ id:String,emission:Int=0)->SCNMaterial {
        if let m=materials[id]?[emission]{return m}
        let m=SCNMaterial();m.lightingModel = .constant;m.diffuse.contents=materials[id]?.values.first?.diffuse.contents ?? NSColor.gray
        m.diffuse.magnificationFilter = .nearest;m.diffuse.minificationFilter = .nearest;m.diffuse.mipFilter = .nearest
        m.isDoubleSided=true;m.transparencyMode = .aOne
        configure(m,emission:emission)
        materials[id,default:[:]][emission]=m;return m
    }
    func receive(_ d:Payload) {
        defer { invalidateMetal?() }
        switch d.text("type") {
        case "resetGeometry":
            for node in chunks.values {node.removeFromParentNode()}
            chunks.removeAll();shapes.removeAll();materials.removeAll()
            metalChunks.removeAll()
            metalTextures = metalTextures.filter { key, _ in
                key == CanvasFloor.textureID || key.hasPrefix(FloorPatch.prefix)
            }
            translucentTextures.removeAll()
            changedTextures.removeAll()
            geometryRevision += 1
            textureGeneration += 1
        case "shape":shapes[d.text("id")]=ModelShape(d)
        case "texture":
            if let data=Data(base64Encoded:d.text("png")),let img=NSImage(data:data) {
                let id = d.text("id")
                if d.flag("translucent") && translucentTextures.insert(id).inserted {
                    geometryRevision += 1
                }
                metalTextures[id] = data
                changedTextures.insert(id)
                if let variants = materials[id] {for m in variants.values {m.diffuse.contents = img}}
                else {material(id).diffuse.contents = img}
            }
        case "chunk":
            let key=d.text("key");chunks.removeValue(forKey:key)?.removeFromParentNode()
            geometryRevision += 1
            metalChunks.removeValue(forKey: key)
            guard !d.rows("meshes").isEmpty else{return}
            var batches = [MetalMesh]()
            let chunk=SCNNode()
            for mesh in d.rows("meshes") {
                let shapeID = mesh.text("shape")
                let template = mesh.flag("transient") ? shapes.removeValue(forKey:shapeID) : shapes[shapeID]
                guard let shape=template else{continue}
                let cells=unpack(mesh.text("cells"),Int32.self),m=material(mesh.text("texture"),emission:mesh.integer("emission"))
                batches.append(MetalMesh(shapeID: shapeID, shape: shape, texture: mesh.text("texture"),
                                         cells: cells, emission: UInt8(clamping: mesh.integer("emission")),
                                         marker: mesh.flag("marker"), translucent: mesh.flag("translucent")))
                if mesh.flag("marker") {
                    guard let g=shape.mesh(at:[0,0,0],material:m) else{continue}
                    for i in 0..<cells.count/3 {
                        let n=SCNNode(geometry:g);n.pivot=SCNMatrix4MakeTranslation(0.5,0.5,0.5)
                        n.position=SCNVector3(CGFloat(cells[3*i])+0.5,CGFloat(cells[3*i+1])+0.5,CGFloat(cells[3*i+2])+0.5)
                        n.constraints=[SCNBillboardConstraint()];chunk.addChildNode(n)
                    }
                } else if let g=shape.mesh(at:cells,material:m){chunk.addChildNode(SCNNode(geometry:g))}
            }
            metalChunks[key] = batches
            chunks[key]=chunk;scene.rootNode.addChildNode(chunk)
        case "matches":
            let cells=unpack(d.text("cells"),Float.self);var pts=[SCNVector3]()
            pts.reserveCapacity(cells.count / 3 * 24)
            for i in stride(from:0, to:cells.count - cells.count % 3, by:3) {
                let center=SCNVector3(cells[i]+0.5,cells[i+1]+0.5,cells[i+2]+0.5)
                appendBox(center:center,size:SCNVector3(1.024,1.024,1.024),to:&pts)
            }
            matchPoints = pts.map(SIMD3<Float>.init)
            matches.geometry=pts.isEmpty ? nil : lines(pts,.systemBlue,overlay:true)
        case "camera":
            let p=vector(d.numbers("position")),t=vector(d.numbers("target"))
            eye.position=p
            let q=d.numbers("quaternion")
            if q.count==4 {
                eye.simdOrientation=simd_quatf(ix:Float(q[0]),iy:Float(q[1]),iz:Float(q[2]),r:Float(q[3]))
            }
            if orientation.vector != eye.simdOrientation.vector { orientation=eye.simdOrientation }
            let distance=simd_distance(eye.simdPosition,SIMD3(Float(t.x),Float(t.y),Float(t.z)))
            eye.camera?.zNear=0.025;eye.camera?.zFar=Double(max(4096,distance*12))
            eye.camera?.projectionDirection = .vertical
            eye.camera?.usesOrthographicProjection=d.text("projection")=="orthographic"
            eye.camera?.orthographicScale=(d["height"] as? Double ?? 2)/2
            eye.camera?.fieldOfView=d["fov"] as? Double ?? 35
            // SceneKit projects the same clip-space coordinates used by the editor raycaster.
            let projection = d.numbers("projectionMatrix").map(Float.init)
            if projection.count == 16 {
                func column(_ i:Int)->SIMD4<Float> {SIMD4(projection[i],projection[i+1],projection[i+2],projection[i+3])}
                self.projection = simd_float4x4(columns:(column(0),column(4),column(8),column(12)))
                eye.camera?.projectionTransform = SCNMatrix4(self.projection)
            }
            cameraTarget = SIMD3<Float>(t)
            workLayer = d.integer("layer")
            updateFloor()
            updateGrid()
            outline(selection,d.object("selection"),.systemTeal)
            let h=d.object("hover")
            outline(hover,h,h.text("color")=="ef938b" ? .systemRed : .systemOrange)
        default:break
        }
    }
}

// Once a drag begins, returning to the starting point must never place or erase a block.
private struct CanvasPointer {
    let button: Int
    let pan: Bool
    let cameraOnly: Bool
    private var previous: NSPoint
    private(set) var dragging = false

    init(button: Int, point: NSPoint, flags: NSEvent.ModifierFlags) {
        self.button = button
        previous = point
        pan = flags.contains(.shift)
        cameraOnly = button == 1 || !flags.isDisjoint(with: [.option, .control])
    }

    mutating func advance(to point: NSPoint) -> NSSize? {
        let delta = NSSize(width: point.x - previous.x, height: previous.y - point.y)
        guard delta != .zero,
              dragging || cameraOnly || hypot(delta.width, delta.height) >= 5 else { return nil }
        dragging = true
        previous = point
        return delta
    }
}

@MainActor final class CanvasSurface: NSView {
    let standard = SCNView(frame: .zero)
    private var preview: MetalCanvas?
    private var sky: SkyCanvas?
    private let rain = RainLayer(frame: .zero)
    private var canvasColor: SIMD3<Float>? {
        sky?.isHidden == false ? SIMD3<Float>(repeating: -1) : studio?.environment.backgroundRGB
    }
    func syncAtmosphere() {
        guard let studio else { return }
        let e = studio.environment
        let visible = e.backdrop == .skybox
        if visible, sky == nil, let view = SkyCanvas(model: studio, rect: bounds) {
            sky = view
            addSubview(view, positioned:.below, relativeTo:standard)
        }
        sky?.update(visible)
        rain.update(raining:e.weather == .rainy, volume:e.cloud(-1,.rainVolume)/100)
    }
    private var preparation: Task<Void, Never>?
    private var options: MetalOptions?
    var whiteCanvas = false {
        didSet { if whiteCanvas != oldValue { updateBackground() } }
    }
    func updateBackground() {
        syncAtmosphere()
        let rgb = canvasColor
        if sky?.isHidden == false {
            standard.backgroundColor = .clear
            standard.layer?.isOpaque = false
        } else if let rgb {
            standard.backgroundColor = NSColor(srgbRed: CGFloat(rgb.x), green: CGFloat(rgb.y),
                                               blue: CGFloat(rgb.z), alpha: 1)
        } else {
            standard.backgroundColor = whiteCanvas ? .white : .black
        }
        preview?.whiteCanvas = whiteCanvas
        preview?.canvasRGB = rgb
        standard.needsDisplay = true
    }

    func install(_ model: StudioModel) {
        studio = model
        model.canvas = self
        standard.scene = model.world.scene
        standard.pointOfView = model.world.eye
        standard.rendersContinuously = false
        standard.isPlaying = false
        standard.antialiasingMode = .multisampling4X
        standard.frame = bounds
        standard.autoresizingMask = [.width, .height]
        addSubview(standard)
        rain.frame = bounds
        addSubview(rain)
        updateBackground()
        model.world.invalidateMetal = { [weak self] in
            self?.preview?.invalidateFrame()
            self?.sky?.cameraChanged()
        }
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }

    private var histogramObserver: ((LightHistogram) -> Void)?
    func observeHistogram(_ listener: ((LightHistogram) -> Void)?) {
        histogramObserver = listener
        preview?.onHistogram = options == nil ? nil : listener
    }

    func sampleHistogram(_ completion: @escaping (LightHistogram?) -> Void) {
        guard let preview, options != nil else { completion(nil); return }
        preview.sampleHistogram(completion)
    }

    func updateMetal(_ next: MetalOptions?) {
        options = next
        guard let next else {
            preview?.onHistogram = nil
            preview?.isHidden = true
            standard.isHidden = false
            if standard.scene == nil {
                standard.scene = studio?.world.scene
                standard.pointOfView = studio?.world.eye
            }
            standard.needsDisplay = true
            return
        }
        if let preview {
            if preview.isHidden { preview.onHistogram = histogramObserver }
            preview.options = next
            preview.isHidden = false
            preview.invalidateFrame()
            return
        }
        guard preparation == nil, let studio else { return }
        studio.lighting.setPreparing(true)
        preparation = Task { [weak self] in
            let task = Task.detached(priority: .userInitiated) {
                guard let device = MTLCreateSystemDefaultDevice(), let profile = MetalProfile.bundled,
                      let directory = MetalProfile.directory else { throw MetalPreviewError.unavailable }
                return try MetalRenderer(device: device, profile: profile, directory: directory)
            }
            do {
                let renderer = try await task.value
                guard let self, let studio = self.studio else { return }
                self.preparation = nil
                let view = MetalCanvas(renderer: renderer, world: studio.world, options: next)
                view.onPresented = { [weak self] in
                    guard let self, self.options != nil else { return }
                    self.standard.isHidden = true
                    self.standard.scene = nil
                    self.studio?.lighting.setPreparing(false)
                }
                view.onFailure = { [weak self] error in
                    guard let self, self.options != nil else { return }
                    self.preview?.removeFromSuperview()
                    self.preview = nil
                    self.studio?.lighting.metalFailed(error)
                }
                view.frame = self.bounds
                view.autoresizingMask = [.width, .height]
                view.whiteCanvas = self.whiteCanvas
                view.canvasRGB = self.canvasColor
                view.onHistogram = self.histogramObserver
                self.preview = view
                self.addSubview(view, positioned:.below, relativeTo:self.rain)
                self.updateMetal(self.options)
                if self.options == nil { studio.lighting.setPreparing(false) }
            } catch {
                self?.preparation = nil
                self?.studio?.lighting.metalFailed(error)
            }
        }
    }
    weak var studio:StudioModel?
    var track:NSTrackingArea?
    private var lastViewportSize = NSSize.zero
    private var pointer: CanvasPointer?
    func cancelPointer() { pointer = nil }
    override var acceptsFirstResponder:Bool{true}
    override func updateTrackingAreas() {
        super.updateTrackingAreas();if let track {removeTrackingArea(track)}
        track=NSTrackingArea(rect:.zero,options:[.mouseMoved,.mouseEnteredAndExited,.activeInKeyWindow,.inVisibleRect],owner:self,userInfo:nil)
        if let track {addTrackingArea(track)}
    }
    override func layout() {
        super.layout()
        if bounds.width>0, bounds.height>0, bounds.size != lastViewportSize {
            lastViewportSize = bounds.size
            studio?.send("resize",["width":bounds.width,"height":bounds.height])
        }
    }
    func location(_ e:NSEvent)->Payload {
        let p=convert(e.locationInWindow,from:nil)
        let y = (p.y - bounds.minY)/max(1,bounds.height)
        return ["x":(p.x - bounds.minX)/max(1,bounds.width),"y":isFlipped ? y : 1-y,"shift":e.modifierFlags.contains(.shift),"middle":e.buttonNumber==2]
    }
    override func mouseMoved(with e:NSEvent){studio?.send("hover",location(e))}
    override func mouseExited(with e:NSEvent){studio?.send("hover",["clear":true])}
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        pointer = CanvasPointer(button: e.buttonNumber, point: e.locationInWindow, flags: e.modifierFlags)
    }
    override func mouseDragged(with e: NSEvent) {
        guard pointer?.button == e.buttonNumber else { return }
        let started = pointer?.dragging == false
        guard let delta = pointer?.advance(to: e.locationInWindow) else { return }
        if started { studio?.send("hover", ["clear": true]) }
        moveCamera(pan: pointer?.pan == true, dx: delta.width, dy: delta.height)
    }
    override func mouseUp(with e: NSEvent) {
        guard pointer?.button == e.buttonNumber else { return }
        mouseDragged(with: e)
        defer { pointer = nil }
        guard bounds.contains(convert(e.locationInWindow, from: nil)), let pointer else { return }
        if pointer.dragging || pointer.cameraOnly || !e.modifierFlags.isDisjoint(with: [.option, .control]) {
            studio?.send("hover", location(e))
        } else {
            var hit = location(e)
            hit["shift"] = pointer.pan || e.modifierFlags.contains(.shift)
            studio?.send("click", hit)
        }
    }
    override func rightMouseDown(with e: NSEvent) { mouseDown(with: e) }
    override func rightMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func rightMouseUp(with e: NSEvent) { mouseUp(with: e) }
    override func otherMouseDown(with e: NSEvent) { if e.buttonNumber == 2 { mouseDown(with: e) } }
    override func otherMouseDragged(with e: NSEvent) { mouseDragged(with: e) }
    override func otherMouseUp(with e: NSEvent) { mouseUp(with: e) }

    override func scrollWheel(with e: NSEvent) {
        let dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        guard dx != 0 || dy != 0 else { return }
        pointer = nil
        if e.hasPreciseScrollingDeltas && (!e.phase.isEmpty || !e.momentumPhase.isEmpty) {
            guard e.momentumPhase.isEmpty else { return }
            let sign: CGFloat = e.isDirectionInvertedFromDevice ? 1 : -1
            moveCamera(pan: e.modifierFlags.contains(.shift), dx: dx * sign, dy: dy * sign)
        } else {
            zoom(at: e, amount: -dy * (e.hasPreciseScrollingDeltas ? 0.008 : 0.10))
        }
    }
    override func magnify(with e: NSEvent) {
        pointer = nil
        zoom(at: e, amount: -log1p(max(-0.85,e.magnification)))
    }
    private func zoom(at event:NSEvent, amount:CGFloat) {
        var data = location(event)
        data["mode"] = "zoom"
        data["amount"] = amount
        studio?.send("camera",data)
    }
    private func moveCamera(pan: Bool, dx: CGFloat, dy: CGFloat) {
        studio?.send("camera", ["mode": pan ? "pan" : "orbit", "dx": dx, "dy": dy, "height": bounds.height])
    }
}
struct BuildingCanvas:NSViewRepresentable {
    let model:StudioModel
    @Environment(\.colorScheme) var scheme
    func makeNSView(context:Context)->CanvasSurface {
        let v=CanvasSurface(frame:.zero)
        v.install(model)
        v.setAccessibilityElement(true);v.setAccessibilityLabel("三维建筑画布")
        return v
    }
    func updateNSView(_ view:CanvasSurface,context:Context){view.whiteCanvas = scheme != .dark}
}
