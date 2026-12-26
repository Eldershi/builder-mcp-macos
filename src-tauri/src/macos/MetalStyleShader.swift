import Foundation
import simd

extension MetalFrame {
    var lightParameters: [SIMD4<Float>] {
        var result = [SIMD4<Float>]()
        for matrix in [projection * view, shadowProjection * shadowView, rotation.transpose] {
            let c = matrix.columns
            result += [c.0, c.1, c.2, c.3]
        }
        result.append(SIMD4(shadowView.rowsZ, timeAngle))
        result.append([Float(style.id), exposure, shadows ? 1 : 0, adjustments.weather])
        for row in style.colors ?? MetalLook.studio.colors! {
            result.append(SIMD4(row[0], row[1], row[2], row[3]))
        }
        var minimum = SIMD4<Float>(repeating: 0.024)
        if style.id == 3 {
            let light = adjustments.bsl
            let strength = (light["MINLIGHT_I"] ?? 0.5) * (0.096 / 255)
            minimum = SIMD4(light["MINLIGHT_R"] ?? 128, light["MINLIGHT_G"] ?? 128,
                            light["MINLIGHT_B"] ?? 128, 0) * strength
        }
        result.append(minimum)
        return result
    }

    var finishParameters: [SIMD4<Float>] {
        let base = style.colors?[9][1] ?? (style.id == 21 ? 0 : Float(0.08))
        let values = style.id == 3 ? adjustments.bsl : [:]
        let settings: SIMD4<Float> = [base * adjustments.bloom, values["BLOOM_RADIUS"] ?? 2,
                                      values["VIBRANCE"] ?? 1, values["VIGNETTE_STRENGTH"] ?? 0]
        let curve: SIMD4<Float> = [values["TONEMAP_LOWER_CURVE"] ?? 1, values["TONEMAP_UPPER_CURVE"] ?? 1,
                                   values["TONEMAP_WHITE_CURVE"] ?? 2, values["TONEMAP_WHITE_PATH"] ?? 1]
        return [settings, curve]
    }
}

private extension simd_float4x4 {
    var rowsZ: SIMD3<Float> { [columns.0.z, columns.1.z, columns.2.z] }
}

enum MetalStyleShader {
    static func source(directory: URL) throws -> String {
        let pack = directory.appendingPathComponent("PackLighting.metal")
        guard FileManager.default.fileExists(atPath: pack.path) else { return shader }
        var text = "#define BUILDER_PACK 1\n"
        text += try String(contentsOf: pack, encoding: .utf8)
        for (file, key) in [("ExtraLighting","EXTRA"), ("ExtendedLighting","EXTENDED")] {
            let url = directory.appendingPathComponent(file+".metal")
            if FileManager.default.fileExists(atPath: url.path) {
                text += "\n#define BUILDER_" + key + " 1\n"
                text += try String(contentsOf: url, encoding: .utf8)
            }
        }
        return text + "\n" + shader
    }

    static let shader = """
#include <metal_stdlib>
using namespace metal;

struct LightingInput {
    float4x4 camera, shadow, orientation;
    float4 sunTime, options;
    float4 noon, dawn, dusk, night, sky, sunsetSky, moonSky, lamp, curve, gain, minimum;
};
struct PackVertex {
    float4 position [[attribute(0)]];
    float3 normal [[attribute(1)]];
    float4 uv [[attribute(2)]];
    float4 tint [[attribute(4)]];
    float4 material [[attribute(5)]];
    float4 cell [[attribute(9)]];
    float4 xLight [[attribute(10)]];
    float4 yLight [[attribute(11)]];
    float4 zLight [[attribute(12)]];
};
struct PackPoint {
    float4 pos [[position]];
    float2 uv;
    float3 tint;
    float3 normal;
    float2 light;
    float3 shadowPos;
    float emission;
};

vertex PackPoint packVertex(PackVertex v [[stage_in]], constant LightingInput &u [[buffer(0)]]) {
    PackPoint o;
    float3 local = v.position.xyz;
    if (v.cell.w < 0.0) local = (u.orientation * float4(local-0.5, 0)).xyz + 0.5;
    float4 p = float4(local + v.cell.xyz, 1.0);
    o.pos = u.camera * p;
    o.pos.z = (o.pos.z + o.pos.w) * 0.5;
    o.pos.y = -o.pos.y;
    o.uv = v.uv.xy;
    o.tint = v.tint.xyz;
    float3 n = abs(v.normal);
    o.normal = v.normal;
    float2 lm = (n.x >= n.y && n.x >= n.z) ? (v.normal.x < 0 ? v.xLight.xy : v.xLight.zw)
              : (n.y >= n.z) ? (v.normal.y < 0 ? v.yLight.xy : v.yLight.zw)
              : (v.normal.z < 0 ? v.zLight.xy : v.zLight.zw);
    o.light = saturate((lm*16.0 - 0.5)/15.0);
    o.emission = v.material.x == 15119.0 ? 1.0 : 0.0;
    o.shadowPos = (u.shadow*p).xyz * float3(0.5,0.5,0.1) + 0.5;
    return o;
}

inline float3 previewLottes(float3 v, float4 p) {
    float ad = p.x * p.y;
    float low = pow(p.z,p.x), high = pow(8.0f,p.x);
    float denominator = p.w * (pow(8.0f,ad) - pow(p.z,ad));
    float b = (p.w * high - low)/denominator;
    float c = low/p.w - b * pow(p.z,ad);
    return pow(v,float3(p.x)) / (b*pow(v,float3(ad)) + c);
}

inline float3 previewAgX(float3 v) {
    float3x3 inputGamut(float3(.842479,.042328,.042376),float3(.078434,.878469,.078434),float3(.079224,.079166,.879143));
    float3x3 outputGamut(float3(1.196879,-.052897,-.052972),float3(-.098021,1.151903,-.098043),float3(-.09903,-.098961,1.151074));
    float3 t = saturate((log2(max(inputGamut*v, float3(.00001)))+12.47393)/16.5);
    float3 q = (((((15.5*t-40.14)*t+31.96)*t-6.868)*t+.4298)*t+.1191)*t-.00232;
    return saturate(outputGamut*mix(float3(dot(q,float3(.2126,.7152,.0722))),q,1.25f));
}

inline float3 previewFilm(float3 x, float4 p) {
    float3 xx = p.x*x*x;
    return (xx + (.2*p.y)*x + .0015*p.z) / (xx + .2*x + .0525) - (.01/.35)*p.z;
}

inline float3 previewUchimura(float3 x) {
    float3 toe = 1.0 - smoothstep(float3(0),float3(.22),x);
    float3 shoulder = step(float3(.532),x);
    float3 low = .22*pow(x/.22,float3(1.33));
    float3 high = 1.0-.468*exp(min(float3(0),(.532-x)/.468));
    return mix(mix(x, low, toe), high, shoulder);
}

inline float3 previewCore(constant LightingInput &u, int id, float3 tex, float3 normal,
                          float ndl, float visibility, float2 lm) {
    float t = u.sunTime.w;
    float elevation = sin(t*6.28318531);
    float day = smoothstep(-.19f,.15f,elevation);
    float noon = smoothstep(0.0f,.88f,elevation);
    float3 twilight = t < .25 || t > .75 ? u.dawn.xyz : u.dusk.xyz;
    float3 direct = mix(u.night.xyz, mix(twilight,u.noon.xyz,noon),day);
    float3 ambient = mix(u.moonSky.xyz, mix(u.sunsetSky.xyz,u.sky.xyz,noon),day);
    float sky = lm.y*lm.y;
    float sun = ndl * (visibility < 0.0 ? sky*sky : visibility);
    float hemi = .75 + .23*normal.y + .055*abs(normal.z);
    float3 lamps = pow(u.lamp.xyz, float3(1.75)) * (lm.x*lm.x * (.26 + 1.38*lm.x*lm.x));
    float3 illumination = ambient * (sky*hemi) + direct * sun + lamps + u.minimum.xyz;
    float3 x = max(float3(0), pow(tex,float3(2.2)) * illumination * (u.options.y * u.gain.x));
    float4 p = u.curve;
    float3 mapped;
    if (id == 6) return previewAgX(x);
    if (id == 5) mapped = previewFilm(x,p) / previewFilm(float3(p.w),p);
    else if (id == 8 || ((id == 1 || id == 2) && u.gain.z > .5f)) mapped = x / pow(1.0 + pow(x,float3(p.x)),float3(1.0/p.x));
    else if (id == 9) {
        mapped = previewUchimura(x);
        float luma = dot(mapped,float3(.2126,.7152,.0722));
        mapped = mix(float3(luma),mapped,p.x);
    } else if (id == 10) {
        float avg = dot(x,float3(1.0/3.0));
        mapped = x*(1.0 + avg*(1.0-p.y)/(p.x*p.x)) / (1.0-p.y+avg);
    } else mapped = previewLottes(x,p);
    return pow(saturate(mapped), float3(1.0/2.2));
}

fragment float4 packFragment(PackPoint v [[stage_in]], constant LightingInput &u [[buffer(0)]],
           texture2d<float> atlas [[texture(0)]], sampler pixel [[sampler(0)]],
           depth2d<float> depth [[texture(1)]], sampler cmp [[sampler(1)]]) {
    float4 albedo = atlas.sample(pixel,v.uv);
    if (albedo.w < .1) discard_fragment();
    float3 rgb = saturate(albedo.xyz * v.tint);
    float3 normal = v.normal * rsqrt(max(dot(v.normal,v.normal), .00001f));
    float ndl = saturate(dot(normal,u.sunTime.xyz));
    float3 p = v.shadowPos;
    float visibility = -1.0;
    if (u.options.z > .5) {
        visibility = 1.0;
        if (all(p > float3(0)) && all(p < float3(1)) && ndl > .001) {
            float stepSize = 1.0/float(depth.get_width());
            float bias = (.12 + .31*sqrt(1.0-ndl*ndl)/ndl) * stepSize;
            visibility = 0.0;
            for (int i=0; i<4; ++i) {
                float2 offset = float2(i&1, i>>1) - .5;
                visibility += .25 * depth.sample_compare(cmp,p.xy+stepSize*offset,p.z-bias);
            }
        }
    }
    // Diffuse cloud cover softens direct illumination. Keep block lights
    // independent of the sun and keep interior surfaces out of the sky tint.
    float overcast = saturate(u.options.w);
    ndl *= 1.0 - 0.72 * overcast;
    if (visibility >= 0.0) visibility = mix(visibility, 1.0f, 0.55 * overcast);
    int id = int(u.options.x);
    float3 lit;
#ifdef BUILDER_PACK
    if (id==7) lit = makeupLighting(rgb,ndl,visibility,v.light.x,v.light.y,u.sunTime.w,u.options.y);
    else if (id==21) lit = sildurLighting(rgb,ndl,visibility,v.light.x,v.light.y,u.sunTime.w,u.options.y);
#ifdef BUILDER_EXTRA
    else if (id>=11 && id<=15) lit = extraLighting(id,rgb,ndl,visibility,v.light.x,v.light.y,u.sunTime.w,u.options.y);
#endif
#ifdef BUILDER_EXTENDED
    else if (id>=16 && id<=20) lit = extendedLighting(id,rgb,ndl,visibility,v.light.x,v.light.y,u.sunTime.w,u.options.y);
#endif
    else
#endif
        lit = previewCore(u,id,rgb,normal,ndl,visibility,v.light);
    if (!all(isfinite(lit))) lit = rgb;
    if (overcast > 0.0) {
        float sky = overcast * v.light.y * (1.0 - 0.8 * v.light.x);
        float luma = dot(lit,float3(.2126,.7152,.0722));
        lit = mix(lit,luma * float3(.89,.96,1.04),.36 * sky);
    }
    return float4(max(lit,rgb*v.emission*(1.32*u.options.y)),albedo.w);
}

struct PackUV { float2 uv [[user(locn0)]]; };
struct FinishInput { float4 settings, curve; };
fragment float4 packFinish(PackUV p [[stage_in]], texture2d<float> image [[texture(0)]],
                            sampler s [[sampler(0)]], constant FinishInput &u [[buffer(0)]]) {
    float3 base = image.sample(s,p.uv).rgb;
    if (u.settings.x > 0.0f) {
        float2 pixel = 1.0f / float2(image.get_width(), image.get_height());
        float3 glow = 0.0f;
        for (int i=0;i<8;i++) {
            float angle = i*.7853981634;
            float2 dir = float2(cos(angle),sin(angle)) * pixel * (u.settings.y * .5f);
            glow += max(image.sample(s,p.uv+dir*3.0).xyz-.92,0.0f);
            glow += max(image.sample(s,p.uv+dir*9.0).xyz-.92,0.0f)*.5;
        }
        base += glow * (u.settings.x / 6.0f);
    }
    // Imported numeric controls shape this preview independently of the
    // optional local GLSL conversion pipeline.
    if (any(u.curve != float4(1, 1, 2, 1))) {
        float3 c = saturate(base);
        float3 low = .5f * pow(saturate(2 * c), float3(u.curve.x));
        float3 high = 1 - .5f * pow(saturate(2 * (1-c)), float3(u.curve.y));
        c = select(low, high, c > .5f);
        float3 shoulder = smoothstep(float3(.3f), float3(1), c);
        c += (.035f * (u.curve.z - 2)) * shoulder + (.16f * (u.curve.w - 1)) * (1-c) * shoulder;
        base = max(float3(0), c);
    }
    if (u.settings.z != 1) {
        float grey = dot(base, float3(.2126, .7152, .0722));
        float saturation = max(max(base.r,base.g),base.b) - min(min(base.r,base.g),base.b);
        base = mix(float3(grey), base, 1 + (u.settings.z - 1) * (1 - saturate(saturation)));
    }
    float2 d = p.uv - .5f;
    float edge = dot(d, d);
    return float4(base * saturate(1 - u.settings.w * edge * edge), 1);
}
"""
}
