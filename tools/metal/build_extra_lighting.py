#!/usr/bin/env python3
"""Build local Metal lighting approximations from five verified shader archives.

The editor supplies geometry, shadows and block/sky light. These profiles use
the packs' own default palettes and grading parameters with a fixed clear sky,
estimated ambient response and exposure. They do not emulate Iris, weather,
atmospheric scattering, temporal processing, automatic exposure or material maps.
"""
import argparse
import hashlib
import json
import math
import re
from pathlib import Path
from zipfile import ZipFile

OUTPUT = Path(__file__).resolve().parent / 'generated'
NUMBER = r'[+-]?(?:\d+(?:\.\d*)?|\.\d+)'


def source(archive, *names):
    content = '\n'.join(archive.read('shaders/' + name).decode('utf-8', 'replace') for name in names)
    return re.sub(r'//[^\n]*|/\*[\s\S]*?\*/', '', content)


def match(text, pattern):
    m = re.search(pattern, text, re.S)
    if not m:
        raise ValueError(f'Missing pack parameter matching {pattern}')
    return m.group(1)


def vec(values):
    r, g, b = values
    return f'float3({r:.9f}, {g:.9f}, {b:.9f})'


def palette(colors):
    r, d, e, n = colors
    return f'extraPalette(times, {r}, {d}, {e}, {n})'


class Params(dict):
    def __init__(self, archive, *paths):
        text = source(archive, *paths)
        super().__init__((k, float(v)) for k, v in re.findall(
            rf'(?m)^\s*#define\s+(\w+)\s+({NUMBER})(?=\s|$)', text))
        self.tilt = float(match(text, rf'\bsunPathRotation\s*=\s*({NUMBER})\s*;'))

    def rgb(self, prefix, factor=1.0, channels='RGB'):
        return vec(self[prefix + c] * factor for c in channels)


def warm_lamp(kelvin):
    # Blackbody approximation for the lamp's warm-white temperature range.
    t = kelvin / 100.0
    if not 19.0 < t <= 66.0:
        raise ValueError('Unexpected lamp color temperature')
    return vec(max(0, min(1, x / 255)) ** 2.2 for x in
               [255, 99.4708 * math.log(t) - 161.1196, 138.5177 * math.log(t - 10) - 305.0448])


def bsl_family(archive, astra):
    if astra:
        p = Params(archive, 'settings/globalSettings.glsl', 'settings/color/lightColorSettings.glsl',
                   'settings/color/blocklightColorSettings.glsl', 'settings/color/colorGradingSettings.glsl')
        block = warm_lamp(p['BLOCKLIGHT_TEMP'])
    else:
        p = Params(archive, 'lib/settings.glsl')
        block = p.rgb('BLOCKLIGHT_', p['BLOCKLIGHT_INTENSITY'] / 255)

    def color(ambient, when):
        prefix = ('AMBIENT_' if ambient else 'LIGHT_') + when
        special = not astra and when in 'DN'
        if special and ambient:
            prefix = 'AMBIENT_' + ('DAY' if when == 'D' else 'NIGHT')
        scale = p[prefix + 'I'] / 255
        if when == 'N':
            # AstraLex's night multiplier at default screen brightness.
            scale *= (p['NIGHT_BRIGHTNESS'] * (0.8 * 0.495 if ambient else 0.8625 * 0.4)
                      if astra else 0.3)
        elif ambient and astra:
            scale *= 1.1
        if special and not ambient:
            return p.rgb('LIGHT_DAY_' if when == 'D' else 'LIGHT_NIGHT_', scale, ('RED', 'GREEN', 'BLUE'))
        return p.rgb(prefix, scale)

    light = palette(color(False, k) for k in 'MDEN')
    ambient = palette(color(True, k) for k in 'MDEN')
    shader = f"""
        float3 lit = {light};
        float3 fill = {ambient};
        float3 lamp = {block};
"""
    if astra:
        shader += f"""
        float3 directional = pow(lit * lit, float3(1.0 + 0.5 * day));
        directional *= mix({p['LIGHT_GROUND_DAY']}, 3.0 * {p['LIGHT_MULT_NIGHT']}, night);
        float3 ambient = fill * fill * mix({p['AMBIENT_GROUND_DAY']}, 3.0 * {p['AMBIENT_MULT_NIGHT']}, night);
        float lampLevel = 4.5 * pow(blockLight, 10.0) + 0.925 * blockLight * (1.0 + {p['LIGHT_CONCENTRATION']}) * 0.5;
        // Estimate the brightness history from diurnal and local illumination.
        float3 flux = sky * mix(ambient, directional, direct)
                    + lamp * {p['BLOCKLIGHT_LUMA']} * pow(lampLevel, {2*p['LIGHT_POWER']});
        float history = max((0.08 + 0.4 * direct) * (1.0 - night) * sky, 0.012 + 0.14 * lampLevel);
        float3 x = linearRGB * (flux + 0.022) * exposure / (0.125 + 2.0 * history);
        x = mix(x, pow(x, float3({p['BLACK_CURVE']})), 0.5);
        x = mix(x, float3(1.0), {p['WHITE_CURVE']});
        float3 film = exp(-1.0 / (3.22 * x + 0.05));
        float3 contrast = mix(float3({p['TONEMAP_UPPER_CURVE']}), float3({p['TONEMAP_LOWER_CURVE']}), sqrt(film));
        float3 outRGB = pow(film, contrast / {p['GAMMA']}) * exp2({p['EXPOSURE']});
"""
    else:
        shader += f"""
        float3 flux = sky * (fill*fill + direct * lit*lit) + torch * lamp*lamp;
        float3 x = linearRGB * (flux + 0.002) * exposure;
        x *= exp2(2.0 + {p['EXPOSURE']});
        float3 film = x * pow(1.0 + pow(x, float3({p['TONEMAP_WHITE_CURVE']})), float3(-1.0 / {p['TONEMAP_WHITE_CURVE']}));
        float3 contrast = mix(float3({p['TONEMAP_UPPER_CURVE']}), float3({p['TONEMAP_LOWER_CURVE']}), sqrt(film));
        float3 outRGB = pow(film, contrast / 2.2);
"""
    shader += f"        return extraSaturation(outRGB, {p['SATURATION']});"
    return p.tilt, shader


def miniature(archive):
    p = Params(archive, 'shader.h')
    return p.tilt, f"""
        float height = altitude * 100.0;
        float3 sun = normalize(float3(1.0 + clamp(4.929 - 0.2 * height, 0.12, 1.0), 1.06, 1.0));
        float3 hue = mix({p.rgb('MOON_')}, sun, smoothstep(-0.1, 0.1, altitude));
        float strength = saturate(2.5 * diffuse) * visibility * saturate(0.1 * abs(height) - 0.4453)
                       * saturate((skyLight - 0.3137) / (0.6235 - 0.3137));
        float3 shade = (1.0 - {p['SHADOW_DARKNESS']}) + float3(0.0, 0.3333, 1.0) * {p['SHADOW_BLUENESS']};
        float luminance = dot(albedo, float3(0.2126, 0.7152, 0.0722));
        float gain = max(0.0, {p['LIGHT_BRIGHTNESS']} - 0.5 * luminance*luminance*luminance);
        // Reconstruct the clear sky lightmap at fixed screen brightness.
        float3 light = (0.04 + skyLight / (4.0 - 3.0 * skyLight) * (0.90 - 0.64 * times.w))
                     * mix(shade, float3(1.0), strength) * (0.75 + gain * strength * hue);
        float level = saturate((255.0 * blockLight - 8.0) / 223.0);
        level = mix(level * level, smoothstep(0.0, 1.0, level), 0.5);
        float3 torchHue = mix({p.rgb('TORCH_OUTER_')}, {p.rgb('TORCH_MIDDLE_')}, level);
        torchHue = mix(torchHue, {p.rgb('TORCH_INNER_')}, pow(level, 8.0));
        light += torchHue * level * saturate(1.0 - dot(light, float3(0.2126,0.7152,0.0722)));
        return saturate(albedo * light * sqrt(exposure));"""


def nostalgia(archive):
    p = Params(archive, 'settings.glsl', 'lib/util/const.glsl')
    text = source(archive, 'lib/atmos/colorsDefault.glsl')
    vector = rf'vec3\(([\d.,\s]+)\)\s*\*\s*({NUMBER})'

    def tint(s, scale, name=''):
        values = [float(x) for x in s.split(',')]
        return vec(v * float(scale) * (p[f'{name}{ch}Mult'] if name else 1)
                   for v, ch in zip(values, ['Red', 'Green', 'Blue']))

    def cycle(index):
        body, scale = re.search(rf'lightColor\[{index}\]\s*=\s*daytimeColor\((.*?)\)\s*\*\s*({NUMBER});',
                                text, re.S).groups()
        colors = [tint(rgb, float(a) * float(scale), 'sunlight' if index == 0 else '')
                  for rgb, a in re.findall(vector, body)]
        return palette(colors)

    moon = tint(*re.search(r'lightColor\[1\]\s*=\s*' + vector, text).groups(), 'moonlight')
    lamp = warm_lamp(p['blocklightBaseTemp'])
    return p.tilt, f"""
        float3 sunlight = {cycle(0)} * {p['sunlightIllum']};
        float3 ambient = {cycle(2)};
        float3 moon = {moon} * {p['moonlightIllum']};
        float3 directional = mix(sunlight, moon, times.w);
        float3 lamp = {lamp} * {p['blocklightIllum']};
        // Fixed exposure estimate and a compact filmic fit in lieu of the AP1 grading pass.
        float3 flux = sky * (ambient + direct * directional / 3.141593) + torch * lamp * 4.0;
        float3 x = linearRGB * (flux + 0.006) * exposure * {p['exposureBias']} * (0.23 + 1.2 * times.w);
        float3 tone = (x * (2.51 * x + 0.03)) / (x * (2.43 * x + 0.59) + 0.14);
        return pow(saturate(tone), float3(1.0 / 2.2));"""


def hysteria(archive):
    p = Params(archive, 'settings.glsl')
    light = source(archive, 'include/light/colors/light_color.glsl')
    block = source(archive, 'include/light/colors/blocklight_color.glsl')
    grade = source(archive, 'program/post/grade.glsl').split('vec3 tonemap_lottes(')[1].split('}')[0]
    sun_scale = float(match(light, rf'({NUMBER})\s*\*\s*SUN_I\b')) * p['SUN_I']
    moon_scale = float(match(light, rf'({NUMBER})\s*\*\s*MOON_I\b')) * p['MOON_I']
    block_scale = float(match(block, rf'blocklight_scale\s*=\s*({NUMBER})')) * p['BLOCKLIGHT_I']
    # Solve the Lottes curve for the archive's midpoint and white point.
    a, d, white, mid, target = [float(match(grade, rf'\b{k}\s*=\s*vec3\(({NUMBER})\)'))
                                for k in ('a', 'd', 'hdr_max', 'mid_in', 'mid_out')]
    b = (white**a - mid**a / target) / (white**(a*d) - mid**(a*d))
    c = white**a - b * white**(a*d)
    colors = palette([p.rgb('SUN_M'), p.rgb('SUN_N'), p.rgb('SUN_E'), 'float3(0.0)'])
    return p.tilt, f"""
        float3 sun = {colors} * {sun_scale};
        float3 moon = {p.rgb('MOON_', moon_scale)};
        float3 lamp = pow({p.rgb('BLOCKLIGHT_')}, float3(2.2)) * {block_scale};
        float3 fill = mix(float3(0.52,0.65,0.83), float3(0.045,0.042,0.060), times.w);
        float3 flux = sky * (fill * {p['SKYLIGHT_I']} + direct * (sun + times.w * moon)) + lamp * torch;
        float3 x = linearRGB * (flux + 0.004) * exposure * exp2({p['MANUAL_EXPOSURE_VALUE']}) * 0.32;
        float3 tone = pow(x, float3({a})) / (pow(x, float3({a*d})) * {b} + {c});
        return extraSaturation(pow(saturate(tone), float3(1.0 / 2.2)), {p['GRADE_SATURATION']});"""


HEADER = """#include <metal_stdlib>
using namespace metal;
// Local clear-sky approximations. Real-time geometry, shadows and light levels come from the editor.
inline float3 extraPalette(float4 weights, float3 dawn, float3 day, float3 dusk, float3 night) {
    return dawn * weights.x + day * weights.y + dusk * weights.z + night * weights.w;
}
inline float3 extraSaturation(float3 color, float amount) {
    return saturate(mix(float3(dot(color, float3(0.2126,0.7152,0.0722))), color, amount));
}
inline float3 extraLighting(int style, float3 albedo, float diffuse, float shadow, float blockLight,
                            float skyLight, float timeAngle, float exposure) {
    float altitude = sin(timeAngle * 6.28318531);
    float day = smoothstep(0.0, 0.55, altitude);
    float night = smoothstep(0.0, 0.30, -altitude);
    float horizon = 1.0 - day - night;
    bool rising = cos(timeAngle * 6.28318531) > 0.0;
    float4 times = float4(rising ? horizon : 0.0, day, rising ? 0.0 : horizon, night);
    float3 linearRGB = pow(saturate(albedo), float3(2.2));
    float visibility = shadow < 0.0 ? 1.0 : saturate(shadow);
    float direct = saturate(diffuse) * visibility;
    float sky = skyLight * skyLight;
    float torch = blockLight * blockLight;
    switch (style) {
"""


PACKS = {
    11: ('insanity-shader', '昼夜光色、方块光与白点曲线', lambda z: bsl_family(z, False)),
    12: ('astralex', '昼夜光色、方块光与色调映射', lambda z: bsl_family(z, True)),
    13: ('miniature-shader', '日月光、阴影与三段火光', miniature),
    14: ('nostalgia-shader', '四时段光色与灯光色温', nostalgia),
    15: ('hysteria-shaders', '分时日光、月光与洛特斯曲线', hysteria),
}


def build(root):
    projects = {item['slug']: item for item in json.loads((root / 'projects.json').read_text())['hits']}
    lines, metadata = [HEADER], []
    for index, (slug, detail, extract) in PACKS.items():
        path = root / (slug + '.zip')
        data = path.read_bytes()
        digest = hashlib.sha1(data).hexdigest()
        versions = json.loads((root / (slug + '.json')).read_text())
        version = next((v['version_number'] for v in versions
                        if any(f['hashes']['sha1'] == digest for f in v['files'])), None)
        if not version:
            raise ValueError(f'Unverified archive {slug}')
        with ZipFile(path) as archive:
            tilt, body = extract(archive)
        lines.append(f"    case {index}: {{ // {slug}{body.rstrip()}\n    }}\n")
        metadata.append(dict(id=index, name=projects[slug]['title'], version=version, tilt=tilt,
                             detail=detail, packSHA256=hashlib.sha256(data).hexdigest()))
    lines.append('    default: return albedo;\n    }\n}\n')
    OUTPUT.mkdir(exist_ok=True)
    (OUTPUT / 'ExtraLighting.metal').write_text(''.join(lines))
    (OUTPUT / 'ExtraLighting.json').write_text(json.dumps(metadata, indent=2, ensure_ascii=False) + '\n')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('collection', type=Path, help='directory containing projects.json, <slug>.json and <slug>.zip')
    build(parser.parse_args().collection)
