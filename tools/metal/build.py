#!/usr/bin/env python3
"""Build local Metal shaders from BSL 10.1.8 and its adjacent Iris preset.

Requires clang, glslang and spirv-cross on PATH, or --tools pointing at an
extracted Homebrew tree. The generated shader sources stay on this Mac.
"""
import argparse
from hashlib import sha256
import json
import os
from pathlib import Path, PurePosixPath
import re
import shutil
import subprocess
import tempfile
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parent
PROGRAMS = {
    "terrain": "gbuffers_terrain",
    "terrainShadow": "gbuffers_terrain",
    "shadow": "shadow",
    "bloom": "composite4",
    "tone": "composite5",
    "fxaa": "composite6",
    "final": "final",
}
ATTRIBUTES = [
    "mcPosition", "mcNormal", "mcUV", "mcLM", "mcColor",
    "mc_Entity", "mc_midTexCoord", "at_tangent", "at_midBlock",
]
GL_COMPATIBILITY = {
    "texture2DGradARB": "textureGrad",
    "texture2DLod": "textureLod",
    "texture2D": "texture",
    "texture3D": "texture",
    "shadow2DLod": "compatShadowLod",
    "shadow2D": "compatShadow",
    "gl_VertexID": "gl_VertexIndex",
    "gl_ModelViewMatrix": "uModel",
    "gl_ProjectionMatrix": "uProjection",
    "gl_NormalMatrix": "uNormal",
    "gl_Vertex": "mcPosition",
    "gl_Normal": "mcNormal",
    "gl_Color": "mcColor",
    "gl_MultiTexCoord0": "mcUV",
    "gl_MultiTexCoord1": "mcLM",
}
INCLUDE = re.compile(r'^\s*#include\s+["<]([^">]+)[">]', re.MULTILINE)
VARYING = re.compile(r"\bvarying\s+(\w+)\s+([^;]+);")
DEFINE = re.compile(r"^[ \t]*(?://[ \t]*)?#define[ \t]+(\w+)[^\n]*", re.MULTILINE)
LIGHT_CONTROLS = {prefix + component
                  for prefix in ("LIGHT_M", "LIGHT_D", "LIGHT_E", "LIGHT_N", "AMBIENT_M",
                                 "AMBIENT_D", "AMBIENT_E", "AMBIENT_N", "BLOCKLIGHT_", "MINLIGHT_")
                  for component in "RGBI"}
TONE_CONTROLS = {"VIBRANCE", "EXPOSURE", "TONEMAP_LOWER_CURVE", "TONEMAP_UPPER_CURVE",
                 "TONEMAP_WHITE_CURVE", "TONEMAP_WHITE_PATH", "VIGNETTE_STRENGTH", "BLOOM_RADIUS"}
FACE_LIGHTING = """
layout(location=10) in vec4 faceLightA;
layout(location=11) in vec4 faceLightB;
layout(location=12) in vec4 faceLightC;

vec4 instanceLightmap(vec3 n) {
    vec3 a = abs(n);
    vec2 light;
    if (a.x >= a.y && a.x >= a.z)
        light = n.x < 0.0 ? faceLightA.xy : faceLightA.zw;
    else if (a.y >= a.z)
        light = n.y < 0.0 ? faceLightB.xy : faceLightB.zw;
    else
        light = n.z < 0.0 ? faceLightC.xy : faceLightC.zw;
    return vec4(light, 0.0, 1.0);
}
"""


def apply_settings(source, options):
    def option(match):
        key = match[1]
        value = options.get(key)
        if value is None:
            return match[0]
        if value == "false":
            return ""
        return "#define " + key + ("" if value == "true" else " " + value)

    source = DEFINE.sub(option, source)
    for key in ("shadowMapResolution", "shadowDistance", "sunPathRotation"):
        if key in options:
            source = re.sub(r"(const \w+ " + key + r"\s*=\s*)[^;]+;",
                            lambda m: m[1] + options[key] + ";", source)
    # The editor fits the complete structure into an orthographic shadow map.
    # Radial warping would curve a planar face between its four vertices.
    source, count = re.subn(r"const float shadowMapBias\s*=\s*[^;]+;",
                            "const float shadowMapBias = 0.0;", source)
    if not count:
        raise ValueError("Missing BSL shadowMapBias setting")
    return source


def expand(archive, filename, options, stack=()):
    if filename in stack:
        raise ValueError("Recursive shader include: " + filename)
    path = PurePosixPath(filename)
    source = archive.read("shaders/" + filename).decode("utf-8-sig")
    if filename == "lib/settings.glsl":
        source = apply_settings(source, options)
    if filename == "program/composite5.glsl" and options.get("BLOOM_RADIUS") == "live_BLOOM_RADIUS":
        # Preserve all three BSL filters instead of baking in one at compile time.
        source, count = re.subn(
            r"#if BLOOM_RADIUS == 1\s*vec3 blur = ([^;]+);\s*"
            r"#elif BLOOM_RADIUS == 2\s*vec3 blur = ([^;]+);\s*"
            r"#else\s*vec3 blur = ([^;]+);\s*#endif",
            r"vec3 blur = live_BLOOM_RADIUS < 1.5 ? (\1) : (live_BLOOM_RADIUS < 2.5 ? (\2) : (\3));",
            source)
        if count != 1:
            raise ValueError("Missing BSL bloom radius filters")
    if filename == "lib/lighting/shadows.glsl":
        # MetalFrame projects XY over 2 * 1.45 * extent. The Z scale after
        # BSL's depth compression is 0.05 / extent. Allow 1.5 texels of slope.
        source, count = re.subn(r"distortBias\s*\*=\s*8\.0\s*\*\s*distortBias;",
                                "distortBias = 1.5 * 2.0 * 1.45 * 0.05;", source)
        if not count:
            raise ValueError("Missing BSL shadow slope adjustment")

    def include(match):
        name = match[1]
        child = name[1:] if name.startswith("/") else str(path.parent / name)
        return expand(archive, child, options, stack + (filename,))

    source = INCLUDE.sub(include, source)
    return re.sub(r"^\s*#(?:version|extension).*", "", source, flags=re.MULTILINE)


def preprocess(archive, filename, options):
    text = "#define MC_VERSION 12101\n#define IS_IRIS\n" + expand(archive, filename, options)
    if re.search(r"^\s*#\s*(?:include|import|embed)", text, re.MULTILINE):
        raise ValueError("Unresolved shader include in " + filename)
    return subprocess.run(["clang", "-E", "-P", "-nostdinc", "-x", "c", "-"],
                          input=text, text=True, stdout=subprocess.PIPE, check=True).stdout


def adapt(source, kind, program, locations):
    def varying(match):
        direction = "out" if kind == "vert" else "in"
        lines = []
        for name in match[2].split(","):
            name = name.strip()
            lines.append(f"layout(location={locations[name]}) {direction} {match[1]} {name};")
        return "\n".join(lines)

    def attribute(match):
        index = ATTRIBUTES.index(match[2])
        return f"layout(location={index}) in {match[1]} {match[2]};"

    source = VARYING.sub(varying, source)
    source = re.sub(r"\battribute\s+(\w+)\s+(\w+);", attribute, source)
    source = re.sub(r"\btexture\b(?!\s*\()", "terrainAtlas", source)
    for name, replacement in GL_COMPATIBILITY.items():
        source = re.sub(r"\b" + name + r"\b", replacement, source)
    source = re.sub(r"gl_TextureMatrix\s*\[\s*[01]\s*\]", "mat4(1.0)", source)
    source = source.replace("ftransform()", "(uProjection * uModel * mcPosition)")
    preamble = ["#version 450"]
    for parameter in sorted(set(re.findall(r"\blive_[A-Z_]+\b", source))):
        preamble.append(f"uniform float {parameter};")
    # Keep the terrain, specular tangent, glare and fitted shadow map on
    # the same sun path when the user changes the angle in the inspector.
    if "sunRotationData" in source:
        source, count = re.subn(r"\bconst vec2 sunRotationData\s*=\s*[^;]+;", "", source)
        if not count:
            raise ValueError("Missing BSL sun rotation expression")
        preamble.append("uniform vec2 sunRotationData;")
    if program == "composite5" and kind == "frag" and "void Bloom(" in source:
        preamble.append("uniform float previewBloom;")
        source, count = re.subn(r"color = mix\(color, blur, ([^;]+)\);",
                                r"color = mix(color, blur, (\1) * previewBloom);", source)
        if count != 1:
            raise ValueError("Missing BSL bloom weight")
    if "compatShadow" in source:
        preamble += ["#define compatShadowLod(s,p,l) vec4(textureLod(s,p,l))",
                     "#define compatShadow(s,p) vec4(texture(s,p))"]
    if kind == "vert":
        if program in ("gbuffers_terrain", "shadow"):
            preamble.append("layout(location=9) in vec4 instanceCell;")
            local = "mcPosition.xyz"
            if program == "gbuffers_terrain":
                # Negative w marks a camera-facing editor sprite.
                billboard = "mat3(gbufferModelViewInverse) * (mcPosition.xyz - vec3(0.5)) + vec3(0.5)"
                local = f"(instanceCell.w < 0.0 ? {billboard} : mcPosition.xyz)"
            source = re.sub(r"\bmcPosition\b", f"vec4(instanceCell.xyz + {local}, 1.0)", source)
        if program == "gbuffers_terrain":
            preamble.append(FACE_LIGHTING)
            source = re.sub(r"\bmcLM\b", "instanceLightmap(mcNormal)", source)
        for index, value_type in enumerate(["vec4", "vec3", "vec4", "vec4", "vec4"]):
            name = ATTRIBUTES[index]
            if name in source:
                preamble.append(f"layout(location={index}) in {value_type} {name};")
        for name, value_type in [("uModel", "mat4"), ("uProjection", "mat4"), ("uNormal", "mat3")]:
            if name in source:
                preamble.append(f"uniform {value_type} {name};")
    else:
        if program in ("gbuffers_terrain", "shadow"):
            source = source.replace("void main()", "void packMain()")
            source += "\nvoid main() {\n    packMain();\n    if (gl_FragData[0].a < 0.1) discard;\n"
            if program == "gbuffers_terrain":
                preamble.append("uniform float previewExposure;")
                # The opaque preview passes terrain directly into bloom and tone.
                # Undo the ALPHA_BLEND=0 encoding normally decoded by deferred1.
                if re.search(r"albedo\.rgb\s*=\s*sqrt\(max\(albedo\.rgb", source):
                    source += "    gl_FragData[0].rgb *= gl_FragData[0].rgb;\n"
                source += "    gl_FragData[0].rgb *= previewExposure;\n"
            source += "}\n"
        source = source.replace("gl_FragColor", "gl_FragData[0]")
        for index in sorted(set(re.findall(r"gl_FragData\[(\d+)\]", source))):
            preamble.append(f"layout(location={index}) out vec4 target{index};")
            source = source.replace(f"gl_FragData[{index}]", f"target{index}")
    return "\n".join(preamble + [source])


def translate(work, destination, key, source, glslang, cross, environment):
    glsl = work / key
    spirv = work / (key + ".spv")
    metal = destination / (key + ".metal")
    glsl.write_text(source)
    subprocess.run([glslang, "-V", "-R", "--set-default-uniform-block", "EngineUniforms", "0", "0",
                    "--auto-map-locations", "--auto-map-bindings", "-Os", "-o", spirv, glsl],
                   env=environment, check=True)
    args = [cross, spirv, "--msl", "--msl-version", "20400", "--output", metal]
    if key.endswith(".vert"):
        args.append("--fixup-clipspace")
        if key != "finalDisplay.vert":
            args.append("--flip-vert-y")
    subprocess.run(args, check=True)
    reflection = json.loads(subprocess.check_output([cross, spirv, "--reflect"]))
    info = {"offsets": {}, "size": 0, "textures": {}}
    if reflection.get("ubos"):
        block, = reflection["ubos"]
        info["size"] = (block["block_size"] + 15) // 16 * 16
        members = reflection["types"][block["type"]]["members"]
        info["offsets"] = {field["name"]: field["offset"] for field in members}
    msl = metal.read_text()
    for name, index in re.findall(r"\b(\w+) \[\[texture\((\d+)\)\]\]", msl):
        if f"{name}Smplr [[sampler({index})]]" not in msl:
            raise ValueError("Texture and sampler slots diverge for " + name)
        info["textures"][name] = int(index)
    return info


def tool_paths(tools):
    env = os.environ.copy()
    if tools:
        glslang = next(tools.glob("glslang/*/bin/glslang"))
        cross = next(tools.glob("spirv-cross/*/bin/spirv-cross"))
        libs = [glslang.parent.parent / "lib", next(tools.glob("spirv-tools/*/lib"))]
        env["DYLD_LIBRARY_PATH"] = os.pathsep.join(map(str, libs))
    else:
        glslang = shutil.which("glslang") or shutil.which("glslangValidator")
        cross = shutil.which("spirv-cross")
        if not glslang or not cross:
            raise SystemExit("Install glslang and spirv-cross or supply their Homebrew tree with --tools.")
    return glslang, cross, env


def build(pack, output, tools):
    commands = tool_paths(tools)
    sidecar = Path(str(pack) + ".txt")
    preset = sidecar.read_bytes() if sidecar.exists() else b""
    settings = dict(re.findall(r"^(\w+)=(true|false|[-+.\d]+)\s*$", preset.decode(), re.MULTILINE))
    manifest = {"packName": pack.name, "packSHA256": sha256(pack.read_bytes()).hexdigest(),
                "optionsSHA256": sha256(preset).hexdigest(), "stages": {}}
    output.parent.mkdir(parents=True, exist_ok=True)
    with ZipFile(pack) as archive, tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        work = Path(tmp)
        dest = work / "assets"
        dest.mkdir()
        (dest / "noise.png").write_bytes(archive.read("shaders/tex/noise.png"))
        configured = apply_settings(archive.read("shaders/lib/settings.glsl").decode("utf-8-sig"), settings)
        values = dict(re.findall(r"^[ \t]*#define\s+(\w+)[ \t]+([-+.\d]+)", configured, re.MULTILINE))
        for name, program in PROGRAMS.items():
            options = dict(settings, SHADOW="true" if name in ("shadow", "terrainShadow") else "false")
            vertex = preprocess(archive, f"world0/{program}.vsh", options)
            controls = LIGHT_CONTROLS if program == "gbuffers_terrain" else TONE_CONTROLS if name == "tone" else set()
            options.update({control: "live_" + control for control in controls})
            fragment = preprocess(archive, f"world0/{program}.fsh", options)
            if name == "terrain":
                for key in ("shadowMapResolution", "sunPathRotation"):
                    match = re.search(r"const \w+ " + key + r"\s*=\s*([-+.\d]+);", vertex)
                    if not match:
                        raise ValueError("Missing BSL constant " + key)
                    manifest[key] = int(match[1]) if key == "shadowMapResolution" else float(match[1])
            fields = [item.strip() for _, group in VARYING.findall(vertex) for item in group.split(",")]
            locations = {field: index for index, field in enumerate(sorted(set(fields)))}
            for kind, text in [("vert", vertex), ("frag", fragment)]:
                source = adapt(text, kind, program, locations)
                key = name + "." + kind
                manifest["stages"][key] = translate(work, dest, key, source, *commands)
                if controls and kind == "frag":
                    stage = manifest["stages"][key]
                    stage["controls"] = {control: float(values[control]) for control in sorted(controls)
                                         if "live_" + control in stage["offsets"]}
                if name == "final":
                    key = "finalDisplay." + kind
                    if kind == "frag":
                        source = source.replace("void main()", "void packMain()")
                        source += """
uniform sampler2D previewDepth;
uniform sampler2D tone;
uniform vec4 previewCanvas;
uniform vec4 previewGrade;
uniform vec4 previewChannels;
uniform vec4 previewLevels;
uniform vec4 previewDepthModel;
uniform vec4 previewMist;
void main() {
    packMain();
    target0.a = 1.0;
    bool levels = any(notEqual(previewLevels.xyz, vec3(0.0, 1.0, 1.0)));
    bool adjust = levels || any(notEqual(previewGrade, vec4(1.0, 1.0, 0.0, 0.0))) ||
                  any(notEqual(previewChannels.rgb, vec3(1.0)));
    // Reconstruct silhouette coverage at the last composition step.
    vec2 texel = 1.0 / vec2(textureSize(previewDepth, 0));
    vec2 uv = (floor(texCoord / texel) + 0.5) * texel;
    vec2 x = vec2(texel.x, 0.0), y = vec2(0.0, texel.y);
    float depth = textureLod(previewDepth, uv, 0.0).r;
    float bg = step(1.0, depth);
    vec4 depths = vec4(textureLod(previewDepth, uv-x, 0.0).r, textureLod(previewDepth, uv+x, 0.0).r,
                       textureLod(previewDepth, uv-y, 0.0).r, textureLod(previewDepth, uv+y, 0.0).r);
    vec4 mask = step(vec4(1.0), depths);
    vec4 edges = abs(mask - bg);
    float coverage = 1.0;
    vec3 c = target0.rgb;
    if (any(greaterThan(edges, vec4(0.0)))) {
        vec4 diagonals = step(vec4(1.0), vec4(
            textureLod(previewDepth, uv-x-y, 0.0).r, textureLod(previewDepth, uv+x-y, 0.0).r,
            textureLod(previewDepth, uv-x+y, 0.0).r, textureLod(previewDepth, uv+x+y, 0.0).r));
        float contacts = dot(edges, vec4(1.0));
        float corners = dot(abs(diagonals-bg),vec4(1.0));
        float transfer = 0.018;
        if (contacts == 1.0 && corners == 2.0) {
            // Reconstruct shallow slopes from the length of the stair step on
            // either side. Fully straight runs have no subpixel displacement.
            vec2 normal = x*(edges.y-edges.x) + y*(edges.w-edges.z);
            vec2 along = normal.yx;
            float inside = 5.0, outside = 5.0;
            for (int i=4; i>=2; --i) {
                vec2 d = along * float(i);
                vec4 line = step(vec4(1.0), vec4(
                    textureLod(previewDepth,uv+d,0.0).r, textureLod(previewDepth,uv-d,0.0).r,
                    textureLod(previewDepth,uv+normal+d,0.0).r, textureLod(previewDepth,uv+normal-d,0.0).r));
                if (any(notEqual(line.xy,vec2(bg)))) inside = float(i);
                if (any(equal(line.zw,vec2(bg)))) outside = float(i);
            }
            transfer = max(transfer,0.5*(outside-inside)/(outside+inside-1.0));
        } else if (contacts == 2.0) {
            transfer = corners == 1.0 ? 0.17 : (corners == 2.0 ? 0.31 : 0.19);
        } else if (contacts > 2.0) {
            transfer = 0.36;
        }
        vec4 weights = edges * (transfer/contacts);
        if (bg > 0.0) {
            coverage = transfer;
            depth = min(min(depths.x,depths.y),min(depths.z,depths.w));
            c = (textureLod(tone,uv-x,0.0).rgb * weights.x + textureLod(tone,uv+x,0.0).rgb * weights.y
               + textureLod(tone,uv-y,0.0).rgb * weights.z + textureLod(tone,uv+y,0.0).rgb * weights.w) / coverage;
        } else {
            coverage = 1.0 - transfer;
            c = textureLod(tone,uv,0.0).rgb;
        }
    } else if (bg > 0.0) {
        target0 = previewCanvas.a < 0.0 ? vec4(0.0) : vec4(previewCanvas.rgb,1.0);
        return;
    } else if (!adjust) return;
    if (previewMist.a > 0.0) {
        // Invert the projection at this sample for both camera types.
        vec4 p = previewDepthModel;
        float z = 2.0 * depth - 1.0;
        float distance = abs(p.y - z * p.w) / max(1e-7, abs(z * p.z - p.x));
        float haze = 1.0 - exp(-distance * previewMist.a);
        c = mix(c, previewMist.rgb, min(haze, 0.64));
    }
    c *= 1.0 + vec3(0.15, 0.012, -0.17) * previewGrade.z;
    c = (c - 0.5) * previewGrade.x + 0.5;
    vec3 grey = vec3(dot(c, vec3(0.2126, 0.7152, 0.0722)));
    target0.rgb = mix(grey, c, previewGrade.y) * previewChannels.rgb;
    if (levels) {
        vec3 normalized = (target0.rgb - previewLevels.x) / max(0.001, previewLevels.y - previewLevels.x);
        target0.rgb = pow(clamp(normalized, 0.0, 1.0), vec3(previewLevels.z));
    }
    vec3 surface = clamp(target0.rgb, 0.0, 1.0);
    target0 = previewCanvas.a < 0.0 ? vec4(surface * coverage, coverage)
                                   : vec4(mix(previewCanvas.rgb, surface, coverage), 1.0);
}
"""
                    manifest["stages"][key] = translate(work, dest, key, source, *commands)
        (dest / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
        output.mkdir(exist_ok=True)
        for asset in dest.iterdir():
            asset.replace(output / asset.name)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("pack", type=Path, help="Path to BSL_v10.1.8.zip")
    parser.add_argument("--tools", type=Path)
    parser.add_argument("--output", type=Path, default=ROOT / "generated")
    args = parser.parse_args()
    build(args.pack, args.output.resolve(), args.tools.resolve() if args.tools else None)
