#!/usr/bin/env python3
"""Build all SOTA multi-layer Apple Icon Composer (.icon + ictool --design-generation 27) icons for Weather Wallpaper."""
import json
import os
import subprocess
import sys

SKILL_AB = os.environ.get('BENTOKIT_APPLE_BENTO_DIR')
if not SKILL_AB:
    sys.exit('error: set BENTOKIT_APPLE_BENTO_DIR to your local bentokit/apple-bento directory')
SYM2SVG = os.path.join(SKILL_AB, 'bin', 'sym2svg')
MAKE_ICON = os.path.join(SKILL_AB, 'tools', 'make_icon.py')

BENTO_DIR = os.path.normpath(os.path.join(os.path.dirname(os.path.abspath(__file__)), '..'))
ICONS_DIR = os.path.join(BENTO_DIR, 'icons')
ASSETS_DIR = os.path.join(BENTO_DIR, 'assets')
TMP_SVG_DIR = os.path.join(ICONS_DIR, '_svg_cache')
os.makedirs(ICONS_DIR, exist_ok=True)
os.makedirs(ASSETS_DIR, exist_ok=True)
os.makedirs(TMP_SVG_DIR, exist_ok=True)


def sym_svg(symbol_name, size=560, weight='semibold', key=None):
    fname = (key or symbol_name).replace('.', '_') + f'_{size}_{weight}.svg'
    out = os.path.join(TMP_SVG_DIR, fname)
    subprocess.run([SYM2SVG, out, symbol_name, str(size), weight], check=True)
    return open(out).read()


def svg_wrap(body):
    return f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024">{body}</svg>'


def build_and_render(name, spec, out_png, width=512):
    spec_path = os.path.join(ICONS_DIR, f'{name}.spec.json')
    bundle_path = os.path.join(ICONS_DIR, f'{name}.icon')
    with open(spec_path, 'w') as f:
        json.dump(spec, f, indent=2)
    subprocess.run([
        sys.executable, MAKE_ICON, 'custom', spec_path,
        '--out', bundle_path,
        '--render', out_png,
        '--width', str(width),
    ], check=True)


def main():
    # 1. Flagship Weather Wallpaper App Icon (faithful Liquid Glass evolution of GenerateIcon.swift)
    # Note: GenerateIcon.swift uses AppKit y-up (0..1024). Convert to SVG y-down (y_svg = 1024 - y_appkit).
    # Sun: center (655, 665) r=107 -> SVG center (655, 359) r=128 (slightly scaled up inside 1024 tile)
    # Cloud: smooth unified multi-lobe cloud silhouette spanning x=190..810, y=420..735 overlapping sun!
    cloud_svg = svg_wrap(
        '<g fill="#FFFFFF">'
        '<circle cx="322" cy="586" r="134"/>'
        '<circle cx="486" cy="508" r="174"/>'
        '<circle cx="678" cy="588" r="132"/>'
        '<rect x="322" y="560" width="356" height="160"/>'
        '</g>'
    )
    sun_svg = svg_wrap('<circle cx="668" cy="336" r="142" fill="#FFFFFF"/>')
    horizon_svg = svg_wrap('<rect x="336" y="794" width="352" height="18" rx="9" fill="#FFFFFF"/>')

    build_and_render('WeatherWallpaper', {
        'bg': ['#0F2862', '#529ED8'],
        'bg_dark': 'system-dark',
        'groups': [
            {
                'name': 'FrontCloudGlass',
                'svg': cloud_svg,
                'fill': ['#FFFFFFFA', '#D6EAFFE8'],
                'fill_dark': ['#E0F2FEFA', '#93C5FDE0'],
                'glass': True,
                'translucency': 0.39,
                'refractivity': 0.62,
                'depth': 0.34,
                'shadow': 0.50,
                'specular': True,
            },
            {
                'name': 'WarmSunBack',
                'svg': sun_svg,
                'fill': ['#FFF3C4FF', '#FFBA49FF'],
                'fill_dark': ['#FDE68AFF', '#F59E0BFF'],
                'glass': True,
                'translucency': 0.16,
                'refractivity': 0.48,
                'depth': 0.26,
                'shadow': 0.35,
                'specular': True,
            },
            {
                'name': 'HorizonRule',
                'svg': horizon_svg,
                'fill': ['#D8ECFF99', '#B8DCFF77'],
                'glass': False,
                'shadow': 0.15,
            },
        ],
    }, os.path.join(ASSETS_DIR, 'app-icon.png'), width=512)

    # 2. Topocentric NASA Moon Icon (for dark pulse_rings tile l4 + carousel p3-square)
    # Sculpted overlapping lunar sphere + glowing refracting sunlit crescent limb + subtle craters
    lunar_crescent_svg = svg_wrap(
        '<path fill="#FFFFFF" d="M 520 204 '
        'A 308 308 0 1 0 520 820 '
        'A 212 308 0 1 1 520 204 Z"/>'
    )
    lunar_sphere_svg = svg_wrap('<circle cx="520" cy="512" r="302" fill="#FFFFFF"/>')
    lunar_craters_svg = svg_wrap(
        '<circle cx="624" cy="436" r="46" fill="#FFFFFF"/>'
        '<circle cx="556" cy="576" r="30" fill="#FFFFFF"/>'
        '<circle cx="688" cy="548" r="22" fill="#FFFFFF"/>'
    )
    star_dots_svg = svg_wrap(
        '<circle cx="786" cy="256" r="18" fill="#FFFFFF"/>'
        '<circle cx="834" cy="330" r="10" fill="#FFFFFF"/>'
    )
    build_and_render('LunarMoon', {
        'bg': ['#1C2752', '#0B1024'],
        'bg_dark': 'system-dark',
        'groups': [
            {
                'name': 'SunlitCrescentGlass',
                'svg': lunar_crescent_svg,
                'fill': ['#FFFFFFFA', '#DBEAFEEB'],
                'fill_dark': ['#F1F5F9FA', '#94A3B8EB'],
                'glass': True,
                'translucency': 0.40,
                'refractivity': 0.62,
                'depth': 0.33,
                'shadow': 0.46,
                'specular': True,
            },
            {
                'name': 'LunarCraters',
                'svg': lunar_craters_svg,
                'fill': ['#47556999', '#33415599'],
                'glass': False,
                'shadow': 0.10,
            },
            {
                'name': 'LunarSphereBack',
                'svg': lunar_sphere_svg,
                'fill': ['#94A3B8F2', '#475569F2'],
                'fill_dark': ['#64748BF2', '#334155F2'],
                'glass': True,
                'translucency': 0.18,
                'refractivity': 0.46,
                'depth': 0.26,
                'shadow': 0.40,
                'specular': True,
            },
            {
                'name': 'StarMarkers',
                'svg': star_dots_svg,
                'fill': ['#E0F2FEFF', '#93C5FDFF'],
                'glass': False,
                'shadow': 0.12,
            },
        ],
    }, os.path.join(ASSETS_DIR, 'icon-lunar-moon.png'), width=512)

    # 3. Adaptive 30 & 15 fps Energy Saver Icon (for radial_ticks tile r3 + carousel p1-small)
    leaf_svg = sym_svg('leaf.fill', size=470, weight='semibold')
    gauge_ring_svg = svg_wrap(
        '<path fill="#FFFFFF" d="'
        'M 256 692 A 316 316 0 1 1 768 692 '
        'A 34 34 0 1 1 712 652 '
        'A 248 248 0 1 0 312 652 '
        'A 34 34 0 1 1 256 692 Z"/>'
    )
    dial_tick_svg = svg_wrap('<circle cx="512" cy="774" r="24" fill="#FFFFFF"/>')
    build_and_render('AdaptiveEnergy', {
        'bg': ['#34D399', '#059669'],
        'bg_dark': 'system-dark',
        'groups': [
            {
                'name': 'FrontLeafGlass',
                'svg': leaf_svg,
                'fill': ['#FFFFFFFA', '#D1FAE5EB'],
                'glass': True,
                'translucency': 0.40,
                'refractivity': 0.60,
                'depth': 0.33,
                'shadow': 0.48,
                'specular': True,
                'offset': [28, 36],
            },
            {
                'name': 'CadenceArcBack',
                'svg': gauge_ring_svg,
                'fill': ['#A7F3D0F2', '#047857F2'],
                'glass': True,
                'translucency': 0.18,
                'refractivity': 0.48,
                'depth': 0.25,
                'shadow': 0.36,
                'specular': True,
                'offset': [-18, -12],
            },
            {
                'name': 'DialIndex',
                'svg': dial_tick_svg,
                'fill': ['#FFFFFFE0', '#ECFDF5CC'],
                'glass': False,
                'shadow': 0.15,
            },
        ],
    }, os.path.join(ASSETS_DIR, 'icon-energy-fps.png'), width=512)

    # 4. Six bespoke multi-layer Liquid Glass Metal Atmosphere Engine icons (for c3 icon-row)
    # 4a. Solar Optics (Sun + Refraction Halo)
    sun_glyph = sym_svg('sun.max.fill', size=540, weight='semibold')
    halo_ring = svg_wrap(
        '<path fill="#FFFFFF" fill-rule="evenodd" d="'
        'M 512 204 A 308 308 0 1 0 512 820 A 308 308 0 1 0 512 204 Z '
        'M 512 292 A 220 220 0 1 1 512 732 A 220 220 0 1 1 512 292 Z"/>'
    )
    build_and_render('FeatSunOptics', {
        'bg': ['#FBBF24', '#EA580C'],
        'groups': [
            {
                'name': 'SunGlassFront',
                'svg': sun_glyph,
                'fill': ['#FFFFFFFA', '#FEF3C7EB'],
                'glass': True,
                'translucency': 0.38,
                'refractivity': 0.60,
                'depth': 0.32,
                'shadow': 0.46,
                'offset': [-22, -16],
            },
            {
                'name': 'OpticalHaloBack',
                'svg': halo_ring,
                'fill': ['#FDE68AE8', '#F97316E8'],
                'glass': True,
                'translucency': 0.20,
                'refractivity': 0.50,
                'depth': 0.26,
                'shadow': 0.30,
                'offset': [38, 34],
            },
        ],
    }, os.path.join(ASSETS_DIR, 'row-01-sun.png'), width=512)

    # 4b. Volumetric Clouds (Foreground Cumulus overlapping Tower Cloud Back)
    cloud_front = sym_svg('cloud.fill', size=540, weight='semibold', key='cloud_front')
    tower_back = svg_wrap(
        '<g fill="#FFFFFF">'
        '<circle cx="584" cy="364" r="146"/>'
        '<circle cx="476" cy="430" r="126"/>'
        '<circle cx="688" cy="462" r="124"/>'
        '<rect x="392" y="420" width="376" height="190" rx="95"/>'
        '</g>'
    )
    build_and_render('FeatVolumetricClouds', {
        'bg': ['#60A5FA', '#1D4ED8'],
        'groups': [
            {
                'name': 'CumulusFrontGlass',
                'svg': cloud_front,
                'fill': ['#FFFFFFFA', '#DBEAFEEB'],
                'glass': True,
                'translucency': 0.40,
                'refractivity': 0.62,
                'depth': 0.34,
                'shadow': 0.48,
                'offset': [-28, 72],
            },
            {
                'name': 'TowerBack',
                'svg': tower_back,
                'fill': ['#BAE6FDF0', '#3B82F6F0'],
                'glass': True,
                'translucency': 0.18,
                'refractivity': 0.46,
                'depth': 0.26,
                'shadow': 0.34,
                'offset': [18, -32],
            },
        ],
    }, os.path.join(ASSETS_DIR, 'row-02-clouds.png'), width=512)

    # 4c. Layered Rain & Lens Beads (Refracting Drops overlapping Rounded Widget Ledge)
    drops_front = sym_svg('drop.halffull', size=440, weight='semibold')
    drop_small = sym_svg('drop.fill', size=260, weight='semibold')
    widget_ledge = svg_wrap('<rect x="196" y="560" width="632" height="236" rx="76" fill="#FFFFFF"/>')
    build_and_render('FeatWidgetRain', {
        'bg': ['#38BDF8', '#0284C7'],
        'groups': [
            {
                'name': 'LensDropGlass',
                'svg': drops_front,
                'fill': ['#FFFFFFFA', '#E0F2FEEB'],
                'glass': True,
                'translucency': 0.42,
                'refractivity': 0.64,
                'depth': 0.35,
                'shadow': 0.48,
                'offset': [-44, -66],
            },
            {
                'name': 'SecondaryDropGlass',
                'svg': drop_small,
                'fill': ['#E0F2FEF5', '#7DD3FCEB'],
                'glass': True,
                'translucency': 0.36,
                'refractivity': 0.58,
                'depth': 0.30,
                'shadow': 0.38,
                'offset': [144, -12],
            },
            {
                'name': 'WidgetLedgeBack',
                'svg': widget_ledge,
                'fill': ['#7DD3FCF0', '#0369A1F0'],
                'glass': True,
                'translucency': 0.18,
                'refractivity': 0.45,
                'depth': 0.25,
                'shadow': 0.34,
            },
        ],
    }, os.path.join(ASSETS_DIR, 'row-03-rain.png'), width=512)

    # 4d. Branching Fractal Lightning (Electric Bolt overlapping Storm Cloud)
    bolt_front = sym_svg('bolt.fill', size=540, weight='semibold')
    storm_cloud = sym_svg('cloud.fill', size=560, weight='semibold', key='storm_cloud')
    build_and_render('FeatLightning', {
        'bg': ['#818CF8', '#4338CA'],
        'groups': [
            {
                'name': 'BoltGlassFront',
                'svg': bolt_front,
                'fill': ['#FFFBEBF8', '#FDE047F0'],
                'glass': True,
                'translucency': 0.36,
                'refractivity': 0.62,
                'depth': 0.34,
                'shadow': 0.50,
                'offset': [26, 62],
            },
            {
                'name': 'StormCloudBack',
                'svg': storm_cloud,
                'fill': ['#C7D2FEF0', '#4F46E5F0'],
                'glass': True,
                'translucency': 0.18,
                'refractivity': 0.48,
                'depth': 0.26,
                'shadow': 0.38,
                'offset': [-16, -90],
            },
        ],
    }, os.path.join(ASSETS_DIR, 'row-04-lightning.png'), width=512)

    # 4e. Winter Snow & Sleet (Solid Cloud Snow overlapping Frosted Prism)
    snow_front = sym_svg('cloud.snow.fill', size=540, weight='semibold')
    frost_hex = svg_wrap(
        '<rect x="252" y="252" width="520" height="520" rx="124" transform="rotate(45 512 512)" fill="#FFFFFF"/>'
    )
    build_and_render('FeatSnow', {
        'bg': ['#7DD3FC', '#0369A1'],
        'groups': [
            {
                'name': 'SnowCloudGlassFront',
                'svg': snow_front,
                'fill': ['#FFFFFFFA', '#E0F2FEEB'],
                'glass': True,
                'translucency': 0.40,
                'refractivity': 0.62,
                'depth': 0.34,
                'shadow': 0.48,
                'offset': [-18, 22],
            },
            {
                'name': 'FrostPrismBack',
                'svg': frost_hex,
                'fill': ['#BAE6FDD8', '#0284C7D8'],
                'glass': True,
                'translucency': 0.18,
                'refractivity': 0.48,
                'depth': 0.26,
                'shadow': 0.30,
                'offset': [40, -28],
            },
        ],
    }, os.path.join(ASSETS_DIR, 'row-05-snow.png'), width=512)

    # 4f. Moonlit Notch Haze (Atmospheric Moon & Soft Capsule Mist overlapping Dark Notch Cap)
    moon_front = sym_svg('moon.fill', size=420, weight='semibold')
    notch_bar = svg_wrap('<rect x="276" y="184" width="472" height="114" rx="40" fill="#FFFFFF"/>')
    haze_capsule = svg_wrap(
        '<g fill="#FFFFFF">'
        '<rect x="196" y="544" width="632" height="148" rx="74"/>'
        '<rect x="292" y="456" width="440" height="132" rx="66"/>'
        '</g>'
    )
    build_and_render('FeatNotchHaze', {
        'bg': ['#4F46E5', '#1E1B4B'],
        'groups': [
            {
                'name': 'MoonGlassFront',
                'svg': moon_front,
                'fill': ['#FFFFFFFA', '#E0E7FFEB'],
                'glass': True,
                'translucency': 0.40,
                'refractivity': 0.60,
                'depth': 0.33,
                'shadow': 0.48,
                'offset': [38, 66],
            },
            {
                'name': 'HazeCapsuleBack',
                'svg': haze_capsule,
                'fill': ['#A5B4FCE0', '#6366F1D8'],
                'glass': True,
                'translucency': 0.22,
                'refractivity': 0.48,
                'depth': 0.26,
                'shadow': 0.30,
                'offset': [-12, 16],
            },
            {
                'name': 'NotchCap',
                'svg': notch_bar,
                'fill': ['#0F172AF5', '#0B1024F5'],
                'glass': False,
                'shadow': 0.25,
            },
        ],
    }, os.path.join(ASSETS_DIR, 'row-06-haze.png'), width=512)


if __name__ == '__main__':
    main()
