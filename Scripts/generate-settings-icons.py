#!/usr/bin/env python3
"""Generate Apple Icon Composer (.icon) bundles for Weather Wallpaper Settings."""

from __future__ import annotations

import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICONS_DIR = ROOT / "Design" / "SettingsIcons"

TILE_FILL = {
    "linear-gradient": [
        "srgb:0.13500,0.14000,0.16000,1.00000",
        "srgb:0.04000,0.04200,0.05200,1.00000",
    ],
    "orientation": {
        "start": {"x": 0.5, "y": 0.0},
        "stop": {"x": 0.5, "y": 1.0},
    },
}


def hex_to_srgb(hex_color: str, alpha: float = 1.0) -> str:
    h = hex_color.strip().lstrip("#")
    r = int(h[0:2], 16) / 255.0
    g = int(h[2:4], 16) / 255.0
    b = int(h[4:6], 16) / 255.0
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},{alpha:.5f}"


def gradient_fill(top_hex: str, bottom_hex: str) -> dict:
    return {
        "linear-gradient": [hex_to_srgb(top_hex), hex_to_srgb(bottom_hex)],
        "orientation": {
            "start": {"x": 0.5, "y": 0.0},
            "stop": {"x": 0.5, "y": 1.0},
        },
    }


def wrap_svg(defs: str, body: str) -> str:
    defs_block = f"  <defs>\n{defs}\n  </defs>\n" if defs else ""
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">\n'
        f"{defs_block}"
        f"{body}\n"
        "</svg>\n"
    )


def vertical_gradient(grad_id: str, top_hex: str, bottom_hex: str, y1: str = "18%", y2: str = "84%") -> str:
    return (
        f'    <linearGradient id="{grad_id}" x1="0%" y1="{y1}" x2="0%" y2="{y2}">\n'
        f'      <stop offset="0%" stop-color="{top_hex}"/>\n'
        f'      <stop offset="100%" stop-color="{bottom_hex}"/>\n'
        f"    </linearGradient>"
    )


def general_gear_svg() -> str:
    cx, cy = 512.0, 512.0
    teeth = 16
    r_outer = 326.0
    r_root = 264.0
    r_inner = 198.0
    r_hub = 96.0
    r_hole = 44.0

    pts = []
    step = 2.0 * math.pi / teeth
    for i in range(teeth):
        a0 = i * step - math.pi / 2.0
        for ang, rad in (
            (a0 - step * 0.28, r_root),
            (a0 - step * 0.16, r_outer),
            (a0 + step * 0.16, r_outer),
            (a0 + step * 0.28, r_root),
        ):
            pts.append((cx + math.cos(ang) * rad, cy + math.sin(ang) * rad))

    outer_gear = " ".join(
        [f"M {pts[0][0]:.2f} {pts[0][1]:.2f}"]
        + [f"L {x:.2f} {y:.2f}" for x, y in pts[1:]]
        + ["Z"]
    )
    inner_cutout = (
        f"M {cx + r_inner:.2f} {cy:.2f} "
        f"A {r_inner:.2f} {r_inner:.2f} 0 1 0 {cx - r_inner:.2f} {cy:.2f} "
        f"A {r_inner:.2f} {r_inner:.2f} 0 1 0 {cx + r_inner:.2f} {cy:.2f} Z"
    )
    hub_outer = (
        f"M {cx + r_hub:.2f} {cy:.2f} "
        f"A {r_hub:.2f} {r_hub:.2f} 0 1 0 {cx - r_hub:.2f} {cy:.2f} "
        f"A {r_hub:.2f} {r_hub:.2f} 0 1 0 {cx + r_hub:.2f} {cy:.2f} Z"
    )
    hub_hole = (
        f"M {cx + r_hole:.2f} {cy:.2f} "
        f"A {r_hole:.2f} {r_hole:.2f} 0 1 0 {cx - r_hole:.2f} {cy:.2f} "
        f"A {r_hole:.2f} {r_hole:.2f} 0 1 0 {cx + r_hole:.2f} {cy:.2f} Z"
    )

    spokes = []
    for k in range(3):
        deg = k * 120.0
        spokes.append(
            f'    <rect x="{cx - 24:.1f}" y="{cy - r_inner - 14:.1f}" width="48" '
            f'height="{r_inner - r_hub + 28:.1f}" rx="18" '
            f'transform="rotate({deg:.1f} {cx:.1f} {cy:.1f})" fill="url(#g)"/>'
        )

    defs = vertical_gradient("g", "#64B5FF", "#2575FF")
    body = (
        "  <g>\n"
        f'    <path d="{outer_gear} {inner_cutout}" fill="url(#g)" fill-rule="evenodd" '
        'stroke="url(#g)" stroke-width="10" stroke-linejoin="round"/>\n'
        + "\n".join(spokes)
        + "\n"
        f'    <path d="{hub_outer} {hub_hole}" fill="url(#g)" fill-rule="evenodd"/>\n'
        "  </g>"
    )
    return wrap_svg(defs, body)


def playback_svg() -> str:
    verts = [
        (338.0, 232.0),
        (766.0, 512.0),
        (338.0, 792.0),
    ]
    corner_r = 62.0

    cmds: list[str] = []
    n = len(verts)
    for i in range(n):
        p_prev = verts[(i - 1) % n]
        p_curr = verts[i]
        p_next = verts[(i + 1) % n]
        v1 = (p_prev[0] - p_curr[0], p_prev[1] - p_curr[1])
        v2 = (p_next[0] - p_curr[0], p_next[1] - p_curr[1])
        l1 = math.hypot(*v1)
        l2 = math.hypot(*v2)
        start = (p_curr[0] + v1[0] / l1 * corner_r, p_curr[1] + v1[1] / l1 * corner_r)
        end = (p_curr[0] + v2[0] / l2 * corner_r, p_curr[1] + v2[1] / l2 * corner_r)
        cmds.append(f"{'M' if i == 0 else 'L'} {start[0]:.2f} {start[1]:.2f}")
        cmds.append(f"Q {p_curr[0]:.2f} {p_curr[1]:.2f} {end[0]:.2f} {end[1]:.2f}")
    cmds.append("Z")

    defs = vertical_gradient("g", "#58F08D", "#19C462")
    body = f'  <path d="{" ".join(cmds)}" fill="url(#g)"/>'
    return wrap_svg(defs, body)


def sky_sun_svg() -> str:
    defs = vertical_gradient("sun", "#FFE074", "#FF9A2E", y1="18%", y2="62%")
    body = '  <circle cx="634" cy="378" r="140" fill="url(#sun)"/>'
    return wrap_svg(defs, body)


def sky_cloud_svg() -> str:
    defs = vertical_gradient("cloud", "#5CE1FF", "#0A98EC", y1="36%", y2="82%")
    body = """  <g fill="url(#cloud)">
    <circle cx="348" cy="574" r="138"/>
    <circle cx="512" cy="492" r="172"/>
    <circle cx="672" cy="590" r="122"/>
    <rect x="348" y="544" width="324" height="168"/>
  </g>"""
    return wrap_svg(defs, body)


def notch_haze_svg() -> str:
    defs = vertical_gradient("g", "#C4A8FF", "#7652FF", y1="16%", y2="86%")
    x1, y1, r1 = 520.0, 384.0, 178.0
    x2, y2, r2 = 614.0, 332.0, 152.0
    dx, dy = x2 - x1, y2 - y1
    d = math.hypot(dx, dy)
    a = (r1 * r1 - r2 * r2 + d * d) / (2.0 * d)
    h = math.sqrt(max(0.0, r1 * r1 - a * a))
    xm = x1 + a * dx / d
    ym = y1 + a * dy / d
    ix1 = xm + h * dy / d
    iy1 = ym - h * dx / d
    ix2 = xm - h * dy / d
    iy2 = ym + h * dx / d

    crescent = (
        f"M {ix1:.2f} {iy1:.2f} "
        f"A {r1:.2f} {r1:.2f} 0 1 0 {ix2:.2f} {iy2:.2f} "
        f"A {r2:.2f} {r2:.2f} 0 0 1 {ix1:.2f} {iy1:.2f} Z"
    )
    body = f"""  <g>
    <path d="{crescent}" fill="url(#g)"/>
    <rect x="242" y="612" width="540" height="44" rx="22" fill="url(#g)" opacity="0.92"/>
    <rect x="296" y="684" width="432" height="40" rx="20" fill="url(#g)" opacity="0.72"/>
    <rect x="364" y="752" width="296" height="36" rx="18" fill="url(#g)" opacity="0.50"/>
  </g>"""
    return wrap_svg(defs, body)


def widget_rain_svg() -> str:
    defs = vertical_gradient("g", "#5AF2E0", "#0EA8B8", y1="18%", y2="85%")
    body = """  <g fill="url(#g)">
    <circle cx="348" cy="430" r="118"/>
    <circle cx="498" cy="358" r="154"/>
    <circle cx="654" cy="438" r="110"/>
    <rect x="348" y="408" width="306" height="140"/>
    <rect x="340" y="600" width="50" height="162" rx="25" transform="rotate(17 365 681)"/>
    <rect x="492" y="624" width="50" height="162" rx="25" transform="rotate(17 517 705)"/>
    <rect x="644" y="600" width="50" height="162" rx="25" transform="rotate(17 669 681)"/>
  </g>"""
    return wrap_svg(defs, body)


def weather_body_svg() -> str:
    defs = vertical_gradient("body", "#EDF5FF", "#9BB5D4", y1="18%", y2="86%")
    body = """  <g fill="url(#body)">
    <rect x="404" y="182" width="180" height="492" rx="90"/>
    <circle cx="494" cy="684" r="164"/>
    <rect x="614" y="268" width="84" height="36" rx="18"/>
    <rect x="614" y="352" width="58" height="36" rx="18"/>
    <rect x="614" y="436" width="84" height="36" rx="18"/>
  </g>"""
    return wrap_svg(defs, body)


def weather_mercury_svg() -> str:
    defs = vertical_gradient("mercury", "#FFA14E", "#FF3B30", y1="32%", y2="82%")
    body = """  <g fill="url(#mercury)">
    <rect x="454" y="366" width="80" height="318" rx="40"/>
    <circle cx="494" cy="684" r="102"/>
  </g>"""
    return wrap_svg(defs, body)


def about_svg() -> str:
    defs = vertical_gradient("g", "#F5F7FB", "#B2BAC9", y1="18%", y2="84%")
    body = """  <g>
    <circle cx="512" cy="512" r="268" fill="none" stroke="url(#g)" stroke-width="54"/>
    <circle cx="512" cy="368" r="36" fill="url(#g)"/>
    <rect x="478" y="446" width="68" height="222" rx="34" fill="url(#g)"/>
  </g>"""
    return wrap_svg(defs, body)


def desktop_widget_card_svg() -> str:
    body = """  <rect x="206" y="206" width="612" height="612" rx="146" ry="146" fill="#FFFFFF"/>"""
    return wrap_svg("", body)


def desktop_widget_sun_svg() -> str:
    body = """  <circle cx="386" cy="410" r="88" fill="#FFFFFF"/>"""
    return wrap_svg("", body)


def desktop_widget_cloud_svg() -> str:
    body = """  <path d="M 392 652 L 642 652 C 700 652 744 608 744 553 C 744 501 704 459 652 455 C 636 403 588 366 531 366 C 465 366 411 416 404 480 C 360 486 326 523 326 567 C 326 614 355 652 392 652 Z" fill="#FFFFFF"/>"""
    return wrap_svg("", body)


def make_group(
    name: str,
    svg_filename: str,
    fill: dict,
    translucency: float = 0.45,
) -> dict:
    return {
        "name": name,
        "layers": [
            {
                "glass": True,
                "image-name": svg_filename,
                "name": name.lower(),
                "fill-specializations": [
                    {"value": fill},
                ],
            }
        ],
        "shadow-specializations": [
            {"value": {"kind": "neutral", "opacity": 0.45}},
        ],
        "translucency-specializations": [
            {"value": {"enabled": True, "value": translucency}},
        ],
        "specular": True,
        "position": {"scale": 1.0, "translation-in-points": [0, 0]},
    }


ICON_SPECS = {
    "SettingsGeneral": [
        ("Glyph", "01-glyph.svg", general_gear_svg, gradient_fill("#64B5FF", "#2575FF"), 0.45),
    ],
    "SettingsWeather": [
        # Frontmost group first in Icon Composer z-order
        ("Mercury", "01-mercury.svg", weather_mercury_svg, gradient_fill("#FFA14E", "#FF3B30"), 0.34),
        ("Body", "02-body.svg", weather_body_svg, gradient_fill("#EDF5FF", "#9BB5D4"), 0.48),
    ],
    "SettingsPlayback": [
        ("Glyph", "01-glyph.svg", playback_svg, gradient_fill("#58F08D", "#19C462"), 0.45),
    ],
    "SettingsSky": [
        # Frontmost group first in Icon Composer z-order
        ("Cloud", "01-cloud.svg", sky_cloud_svg, gradient_fill("#5CE1FF", "#0A98EC"), 0.42),
        ("Sun", "02-sun.svg", sky_sun_svg, gradient_fill("#FFE074", "#FF9A2E"), 0.30),
    ],
    "SettingsNotchHaze": [
        ("Glyph", "01-glyph.svg", notch_haze_svg, gradient_fill("#C4A8FF", "#7652FF"), 0.45),
    ],
    "SettingsDesktopWidget": [
        # Frontmost group first in Icon Composer z-order
        ("Cloud", "01-cloud.svg", desktop_widget_cloud_svg, gradient_fill("#FFFFFF", "#DCEEFF"), 0.24),
        ("Sun", "02-sun.svg", desktop_widget_sun_svg, gradient_fill("#FFE27A", "#FF9A2E"), 0.22),
        ("Card", "03-card.svg", desktop_widget_card_svg, gradient_fill("#53B8FF", "#1E66F5"), 0.46),
    ],
    "SettingsWidgetRain": [
        ("Glyph", "01-glyph.svg", widget_rain_svg, gradient_fill("#5AF2E0", "#0EA8B8"), 0.45),
    ],
    "SettingsAbout": [
        ("Glyph", "01-glyph.svg", about_svg, gradient_fill("#F5F7FB", "#B2BAC9"), 0.45),
    ],
}


def write_icon_bundle(name: str, layers: list) -> None:
    bundle_dir = ICONS_DIR / f"{name}.icon"
    assets_dir = bundle_dir / "Assets"
    assets_dir.mkdir(parents=True, exist_ok=True)
    for stale in assets_dir.glob("*.svg"):
        stale.unlink()

    groups = []
    for layer_name, svg_file, builder, fill, translucency in layers:
        (assets_dir / svg_file).write_text(builder(), encoding="utf-8")
        groups.append(make_group(layer_name, svg_file, fill, translucency))

    doc = {
        "fill-specializations": [
            {"value": TILE_FILL},
        ],
        "groups": groups,
        "supported-platforms": {
            "circles": ["watchOS"],
            "squares": "shared",
        },
    }
    (bundle_dir / "icon.json").write_text(
        json.dumps(doc, indent=2) + "\n", encoding="utf-8"
    )


def main() -> None:
    ICONS_DIR.mkdir(parents=True, exist_ok=True)
    for name, layers in ICON_SPECS.items():
        write_icon_bundle(name, layers)
        print(f"Generated {ICONS_DIR / (name + '.icon')}")


if __name__ == "__main__":
    main()
