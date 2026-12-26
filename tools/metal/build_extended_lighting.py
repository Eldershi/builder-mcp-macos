"""Build clear-weather editor previews from reviewed local Modrinth archives.
Inputs are projects.json and each slug's .zip + Modrinth version .json.
Only numeric parameters are read. The preview uses the editor's shadow map,
light propagation and sky approximation, without temporal or screen-space passes.
"""
import hashlib
import json
from pathlib import Path
import re
import sys
from zipfile import ZipFile

NUM = r"([-+]?(?:\d*\.)?\d+(?:[eE][+-]?\d+)?)"


def capture(pattern, text):
    m = re.search(pattern, text, re.M)
    if not m:
        raise ValueError(f"Missing shader parameter {pattern}")
    return m.group(1)


def define(s, key):
    return float(capture(r"^\s*#define\s+" + key + r"\s+" + NUM, s))


def values(s):
    return list(map(float, s.split(",")))


def color(rgb, scale=1.0):
    assert len(rgb) == 3
    return "float3(" + ", ".join(str(round(v * scale, 10)) for v in rgb) + ")"


def vector(s, name):
    return color(values(capture(r"\b" + name + r"\s*=\s*[^;]*?vec3\(([^()]+)\)", s)))


def kappa(read):
    util = read("lib/util/const.glsl")
    air = read("lib/atmos/air/const.glsl")
    settings = read("settings.glsl")
    vertex = read("program/deferred/vertexComplex.vsh")

    def scaled(key, multiplier):
        k = float(capture(key + r"\s*=\s*vec3\([^()]+\)\s*\*\s*" + NUM, air))
        return f"({vector(air, key)} * {k * define(settings + air, multiplier)})"

    def poly(key, t):
        coeff = values(capture(key + r"\s*=\s*vec4\(([^()]+)\)", vertex))
        return sum(v * t**(3-i) for i, v in enumerate(coeff))

    # Evaluate the pack's black-body chromaticity at its default lamp temperature.
    x = poly("vx", 1.0 / define(settings, "blocklightBaseTemp"))
    y = poly("vy", x)
    matrix = values(capture(r"CT_XYZ_AP1\s*=\s*mat3\(([^()]+)\)", util))
    xyz = [x/y, 1, (1-x-y)/y]
    lamp = [sum(v * matrix[i+j] for j,v in enumerate(xyz)) for i in (0,3,6)]
    return f"""
        // One atmospheric scale height, with a fixed outdoor exposure reference.
        float3 air = exp(-{scaled("airRayleighCoeff", "airRayleighMult")} * (8000.0 / max(0.085, altitude)));
        float3 source = mix({scaled("moonIllum", "moonlightIllum")} * 0.72,
                            {scaled("sunIllum", "sunlightIllum")} * air / 105.0, day);
        float3 sky = mix(float3(0.025,0.044,0.089), float3(0.22,0.33,0.54), day);
        float3 lamp = {color(lamp, define(settings,"blocklightIllum") / lamp[0])} * torch * 1.65;
        float3 hdr = linearRGB * (sky * skyLight + source * direct + lamp + 0.012) * exposure;
        return pow(saturate(1.0 - exp(-hdr * 1.22)), float3(1.0/2.2));"""


def spook(read):
    s = read("lib/common.glsl")
    c = read("lib/colors/lightAndAmbientColors.glsl")
    lamp = vector(read("lib/colors/blocklightColors.glsl"), "blocklightCol")
    noon = capture(r"noonClearLightColor\s*=\s*vec3\([^()]+\)\s*\*\s*" + NUM, c)
    dusk = capture(r"sunsetClearLightColor\s*=[^;]*?\)\s*\*\s*" + NUM, c)
    return f"""
        float3 dusk = pow({vector(c,"sunsetClearLightColor")}, float3(2.5 - noon)) * {dusk};
        float3 sun = mix(dusk, {vector(c,"noonClearLightColor")} * {noon}, noon);
        float3 source = mix({vector(c,"nightClearLightColor")} * 0.72, sun, day);
        float3 sky = mix({vector(c,"nightClearAmbientColor")} * 1.74,
                         pow(float3(0.32, 0.47, 0.73), float3(0.75)) * 0.85, day);
        float3 light = sky * skyLight + source * direct + {lamp} * torch * 8.0 + 0.015;
        float3 rgb = albedo * sqrt(light) * (exposure * {define(s,"TM_EXPOSURE")});
        float luma = dot(rgb, weights);
        rgb = mix(rgb, float3(luma), {define(s,"TM_DARK_DESATURATION")} * saturate(1.0 - 2.0*luma));
        return saturate(pow(rgb, float3({define(s,"TM_CONTRAST")})));"""


def like_vanilla(read):
    s = read("style_vanilla.glsl")

    def rgb(key, suffix="", scale=1):
        return color([define(s, key+"_"+channel+suffix) for channel in ("RED","GREEN","BLUE")], scale)

    def gradient(key):
        palette = [rgb(key+"_"+t, scale=define(s,key+"_"+t+"_BRIGHTNESS"))
                   for t in ("SUNRISE", "SUNSET", "DAY", "NIGHT")]
        rise, dusk, noon, night = palette
        return f"mix({night}, mix(mix({rise}, {dusk}, evening), {noon}, noon), day)"

    return f"""
        float3 sun = {gradient("SKYLIGHT")};
        float3 ambient = {gradient("AMBIENT")};
        float3 lamp = mix({rgb("BLOCK","_DARK")}, {rgb("BLOCK","_BRIGHT")}, blockLight);
        lamp *= torch * {define(s,"BLOCK_BRIGHTNESS")} * mix({define(s,"BLOCK_BRIGHTNESS_NIGHT_MULT")},1.0,day);
        float3 lighting = ambient * skyLight * 0.62 + sun * direct * 0.48 + lamp + 0.035;
        float3 rgb = albedo * lighting * exposure;
        return saturate(mix(rgb, float3(dot(rgb, weights)), (1.0-day) * {define(s,"NIGHT_SATURATION_DECREASE")}));"""


def vanilla_plus(read):
    s = read("settings.glsl")
    c = read("lib/atmos/colorsDefault.glsl").split("#if colorPreset <= 1")[1].split("#elif")[0]
    colors = re.findall(r"vec3\(([^()]+)\)\s*\*\s*" + NUM, c)
    rise, noon, dusk, _, moon, night = [color(values(rgb),float(k)) for rgb,k in colors[:6]]
    solar = capture(r"daytimeColor\([^;]*\)\s*\*\s*" + NUM, c)
    lamp = color([define(s,"Blocklight"+k) for k in "RGB"], define(s,"BlocklightL"))
    return f"""
        float3 sun = mix(mix({rise}, {dusk}, evening), {noon}, noon) * {solar};
        float3 source = mix({moon}, sun, day);
        float3 sky = mix({night}, mix(float3(0.32,0.50,0.88), sun / 2.71828, 0.3) * 0.5, day);
        float3 hdr = linearRGB * (source * direct + sky * skyLight + {lamp} * torch * 1.6 + 0.008);
        hdr *= exposure * {define(s,"exposureBias")} * mix(2.5, 0.78, day);
        return pow(saturate(hdr / (1.0 + 0.63 * hdr)), float3(1.0/2.2));"""


def vibrance(read):
    s = read("lib/common/settings.glsl")
    t = read("lib/post/tonemap.glsl").split("vec3 ACESTonemap")[1].split("}")[0]
    a,b,c,d,e = re.findall(r"float [a-e]\s*=\s*" + NUM, t)
    lights = read("lib/lighting/shading.glsl")
    gain = capture(r"vec3 blocklight\s*=\s*vec3\([^()]+\)\s*\*\s*" + NUM, lights)
    curve = capture(r"lightmap\.x\s*\*\s*" + NUM, lights)
    return f"""
        float3 lamp = {vector(lights,"blocklight")} * {gain} * exp(blockLight * {curve} - 1.0);
        float3 sky = mix(float3(0.006,0.008,0.019), float3(0.12,0.15,0.20), day);
        float3 source = mix(float3(0.033,0.044,0.085), mix(float3(0.9,0.39,0.18),float3(1.0),noon),day);
        float3 v = linearRGB * (sky * skyLight + source * direct + lamp * {define(s,"BLOCKLIGHT_STRENGTH")} * 0.14 + {define(s,"AMBIENT_STRENGTH")});
        v *= exposure * {define(s,"EXPOSURE")} * 0.04;
        float3 rgb = pow(saturate((v * ({a} * v + {b})) / (v * ({c} * v + {d}) + {e})), float3(1.0/2.2));
        rgb = mix(float3(dot(rgb,weights)), rgb, {define(s,"SATURATION")});
        return saturate((rgb - 0.5) * {define(s,"CONTRAST")} + 0.5);"""


PACKS = [
    ("kappa-shader", "5.3", kappa, "lib/util/const.glsl", "日月光色、瑞利散射与灯温"),
    ("spooklementary", "v2.0.4", spook, "lib/common.glsl", "日照、灯光色与暗部去饱和"),
    ("i-like-vanilla", "v1.5.0b", like_vanilla, "basics/setting_defines.glsl", "分时天光、环境光与灯光色"),
    ("vanilla-plus-shader", "3.3", vanilla_plus, "lib/util/const.glsl", "日月光色、天空色与灯光色"),
    ("visual-vibrance", "0.3.5a", vibrance, "lib/common/settings.glsl", "灯光衰减与 ACES 色调映射"),
]

HEADER = """#include <metal_stdlib>
using namespace metal;

// Clear-overworld preview, using editor illumination instead of game frame buffers.
inline float3 extendedLighting(int style, float3 albedo, float diffuse, float shadow,
                              float blockLight, float skyLight, float timeAngle, float exposure) {
    float angle = fract(timeAngle) * 6.28318530718;
    float altitude = sin(angle);
    float day = smoothstep(-0.18, 0.10, altitude);
    float noon = smoothstep(0.0, 0.82, altitude);
    float evening = 0.5 - 0.5 * cos(angle);
    float torch = blockLight / (4.0 - 3.0 * blockLight);
    float direct = saturate(diffuse) * (shadow < 0.0 ? pow(skyLight, 8.0) : shadow * skyLight);
    float3 weights = float3(0.2126,0.7152,0.0722);
    float3 linearRGB = pow(max(albedo, float3(0.0)), float3(2.2));
"""


def build(base):
    projects = json.loads((base/"projects.json").read_text())["hits"]
    metadata = []
    msl = HEADER
    for rank,(slug,version,shader,config,detail) in enumerate(PACKS, 16):
        hit = projects[rank-1]
        archive = base/(slug+".zip")
        data = archive.read_bytes()
        versions = json.loads((base/(slug+".json")).read_text())
        digest = hashlib.sha512(data).hexdigest()
        if hit["slug"] != slug or not any(v["version_number"] == version and
                any(f["hashes"]["sha512"] == digest for f in v["files"]) for v in versions):
            raise ValueError(f"Unexpected archive at rank {rank}, expected {slug} {version}")
        with ZipFile(archive) as z:
            def read(name):
                source = z.read("shaders/" + name).decode("utf-8", errors="replace")
                return re.sub(r"/\*[\s\S]*?\*/|//[^\n]*", "", source)
            selector = r"#elif SHADER_STYLE == 4\s+const float " if rank == 17 else ""
            tilt = float(capture(selector + r"sunPathRotation\s*=\s*" + NUM, read(config)))
            msl += f'    // {hit["title"]} {version}\n    if (style == {rank}) {{' + shader(read) + "\n    }\n"
        metadata.append(dict(id=rank, name=hit["title"], version=version, tilt=tilt, detail=detail,
                             packSHA256=hashlib.sha256(data).hexdigest()))
    output = Path(__file__).resolve().parent/"generated"
    output.mkdir(exist_ok=True)
    (output/"ExtendedLighting.metal").write_text(msl+"    return albedo;\n}\n")
    (output/"ExtendedLighting.json").write_text(json.dumps(metadata, ensure_ascii=False, indent=2)+"\n")


if __name__ == "__main__":
    build(Path(sys.argv[1]))
