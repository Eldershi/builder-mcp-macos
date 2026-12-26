#!/usr/bin/env python3
"""Generate local, per-surface Metal lighting for the two supported ZIP versions."""
import argparse
import hashlib
import json
from pathlib import Path
import re
import tempfile
from zipfile import ZipFile


ROOT = Path(__file__).resolve().parent
MAKEUP = 'MakeUp-UltraFast-9.6a.zip'
SILDUR = "Sildur's Enhanced Default v1.20 Fast.zip"


def read_shader(archive, name):
    text = archive.read("shaders/" + name).decode("utf-8-sig")
    return re.sub(r"//[^\n]*|/\*[\s\S]*?\*/", "", text)


def required(text, pattern):
    match = re.search(pattern, text, re.MULTILINE)
    if not match:
        raise ValueError("Unexpected shader format for " + pattern)
    return match[1]


def number(text, key):
    return required(text, rf"^\s*#define\s+{key}\s+([\d.]+)\b")


def make_function(archive, path, name):
    text = read_shader(archive, path)
    function = required(text, rf"^((?:vec3|float) {name}\([^)]*\)\s*\{{[^}}]*\}})")
    return "inline " + function.replace("vec3", "float3").replace(name, "mu_" + name)


def makeup(archive):
    settings = read_shader(archive, "lib/config.glsl")
    colors = read_shader(archive, "lib/color_utils.glsl")
    scheme = number(settings, "COLOR_SCHEME")
    temperature = number(settings, "BLOCKLIGHT_TEMP")
    if scheme != "1" or temperature != "1":
        raise ValueError("Expected the New Shoka and warm blocklight defaults of MakeUp 9.6a.")
    palette = colors.split("#elif COLOR_SCHEME == 1")[1].split("#elif")[0]
    candles = colors.split("#elif BLOCKLIGHT_TEMP == 1")[1].split("#elif")[0]
    parameters = {
        "night": number(settings, "NIGHT_BRIGHT"),
        "minLight": number(settings, "AVOID_DARK_LEVEL"),
        "omniTint": number(palette, "OMNI_TINT"),
    }
    for name in ("LIGHT_DAY_COLOR", "LIGHT_NIGHT_COLOR", "LIGHT_SUNSET_COLOR",
                 "ZENITH_DAY_COLOR", "ZENITH_NIGHT_COLOR", "ZENITH_SUNSET_COLOR",
                 "CANDLE_BASELIGHT"):
        text = candles if name == "CANDLE_BASELIGHT" else palette
        values = required(text, rf"#define\s+{name}\s+vec3\(([\d., ]+)\)")
        parameters[name] = "float3(" + values + ")"
    helpers = [
        make_function(archive, "lib/day_blend.glsl", "dayBlendVoxy"),
        make_function(archive, "lib/basic_utils.glsl", "sixthPow"),
        make_function(archive, "lib/luma.glsl", "colorAverage"),
        make_function(archive, "lib/luma.glsl", "luma"),
        make_function(archive, "lib/tone_maps.glsl", "custom_sigmoid"),
    ]
    # Bind the editor's light levels to MakeUp's normalised Minecraft coordinates.
    light = read_shader(archive, "src/light_vertex.glsl")
    parameters["candle"] = required(light, r"^candleColor = (.*?);").replace(
        "sixthPow", "mu_sixthPow").replace("CANDLE_BASELIGHT", parameters["CANDLE_BASELIGHT"])
    parameters["strength"] = required(light, r"float omniStrength = (.*?);")
    parameters["coordScale"] = required(read_shader(archive, "src/basiccoords_vertex.glsl"),
                                         r"gl_MultiTexCoord1\).xy \* ([0-9.]+);")
    parameters["sky"] = required(light, r"^illumination.y = (.*?);")
    params = read_shader(archive, "shaders.properties")
    for mixer in ("dayMixer", "nightMixer"):
        parameters[mixer] = required(params, rf"uniform.float.{mixer}\s*=\s*(clamp\(.*?\))")
    parameters["exposure"] = required(read_shader(archive, "common/composite_vertex.glsl"),
                                      r"exposure = (\(exp\(-exposure\).*?);").replace(
                                          "-exposure", "-meter")
    code = """
// MakeUp Ultra Fast by Javier Garduño, GNU Lesser General Public License v3.0.
// Clear overworld, full moon. The editor supplies visibility and per-face light.
inline float3 makeupLighting(float3 albedo, float diffuse, float shadow,
                             float blockLight, float skyLight, float timeAngle, float exposure) {{
    float dayMoment = fract(timeAngle);
    float moment_aux_2 = (dayMoment - 0.25) * (dayMoment - 0.25);
    float moment_aux_4 = (dayMoment - 0.75) * (dayMoment - 0.75);
    float dayMixer = {dayMixer};
    float nightMixer = {nightMixer};
    float nightScale = 2.0 * {night};
    float3 directLightColor = mu_dayBlendVoxy({LIGHT_SUNSET_COLOR}, {LIGHT_DAY_COLOR},
        {LIGHT_NIGHT_COLOR} * nightScale, dayMixer, nightMixer, dayMoment);
    float3 zenith = mu_dayBlendVoxy({ZENITH_SUNSET_COLOR}, {ZENITH_DAY_COLOR},
        {ZENITH_NIGHT_COLOR} * nightScale, dayMixer, nightMixer, dayMoment);
    float2 illumination = (saturate(float2(blockLight, skyLight)) * 15.0 + 0.5) / 16.0 * {coordScale};
    float visibleSky = saturate({sky});
    float3 candleColor = clamp({candle}, float3(0.0), float3(4.0));
    float directLightStrength = saturate(diffuse);
    float omniStrength = {strength};
    float3 omniColor = mix(zenith, directLightColor * 0.45, {omniTint});
    float3 minColor = omniColor * ({minLight} / max(mu_colorAverage(omniColor), 0.0001));
    float3 omniLight = mix(minColor, max(omniColor, minColor), visibleSky) * omniStrength;
    float worldTicks = dayMoment * 24000.0;
    float transition = saturate((13085.0 - worldTicks) / 600.0)
                     + saturate((worldTicks - 22915.0) / 600.0);
    float visibility = shadow < 0.0
        ? abs(transition * 2.0 - 1.0) * pow(visibleSky, 10.0)
        : shadow * visibleSky;
    float3 lighting = omniLight + visibility * directLightColor * directLightStrength + candleColor;
    // The editor has no sky or previous exposure buffer. Meter a neutral outdoor patch.
    float meter = max(0.0005, mu_luma(zenith + directLightColor * 0.5) * 2.5);
    float adapted = {exposure};
    return mu_custom_sigmoid(max(float3(0.0), albedo * lighting * adapted * exposure));
}}
"""
    return "\n\n".join(helpers) + "\n" + code.format(**parameters)


def sildur(archive):
    # Read numeric settings from the local pack. The lightmap is an editor approximation.
    settings = read_shader(archive, "shaders.settings")
    textured = read_shader(archive, "gbuffers_textured.fsh")
    vertex = read_shader(archive, "gbuffers_textured.vsh")
    if re.search(r"^\s*#define\s+(Tonemap|Colorboost)\b", settings, re.MULTILINE):
        raise ValueError("Expected Enhanced Default Fast with the default colour controls.")
    values = {
        "shadowGain": number(settings, "slight"),
        "unshadowedGain": required(textured, r"\(1\.0 \+ NdotLight\)\s*\*\s*([0-9.]+)"),
        "angleScale": required(vertex, r"NdotLight\s*=\s*clamp\(dot\(normal,.*?\)\)\*([0-9.]+)"),
        "angleBias": required(vertex, r"NdotLight\s*=\s*clamp\(dot\(normal,.*?\)\)\*[0-9.]+-([0-9.]+)"),
        "torchBase": required(textured, r"modlmap\s*=\s*([0-9.]+)"),
        "torchScale": required(textured, r"modlmap\s*=.*?lmcoord.s\*([0-9.]+)"),
        "torchPower": required(textured, r"torch_lightmap\s*=\s*max\(([0-9.]+)"),
        "torchOffset": required(textured, r"torch_lightmap\s*=.*?\)-([0-9.]+)"),
        "torchGain": required(textured, r"emissiveLight\s*=\s*clamp\(vec3\(([0-9.]+)"),
    }
    return """
// Sildur's Enhanced Default Fast. Independent approximation of a vanilla lightmap,
// with directional and emissive response parameterised from the installed ZIP.
inline float3 sildurLighting(float3 albedo, float diffuse, float shadow,
                            float blockLight, float skyLight, float timeAngle, float exposure) {{
    float sun = saturate(sin(timeAngle * 6.28318530718) * 1.65 + 0.12);
    float2 levels = saturate(float2(blockLight, skyLight));
    float2 light = levels / (4.0 - 3.0 * levels);
    float3 sky = mix(float3(0.09, 0.12, 0.19), float3(1.0), sun) * light.y;
    float3 torch = light.x * float3(1.4, 0.74 + 0.38 * light.x, 0.54 + 0.37 * light.x);
    float3 lightmap = saturate(0.035 + sky + torch);
    float facing = saturate({angleScale} * diffuse - {angleBias});
    float gain = {unshadowedGain} * (1.0 + facing);
    if (shadow >= 0.0) {{
        float range = {torchBase} - {torchScale} * ((levels.x * 15.0 + 0.5) / 16.0);
        float emission = saturate({torchGain} * ({torchPower} / (range * range) - {torchOffset}));
        gain = {shadowGain} * (1.0 + facing * shadow + emission);
    }}
    return saturate(albedo * lightmap * gain * exposure);
}}
""".format(**values)


def build(source, output):
    records = {}
    chunks = ["#include <metal_stdlib>\nusing namespace metal;"]
    for filename, version, function, option in [
        (MAKEUP, "9.6a", makeup, "SHADOW_CASTING"),
        (SILDUR, "1.20 Fast", sildur, "Shadows"),
    ]:
        path = source / filename
        with ZipFile(path) as archive:
            shader = function(archive)
        sidecar = path.with_suffix(".zip.txt")
        preset = sidecar.read_bytes() if sidecar.exists() else b""
        settings = dict(re.findall(r"^(\w+)=(true|false)\s*$", preset.decode(), re.MULTILINE))
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        records[function.__name__] = {
            "packName": filename,
            "version": version,
            "packSHA256": digest,
            "optionsSHA256": hashlib.sha256(preset).hexdigest(),
            "shadows": settings.get(option, "true") == "true",
            "preview": ("New Shoka, day blend, ambient and block light, sigmoid tone mapping. "
                        "Exposure uses a neutral sky proxy." if function is makeup else
                        "Approximate vanilla lightmap with directional and emissive light parameters. "
                        "Colour boost and tone mapping disabled by the pack."),
        }
        chunks.append(f"// {filename} (SHA-256 {digest})\n{shader}")
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=output.parent) as stage:
        for name, content in [("PackLighting.metal", "\n\n".join(chunks)),
                              ("PackLighting.json", json.dumps(records, indent=2) + "\n")]:
            path = Path(stage) / name
            path.write_text(content)
            path.replace(output / name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("shaderpacks", type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "generated")
    args = parser.parse_args()
    build(args.shaderpacks, args.output.resolve())
