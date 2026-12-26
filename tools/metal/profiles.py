"""Extract numeric inputs for the local macOS lighting previews. No ZIP code runs."""
import argparse
from pathlib import Path
from hashlib import sha256
import math
import json
import re
from zipfile import ZipFile

PACKS = {
    1: ('complementary-reimagined', 'Complementary Reimagined', 'r5.10.1', '晴天光色、灯光与日照角度'),
    2: ('complementary-unbound', 'Complementary Unbound', 'r5.10.1', '晴天光色、灯光与倾斜日照'),
    4: ('photon-shader', 'Photon', '1.4', '方块光、太阳角度与 Lottes 色调'),
    5: ('solas-shader', 'Solas', '3.9', '分时段光色与电影色调'),
    6: ('bliss-shader', 'Bliss', '2.1.2', '日月色温、火光与 AgX 色调'),
    8: ('rethinking-voxels', 'Rethinking Voxels', 'r0.1-beta9', '日照和灯光，未模拟体素光追'),
    9: ('mellow', 'Mellow', '3.5.1', '分时段光色与 Uchimura 色调'),
    10: ('super-duper-vanilla', 'Super Duper Vanilla', '1.3.9.h2', '方块光与 Reinhard 色调'),
}

def extract(folder, i):
    slug, title, version, detail = PACKS[i]
    path = folder / (slug + '.zip')
    fields = []
    with ZipFile(path) as archive:
        def read(suffix):
            key, = [n for n in archive.namelist() if n.endswith('shaders/' + suffix)]
            if archive.getinfo(key).file_size > 2_000_000:
                raise ValueError(key)
            fields.append(suffix)
            return archive.read(key).decode('utf-8-sig')
        cfg = read('settings.glsl' if i == 4 else 'lib/common.glsl' if i in (1,2,5,8) else 'lib/settings.glsl')
        values = dict(re.findall(r'(?m)^\s*#define[ \t]+(\w+)[ \t]+([-\w.]+)', cfg))
        def value(name):
            return float(values[name])
        def vector(name, divisor=1):
            return [value(name + k) / divisor for k in 'RGB']
        def lit(prefix):
            return [c * value(prefix+'I') for c in vector(prefix,255)]
        def scalar(src, name):
            return float(re.search(r'\b'+name+r'\s*=\s*(?:vec3\()?\s*(-?[\d.]+)',src)[1])
        def color(src,name):
            return [float(v) for v in re.search(name+r'\s*=[^\n]*?vec3\(([\d., ]+)\)',src)[1].split(',')]
        # Proxy sky terms cover the editor's clear, airless environment.
        noon, morning, evening, night = [1.38,1.27,1.1],[1.6,.82,.45],[1.6,.69,.34],[.085,.124,.2]
        zenith,dusk,skyNight = [.38,.49,.68],[.45,.35,.36],[.038,.063,.12]
        tone, exposure, glow = [1,1,1,1],1,.11
        if i in (1,2,8):
            rgb = read('lib/colors/lightAndAmbientColors.glsl')
            light = read('lib/colors/blocklightColors.glsl')
            tilt = {1:0,4:-40}[int(value('SHADER_STYLE'))]
            intensity = float(re.search(r'noonClearLightColor\s*=\s*vec3\(.*?\)\s*\*\s*([\d.]+)',rgb)[1])
            noon = [k * intensity for k in color(rgb,'noonClearLightColor')]
            morning = evening = [k**2.5 * 5 for k in color(rgb,'sunsetClearLightColor')]
            night = [k * (.6 if i==8 else .54) for k in color(rgb,'nightClearLightColor')]
            skyNight = [k * (1.935 if i==8 else 1.7415) for k in color(rgb,'nightClearAmbientColor')]
            torch = [k/.1775 for k in color(light,'blocklightCol')]
            glow = value('BLOOM_STRENGTH')
            if i==8:
                exposure = value('T_EXPOSURE')
                tone[0] = value('TM_WHITE_CURVE')
            else:
                composite = read('program/composite5.glsl')
                exposure = value('TM_EXPOSURE')
                tone = [value('TM_CONTRAST'), scalar(composite,'d'),scalar(composite,'midIn'),scalar(composite,'midOut')]
        elif i==4:
            tilt = scalar(cfg,'sunPathRotation')
            torch = vector('BLOCKLIGHT_')
            operator = read('include/post_processing/tonemap_operators.glsl').split('vec3 tonemap_lottes(vec3 rgb)')[1]
            tone = [scalar(operator,x) for x in ('a','d','mid_in','mid_out')]
        elif i==5:
            tilt = value('SUN_ANGLE_OVERWORLD')
            noon,morning,evening,night = [lit('LIGHT_'+x) for x in ('D','SR','SS','N')]
            zenith,dusk,skyNight = [lit('AMBIENT_'+x) for x in ('D','SS','N')]
            torch = lit('BLOCKLIGHT_')
            tone = [value('TONEMAP_'+x) for x in ('HIGHLIGHTS','SHADOWS','CONTRAST','WHITE_THRESHOLD')]
            exposure = value('TONEMAP_BRIGHTNESS') * .45
            glow = .16 * value('BLOOM_STRENGTH_OVERWORLD')
        elif i==6:
            tilt = scalar(cfg,'sunPathRotation')
            torch = vector('TORCH_')
            def temperature(key):
                t=value(key)/100
                rgb=[255 if t<=66 else 329.699*(t-60)**-.1332,99.47*math.log(t)-161.12 if t<=66 else 288.122*(t-60)**-.07551,255 if t>=66 else 138.52*math.log(max(1,t-10))-305.04]
                return [max(0,min(1,c/255))**2.2 for c in rgb]
            noon = [1.65*c for c in temperature('Sun_temp')]
            night = [.16*c for c in temperature('Moon_temp')]
            glow = .13*value('BLOOM_STRENGTH')
            exposure = value('EXPOSURE_MULTIPLIER')
        elif i==9:
            tilt = value('SUN_PATH_ROTATION')
            palette = read('lib/light_colors.glsl').split('#if COLOR_SCHEME == 1')[1]
            def colors(prefix):
                return [float(re.search(r'float f_'+prefix+'_'+k+r'\s*=\s*max_const\(([\d.]+)',palette)[1]) for k in ('RED','GREEN','BLUE')]
            noon,morning,evening,torch = [colors(x) for x in ('NOON','SUNRISE','SUNSET','LM')]
            night = [k*.28 for k in colors('MOON')]
            tone[0] = value('VIBRANCE')
            glow = .2*value('BLOOM_STRENGTH')
            exposure = value('EXPOSURE')
        else:
            tilt = scalar(read('lib/lighting/shdSampleVar.glsl'),'sunPathRotation')
            torch = lit('BLOCKLIGHT_')
            tone = [value(k) for k in ('WHITE_POINT','SHOULDER_STRENGTH','SATURATION','CONTRAST')]
            exposure = value('EXPOSURE')
            glow = .08*value('BLOOM_STRENGTH')
        rows = [x+[0] for x in (noon,morning,evening,night,zenith,dusk,skyNight,torch)] + [tone,[exposure,glow,0,0]]
        return dict(id=i,name=title,version=version,detail=detail,tilt=tilt,colors=rows,packSHA256=sha256(path.read_bytes()).hexdigest(),fields=fields)

if __name__=='__main__':
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('packages',type=Path,help='Directory of the listed Modrinth releases named <project-slug>.zip')
    p.add_argument('--out',type=Path,default=Path(__file__).parent/'generated')
    args=p.parse_args()
    profiles=[extract(args.packages,i) for i in PACKS]
    local=json.loads((args.out/'PackLighting.json').read_text())
    for i,key,name,detail in [(7,'makeup','MakeUp Ultra Fast','昼夜混合、灯光与色调曲线'),(21,'sildur',"Sildur’s Enhanced Default",'方块光和原版明暗响应')]:
        spec=local[key]
        profiles.append(dict(id=i,name=name,version=spec['version'],detail=detail,tilt=-30 if i==7 else 0,packSHA256=spec['packSHA256']))
    (args.out/'CoreLighting.json').write_text(json.dumps(profiles,ensure_ascii=False,indent=2,allow_nan=False)+'\n')
