import MetalKit
import SceneKit
import simd

// One fullscreen triangle at a capped resolution. No scene buffers or model redraws.
@MainActor final class SkyCanvas: MTKView {
    private struct SkyUniforms {
        var right, up, forward, sun, layers, detail, motion: SIMD4<Float>
    }
    private weak var studio: StudioModel?
    private let queue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private var lastTime = CACurrentMediaTime()
    private var drift: Float = 0
    private var moving = false
    private var lastCamera: simd_float4x4?
    private var lastProjection: simd_float4x4?

    init?(model: StudioModel, rect: NSRect) {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { return nil }
        self.queue = queue
        self.studio = model
        do {
            let shaders = try device.makeLibrary(source: skySource, options: nil)
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = shaders.makeFunction(name: "skyVertex")
            descriptor.fragmentFunction = shaders.makeFunction(name: "skyPixel")
            descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
            pipeline = try device.makeRenderPipelineState(descriptor: descriptor)
        } catch {
            NSLog("Builder Sky: %@", String(describing:error))
            return nil
        }
        super.init(frame: rect, device: device)
        isPaused = true
        enableSetNeedsDisplay = false
        autoResizeDrawable = false
        autoresizingMask = [.width,.height]
        preferredFramesPerSecond = 24
        setAccessibilityElement(false)
    }
    required init(coder: NSCoder) { fatalError("SkyCanvas requires a world") }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        if let window {
            NotificationCenter.default.addObserver(self, selector:#selector(updateActivity),
                name:NSWindow.didChangeOcclusionStateNotification, object:window)
        }
        updateActivity()
    }
    override func layout() {
        super.layout()
        guard bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(1.5, sqrt(960000 / (bounds.width * bounds.height)))
        let size = CGSize(width:max(1,(bounds.width*scale).rounded()),height:max(1,(bounds.height*scale).rounded()))
        if drawableSize != size {
            drawableSize = size
            if isPaused && !isHidden { draw() }
        }
    }
    func update(_ visible: Bool) {
        guard let studio else { return }
        isHidden = !visible
        let e = studio.environment, id = e.cloudSource(studio.lighting)
        moving = e.cloud(id,.speed) > 0 && e.cloud(id,.opacity) > 0 && e.cloud(id,.amount) > 0
        updateActivity()
    }
    @objc private func updateActivity() {
        let visible = !isHiddenOrHasHiddenAncestor && window?.occlusionState.contains(.visible) == true
        isPaused = !visible || !moving
        if visible && isPaused { draw() }
    }
    func cameraChanged() {
        guard isPaused, !isHidden, let world = studio?.world,
              world.eye.simdTransform != lastCamera || world.projection != lastProjection else { return }
        draw()
    }
    override func draw(_ dirtyRect: NSRect) {
        guard !isHidden, let studio, bounds.width > 0, bounds.height > 0,
              let descriptor = currentRenderPassDescriptor, let target = currentDrawable,
              let command = queue.makeCommandBuffer(), let encoder = command.makeRenderCommandEncoder(descriptor:descriptor)
        else { return }
        let world = studio.world, e = studio.environment
        let transform = world.eye.simdTransform, projection = world.projection
        lastCamera = transform
        lastProjection = projection
        let id = e.cloudSource(studio.lighting)
        func setting(_ key: CloudSetting) -> Float { Float(e.cloud(id,key)/100) }
        let now = CACurrentMediaTime()
        drift += Float(min(0.1,now-lastTime)) * setting(.speed)
        lastTime = now
        let ortho = abs(projection.columns.3.w) > 0.5
        let sy: Float = ortho ? 0.38 : 1/max(0.1,projection.columns.1.y)
        let sx = sy * Float(bounds.width/bounds.height)
        var uniforms = SkyUniforms(
            right:transform.columns.0*sx, up:transform.columns.1*sy, forward:-transform.columns.2,
            sun:SIMD4(studio.lighting.solarPosition, e.weather.amount),
            layers:SIMD4(setting(.amount),setting(.height),setting(.scale),setting(.opacity)),
            detail:SIMD4(setting(.thickness),setting(.brightness),setting(.detail),id == 0 ? 0 : 1),
            motion:SIMD4(drift, world.eye.simdPosition.x, world.eye.simdPosition.z,0))
        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms,length:MemoryLayout<SkyUniforms>.stride,index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        command.present(target)
        command.commit()
    }
}

private let skySource = """
#include <metal_stdlib>
using namespace metal;
struct SkyUniforms { float4 right, up, forward, sun, layers, detail, motion; };
struct RayVertex { float4 position [[position]]; float2 uv; };
vertex RayVertex skyVertex(uint i [[vertex_id]]) {
    float2 p = float2(i == 1 ? 3 : -1, i == 2 ? 3 : -1);
    return {float4(p,0,1), p};
}
float hash21(float2 p) {
    float3 a = fract(float3(p.xyx)*float3(.1031,.1030,.0973));
    a += dot(a, a.yzx + 33.33);
    return fract((a.x + a.y) * a.z);
}
float noiseSky(float2 p) {
    float2 i = floor(p), f = fract(p);
    f = f*f*(3.0-2.0*f);
    return mix(mix(hash21(i),hash21(i+float2(1,0)),f.x),
               mix(hash21(i+float2(0,1)),hash21(i+1.0),f.x),f.y);
}
float densitySky(float2 p, float detail) {
    float a = noiseSky(p);
    return a + (noiseSky(2.17*p+4.1)-.5)*.37*detail + (noiseSky(5.09*p)-.5)*.17*detail;
}
float occupied(float2 cell, float threshold) {
    float2 p = cell * .25;
    return step(threshold,noiseSky(p)+.19*(hash21(p)-.5));
}
// Integrate only across the boundaries crossed by this sky pixel. Blocks
// keep their square corners, even when the sky is rendered below Retina size.
float cloudCoverage(float2 grid, float2 footprint, float threshold) {
    float2 cell = floor(grid);
    float2 offset = fract(grid)-.5;
    float2 fraction = saturate(.5-(.5-abs(offset))/max(float2(.0001),footprint));
    float value = occupied(cell,threshold);
    if (fraction.x > 0) value = mix(value,occupied(cell+float2(sign(offset.x),0),threshold),fraction.x);
    if (fraction.y > 0) {
        cell.y += sign(offset.y);
        float other = occupied(cell,threshold);
        if (fraction.x > 0) other = mix(other,occupied(cell+float2(sign(offset.x),0),threshold),fraction.x);
        value = mix(value,other,fraction.y);
    }
    return value;
}
fragment float4 skyPixel(RayVertex fragmentIn [[stage_in]], constant SkyUniforms& u [[buffer(0)]]) {
    float3 ray = normalize(u.forward.xyz + u.right.xyz*fragmentIn.uv.x + u.up.xyz*fragmentIn.uv.y);
    float3 sun = u.sun.xyz;
    float wet = u.sun.w, day = smoothstep(-.16,.21,sun.y);
    float dusk = (1.0-smoothstep(.01,.31,abs(sun.y)))*(1.0-wet);
    float facing = dot(ray,sun);
    float3 zenith = mix(float3(.018,.032,.098), float3(.18,.44,.88),day);
    float3 horizon = mix(float3(.085,.135,.245),float3(.77,.896,.98),day);
    horizon = mix(horizon,float3(1.0,.567,.298),dusk*(.52+.45*facing));
    float3 ground = mix(float3(.032,.042,.078),float3(.56,.695,.81),day);
    float3 rgb = mix(horizon,zenith,pow(saturate(ray.y),.55));
    rgb = mix(rgb,ground,smoothstep(.0,.84,-ray.y));
    rgb = mix(rgb,float3(.42,.492,.59)*(.25+.75*day)*(1.0-.27*ray.y),wet*.91);
    float stars = step(.995,hash21(floor(ray.xz*420.0/(ray.y+1.03))));
    rgb += stars*(1.0-day)*smoothstep(.0,.27,ray.y)*(1.0-wet)*.81;
    float3 axis = normalize(cross(sun, abs(sun.y) > .999 ? float3(1,0,0) : float3(0,1,0)));
    float2 uv = float2(dot(ray,axis),dot(ray,cross(axis,sun)));
    float dist = max(abs(uv.x),abs(uv.y));
    float glow = pow(abs(facing),96.0);
    float disc = 1.0-smoothstep(.043,.046,dist);
    float3 tone = facing > 0.0 ? float3(1,.82,.48) : float3(.67,.78,1);
    rgb += tone*(glow*.36+disc)*smoothstep(-.04,.04,ray.y)*(1.0-wet);
    float elevation = ray.y + .052;
    if (elevation > .018 && u.layers.x > 0 && u.layers.w > 0) {
        float2 slope = ray.xz / max(.055,elevation);
        float2 p = (slope * (1.32*u.layers.y) + .019*u.motion.yz + u.motion.x*float2(.076,.013)) / u.layers.z;
        float threshold = .80 - u.layers.x*.69 - wet*.25;
        float weight, shade;
        if (u.detail.w < .5) {
            float2 grid = p*4.0;
            float2 footprint = fwidth(grid);
            float top = cloudCoverage(grid,footprint,threshold);
            float side = cloudCoverage(grid+slope*.148/u.layers.z,footprint,threshold);
            weight = max(top,side);
            shade = mix(.73,1.0,top);
        } else {
            float density = densitySky(p, u.detail.z);
            float lit = densitySky(p + sun.xz*.13*u.detail.x, u.detail.z);
            weight = smoothstep(threshold-.11,threshold+.19,density) * saturate(.42+u.detail.x*.65);
            shade = clamp(.97 + (density-lit)*.65 - (density-threshold)*.24*u.detail.x,.48,1.08)*u.detail.y;
        }
        float3 cloud = mix(float3(.15,.195,.30),float3(1.0,.99,.985),day);
        cloud = mix(cloud,float3(.98,.615,.465),dusk*.63);
        cloud *= (1.0-.48*wet)*shade;
        rgb = mix(rgb,cloud,weight*u.layers.w*smoothstep(.02,.21,elevation));
    }
    return float4(saturate(rgb),1);
}
"""
