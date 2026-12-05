#!/usr/bin/env python3
"""Generate Apple Icon Composer (.icon) bundles for Weather Wallpaper dynamic and static app icons."""

from __future__ import annotations

import json
import math
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
ICONS_DIR = ROOT / "Design" / "AppIcons"


def hex_to_srgb(hex_color: str, alpha: float = 1.0) -> str:
    h = hex_color.strip().lstrip("#")
    r = int(h[0:2], 16) / 255.0
    g = int(h[2:4], 16) / 255.0
    b = int(h[4:6], 16) / 255.0
    return f"srgb:{r:.5f},{g:.5f},{b:.5f},{alpha:.5f}"


def gradient_fill(
    top_hex: str,
    bottom_hex: str,
    top_alpha: float = 1.0,
    bottom_alpha: float = 1.0,
    start: tuple[float, float] = (0.5, 0.0),
    stop: tuple[float, float] = (0.5, 1.0),
) -> dict:
    return {
        "linear-gradient": [
            hex_to_srgb(top_hex, top_alpha),
            hex_to_srgb(bottom_hex, bottom_alpha),
        ],
        "orientation": {
            "start": {"x": start[0], "y": start[1]},
            "stop": {"x": stop[0], "y": stop[1]},
        },
    }


def wrap_svg(body: str) -> str:
    return (
        '<?xml version="1.0" encoding="UTF-8"?>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1024 1024" width="1024" height="1024">\n'
        f"{body}\n"
        "</svg>\n"
    )


def make_group(
    name: str,
    svg_filename: str,
    fill: dict,
    *,
    glass: bool = True,
    translucency: float = 0.38,
    shadow_opacity: float = 0.42,
    specular: bool = True,
) -> dict:
    layer: dict = {
        "glass": glass,
        "image-name": svg_filename,
        "name": name.lower().replace(" ", "-"),
        "fill-specializations": [{"value": fill}],
    }

    return {
        "name": name,
        "layers": [layer],
        "shadow-specializations": [
            {"value": {"kind": "neutral", "opacity": shadow_opacity}},
        ],
        "translucency-specializations": [
            {"value": {"enabled": glass and translucency > 0, "value": translucency}},
        ],
        "specular": specular,
        "position": {"scale": 1.0, "translation-in-points": [0, 0]},
    }


# MARK: - Reusable Weather SVG Primitives (1024x1024 coordinate space)


def cloud_svg(cx: float = 512.0, cy: float = 560.0, scale: float = 1.0) -> str:
    """Lush 3-lobe Apple-proportioned cumulus cloud silhouette centered around (cx, cy)."""
    def pt(dx: float, dy: float) -> tuple[float, float]:
        return cx + dx * scale, cy + dy * scale

    lx, ly = pt(-180, 32)
    mx, my = pt(-12, -48)
    rx, ry = pt(174, 42)
    lr, mr, rr = 148 * scale, 184 * scale, 138 * scale
    base_y = ly + lr
    rect_x = lx
    rect_w = rx - lx
    rect_y = ly - 24 * scale
    rect_h = base_y - rect_y

    body = f"""  <g fill="#FFFFFF">
    <circle cx="{lx:.1f}" cy="{ly:.1f}" r="{lr:.1f}"/>
    <circle cx="{mx:.1f}" cy="{my:.1f}" r="{mr:.1f}"/>
    <circle cx="{rx:.1f}" cy="{ry:.1f}" r="{rr:.1f}"/>
    <rect x="{rect_x:.1f}" y="{rect_y:.1f}" width="{rect_w:.1f}" height="{rect_h:.1f}"/>
  </g>"""
    return wrap_svg(body)


def sun_svg(cx: float, cy: float, r: float) -> str:
    return wrap_svg(f'  <circle cx="{cx:.1f}" cy="{cy:.1f}" r="{r:.1f}" fill="#FFFFFF"/>')


def crescent_moon_svg(cx: float, cy: float, r: float, tilt_deg: float = -22.0) -> str:
    """Construct a crisp geometric crescent moon by subtracting an offset circle."""
    rad = math.radians(tilt_deg)
    dx = math.cos(rad) * r * 0.58
    dy = math.sin(rad) * r * 0.58
    x1, y1, r1 = cx, cy, r
    x2, y2, r2 = cx + dx, cy + dy, r * 0.84
    d = math.hypot(x2 - x1, y2 - y1)
    a = (r1 * r1 - r2 * r2 + d * d) / (2.0 * d)
    h = math.sqrt(max(0.0, r1 * r1 - a * a))
    xm = x1 + a * (x2 - x1) / d
    ym = y1 + a * (y2 - y1) / d
    ix1 = xm + h * (y2 - y1) / d
    iy1 = ym - h * (x2 - x1) / d
    ix2 = xm - h * (y2 - y1) / d
    iy2 = ym + h * (x2 - x1) / d

    path = (
        f"M {ix1:.2f} {iy1:.2f} "
        f"A {r1:.2f} {r1:.2f} 0 1 0 {ix2:.2f} {iy2:.2f} "
        f"A {r2:.2f} {r2:.2f} 0 0 1 {ix1:.2f} {iy1:.2f} Z"
    )
    return wrap_svg(f'  <path d="{path}" fill="#FFFFFF"/>')


def four_point_star(cx: float, cy: float, outer: float, inner: float) -> str:
    """Soft 4-point diamond star path."""
    return (
        f"M {cx:.1f} {cy - outer:.1f} "
        f"Q {cx + inner:.1f} {cy - inner:.1f} {cx + outer:.1f} {cy:.1f} "
        f"Q {cx + inner:.1f} {cy + inner:.1f} {cx:.1f} {cy + outer:.1f} "
        f"Q {cx - inner:.1f} {cy + inner:.1f} {cx - outer:.1f} {cy:.1f} "
        f"Q {cx - inner:.1f} {cy - inner:.1f} {cx:.1f} {cy - outer:.1f} Z"
    )


def stars_svg(points: list[tuple[float, float, float]]) -> str:
    """points: list of (cx, cy, radius). Radii >= 24 draw 4-point stars; smaller draw dots."""
    elems = []
    for cx, cy, r in points:
        if r >= 22:
            elems.append(f'    <path d="{four_point_star(cx, cy, r, r * 0.28)}"/>')
        else:
            elems.append(f'    <circle cx="{cx:.1f}" cy="{cy:.1f}" r="{r:.1f}"/>')
    return wrap_svg('  <g fill="#FFFFFF">\n' + "\n".join(elems) + "\n  </g>")


def horizon_band_svg(y: float = 690.0) -> str:
    body = f"""  <g fill="#FFFFFF">
    <rect x="164" y="{y:.1f}" width="696" height="58" rx="29"/>
    <rect x="256" y="{y + 84:.1f}" width="512" height="44" rx="22" opacity="0.65"/>
  </g>"""
    return wrap_svg(body)


def raindrops_svg(drops: list[tuple[float, float, float, float]], angle: float = 18.0) -> str:
    """drops: list of (cx, cy, width, height)."""
    rects = []
    for cx, cy, w, h in drops:
        rx = w / 2.0
        rects.append(
            f'    <rect x="{cx - w / 2:.1f}" y="{cy - h / 2:.1f}" width="{w:.1f}" height="{h:.1f}" '
            f'rx="{rx:.1f}" transform="rotate({angle:.1f} {cx:.1f} {cy:.1f})"/>'
        )
    return wrap_svg('  <g fill="#FFFFFF">\n' + "\n".join(rects) + "\n  </g>")


def lightning_bolt_svg() -> str:
    """Bold electric lightning bolt emerging cleanly from the lower cloud."""
    path = (
        "M 548 492 "
        "L 422 680 "
        "Q 410 698 432 698 "
        "L 510 698 "
        "L 462 860 "
        "Q 456 880 474 864 "
        "L 636 660 "
        "Q 648 644 626 644 "
        "L 548 644 "
        "L 590 506 "
        "Q 596 486 576 486 "
        "L 556 486 "
        "Q 551 486 548 492 Z"
    )
    return wrap_svg(f'  <path d="{path}" fill="#FFFFFF"/>')


def snowflake_group(cx: float, cy: float, arm: float, stroke: float) -> str:
    """Crisp 6-arm geometric snowflake with short V-branches, sized for Dock legibility."""
    lines = []
    branch_start = arm * 0.56
    branch_len = arm * 0.30
    for i in range(6):
        ang = math.radians(i * 60.0 - 90.0)
        ca, sa = math.cos(ang), math.sin(ang)
        x2, y2 = cx + ca * arm, cy + sa * arm
        lines.append(f'    <line x1="{cx:.1f}" y1="{cy:.1f}" x2="{x2:.1f}" y2="{y2:.1f}"/>')
        bx, by = cx + ca * branch_start, cy + sa * branch_start
        for delta in (-48.0, 48.0):
            ba = ang + math.radians(delta)
            tx, ty = bx + math.cos(ba) * branch_len, by + math.sin(ba) * branch_len
            lines.append(f'    <line x1="{bx:.1f}" y1="{by:.1f}" x2="{tx:.1f}" y2="{ty:.1f}"/>')
    return (
        f'  <g stroke="#FFFFFF" stroke-width="{stroke:.1f}" stroke-linecap="round">\n'
        + "\n".join(lines)
        + "\n  </g>"
    )


def snowflakes_svg(flakes: list[tuple[float, float, float, float]]) -> str:
    """flakes: list of (cx, cy, arm_radius, stroke_width)."""
    return wrap_svg("\n".join(snowflake_group(cx, cy, arm, stroke) for cx, cy, arm, stroke in flakes))


def fog_bars_svg(bars: list[tuple[float, float, float, float]]) -> str:
    """bars: list of (x, y, width, height)."""
    elems = []
    for x, y, w, h in bars:
        elems.append(f'    <rect x="{x:.1f}" y="{y:.1f}" width="{w:.1f}" height="{h:.1f}" rx="{h / 2:.1f}"/>')
    return wrap_svg('  <g fill="#FFFFFF">\n' + "\n".join(elems) + "\n  </g>")


def wind_ribbon_path(x_start: float, y: float, x_end: float, curl_r: float, curl_up: bool) -> str:
    """Streamlined horizontal wind gust terminating in a 270-degree spiral curl."""
    if curl_up:
        # Curl upward and backward: horizontal line -> semicircle up-left -> quarter down
        cx = x_end
        cy = y - curl_r
        top_x, top_y = cx, cy - curl_r
        left_x, left_y = cx - curl_r, cy
        return (
            f"M {x_start:.1f} {y:.1f} "
            f"L {x_end:.1f} {y:.1f} "
            f"A {curl_r:.1f} {curl_r:.1f} 0 1 0 {left_x:.1f} {left_y:.1f}"
        )
    else:
        # Curl downward and backward
        cx = x_end
        cy = y + curl_r
        left_x, left_y = cx - curl_r, cy
        return (
            f"M {x_start:.1f} {y:.1f} "
            f"L {x_end:.1f} {y:.1f} "
            f"A {curl_r:.1f} {curl_r:.1f} 0 1 1 {left_x:.1f} {left_y:.1f}"
        )


def wind_ribbons_svg() -> str:
    p1 = wind_ribbon_path(224, 434, 594, 72, curl_up=True)
    p2 = wind_ribbon_path(174, 560, 768, 68, curl_up=True)
    p3 = wind_ribbon_path(248, 686, 646, 68, curl_up=False)
    body = f"""  <g fill="none" stroke="#FFFFFF" stroke-width="50" stroke-linecap="round" stroke-linejoin="round">
    <path d="{p1}"/>
    <path d="{p2}"/>
    <path d="{p3}"/>
  </g>"""
    return wrap_svg(body)


# MARK: - Atmospheric Color Palettes (Sky, Clouds, Celestial Bodies, Accents)

SKY_PALETTES: dict[tuple[str, str], tuple[str, str]] = {
    # Clear / Partly Cloudy / Windy
    ("clear", "day"): ("#1978F4", "#66C5FF"),
    ("clear", "twilight"): ("#372C7A", "#F58A52"),
    ("clear", "night"): ("#0B122E", "#1E2F66"),

    ("partlyCloudy", "day"): ("#1A75EE", "#63C0FC"),
    ("partlyCloudy", "twilight"): ("#382E7A", "#F28B56"),
    ("partlyCloudy", "night"): ("#0C1433", "#203369"),

    ("windy", "day"): ("#1F84EC", "#70CCF7"),
    ("windy", "twilight"): ("#3B357A", "#EB8E63"),
    ("windy", "night"): ("#0E1A3B", "#233C70"),

    # Cloudy / Overcast
    ("cloudy", "day"): ("#57718F", "#94AEC7"),
    ("cloudy", "twilight"): ("#47426B", "#A37884"),
    ("cloudy", "night"): ("#151D30", "#2D3B59"),

    # Rain
    ("rain", "day"): ("#2E4B72", "#5F85AD"),
    ("rain", "twilight"): ("#2B2E56", "#745D7E"),
    ("rain", "night"): ("#0C152B", "#1F3257"),

    # Thunderstorm
    ("thunderstorm", "day"): ("#212E47", "#485B7A"),
    ("thunderstorm", "twilight"): ("#251C40", "#613E5E"),
    ("thunderstorm", "night"): ("#080C1C", "#1B2342"),

    # Snow
    ("snow", "day"): ("#4A80B8", "#9ECBE8"),
    ("snow", "twilight"): ("#434678", "#B58DA8"),
    ("snow", "night"): ("#101B3B", "#2A4273"),

    # Sleet / Wintry Mix
    ("sleet", "day"): ("#3A5F85", "#7DA3C0"),
    ("sleet", "twilight"): ("#373A63", "#7F6E8C"),
    ("sleet", "night"): ("#0D1932", "#243C5E"),

    # Fog
    ("fog", "day"): ("#6A85A3", "#B5C9DC"),
    ("fog", "twilight"): ("#5A5378", "#C49B92"),
    ("fog", "night"): ("#192338", "#3B4B6B"),
}

SUN_FILLS = {
    "day": gradient_fill("#FFF08A", "#FF9E24"),
    "twilight": gradient_fill("#FFD36E", "#FF6432"),
    "fog_day": gradient_fill("#FFF6B8", "#FFD17A"),
    "fog_twilight": gradient_fill("#FFCF82", "#FF7F4D"),
}

MOON_FILLS = {
    "night": gradient_fill("#FFFDF2", "#BFCFE8"),
    "fog_night": gradient_fill("#E6EDF7", "#99AEC9"),
}

CLOUD_FRONT_FILLS = {
    "day": gradient_fill("#FFFFFF", "#D8ECFF"),
    "twilight": gradient_fill("#FFF4EC", "#DFC2CE"),
    "night": gradient_fill("#CBDDF2", "#7E98BF"),
    "cloudy_day": gradient_fill("#F5F9FF", "#C4D6E8"),
    "cloudy_twilight": gradient_fill("#F0DFEA", "#B89CB0"),
    "cloudy_night": gradient_fill("#9BB0CC", "#5C7194"),
    "rain_day": gradient_fill("#E5F0FA", "#A1BBD6"),
    "rain_twilight": gradient_fill("#DFD4E8", "#9B8AA8"),
    "rain_night": gradient_fill("#8CA3C4", "#4D6387"),
    "storm_day": gradient_fill("#CCD7E6", "#7E90AB"),
    "storm_twilight": gradient_fill("#C9BBD6", "#7A6A8C"),
    "storm_night": gradient_fill("#778BA8", "#3E4E6E"),
    "snow_day": gradient_fill("#FFFFFF", "#DCEEFF"),
    "snow_twilight": gradient_fill("#FFF5FA", "#D6C5DE"),
    "snow_night": gradient_fill("#DCE9FA", "#95AFCF"),
}

CLOUD_BACK_FILLS = {
    "cloudy_day": gradient_fill("#DCE8F5", "#9BB2C9"),
    "cloudy_twilight": gradient_fill("#D9C0D1", "#917289"),
    "cloudy_night": gradient_fill("#6F83A3", "#3B4C6B"),
}

RAIN_DROP_FILLS = {
    "day": gradient_fill("#8AEBFF", "#2FA5FF"),
    "twilight": gradient_fill("#A8EBFF", "#50AEFF"),
    "night": gradient_fill("#9EEFFF", "#4DB8FF"),
}

BOLT_FILL = gradient_fill("#FFF480", "#FF9900")
SNOW_FLAKE_FILL = gradient_fill("#FFFFFF", "#D6ECFF")
STAR_FILL = gradient_fill("#FFFFFF", "#C9DCFF")

FOG_BAR_FILLS = {
    "day": (
        gradient_fill("#FFFFFF", "#E2EEF8"),
        gradient_fill("#F4FAFF", "#CFE0F0"),
        gradient_fill("#E6F1FA", "#BDD2E6"),
    ),
    "twilight": (
        gradient_fill("#FFF2E8", "#DFC2C8"),
        gradient_fill("#F7E2DA", "#CCA8B5"),
        gradient_fill("#EBD2CF", "#B58FA0"),
    ),
    "night": (
        gradient_fill("#D6E4F7", "#97AECB"),
        gradient_fill("#BDD0EA", "#7E96B8"),
        gradient_fill("#A2B7D6", "#667DA1"),
    ),
}

WIND_RIBBON_FILLS = {
    "day": gradient_fill("#FFFFFF", "#D4F0FF"),
    "twilight": gradient_fill("#FFF3EB", "#E8C3CE"),
    "night": gradient_fill("#DCF0FF", "#8FB4DB"),
}


# MARK: - Icon Builders (Front-to-Back Layer Lists)


def build_dynamic_icon(kind: str, time: str) -> tuple[dict, list[tuple[dict, str]]]:
    """Return (tile_fill, [(group_dict, svg_source), ...]) in front-to-back order."""
    sky_top, sky_bottom = SKY_PALETTES[(kind, time)]
    tile_fill = gradient_fill(sky_top, sky_bottom)
    layers: list[tuple[dict, str]] = []

    if kind == "clear":
        if time == "day":
            layers.append((
                make_group("Sun", "01-sun.svg", SUN_FILLS["day"], translucency=0.22, shadow_opacity=0.40),
                sun_svg(512, 512, 246),
            ))
        elif time == "twilight":
            layers.append((
                make_group("Horizon", "01-horizon.svg", gradient_fill("#FFE4C9", "#F5A68E"),
                           translucency=0.56, shadow_opacity=0.24, specular=True),
                horizon_band_svg(664),
            ))
            layers.append((
                make_group("Sun", "02-sun.svg", SUN_FILLS["twilight"], translucency=0.22, shadow_opacity=0.38),
                sun_svg(512, 540, 224),
            ))
        else:  # night
            layers.append((
                make_group("Moon", "01-moon.svg", MOON_FILLS["night"], translucency=0.24, shadow_opacity=0.42),
                crescent_moon_svg(490, 522, 232, tilt_deg=-24),
            ))
            layers.append((
                make_group("Stars", "02-stars.svg",
                           gradient_fill("#FFFFFF", "#C9DCFF", top_alpha=0.92, bottom_alpha=0.82),
                           glass=False, translucency=0.0, shadow_opacity=0.0, specular=False),
                stars_svg([
                    (736, 294, 44),
                    (668, 412, 24),
                    (272, 306, 28),
                    (742, 688, 26),
                    (250, 672, 16),
                    (596, 228, 14),
                ]),
            ))

    elif kind == "partlyCloudy":
        layers.append((
            make_group("Cloud", "01-cloud.svg", CLOUD_FRONT_FILLS[time], translucency=0.38, shadow_opacity=0.44),
            cloud_svg(cx=466, cy=592, scale=1.0),
        ))
        if time == "day":
            layers.append((
                make_group("Sun", "02-sun.svg", SUN_FILLS["day"], translucency=0.24, shadow_opacity=0.36),
                sun_svg(644, 366, 152),
            ))
        elif time == "twilight":
            layers.append((
                make_group("Sun", "02-sun.svg", SUN_FILLS["twilight"], translucency=0.24, shadow_opacity=0.36),
                sun_svg(652, 412, 154),
            ))
        else:
            layers.append((
                make_group("Moon", "02-moon.svg", MOON_FILLS["night"], translucency=0.24, shadow_opacity=0.38),
                crescent_moon_svg(656, 356, 146, tilt_deg=-24),
            ))
            layers.append((
                make_group("Stars", "03-stars.svg",
                           gradient_fill("#FFFFFF", "#C9DCFF", top_alpha=0.88, bottom_alpha=0.78),
                           glass=False, translucency=0.0, shadow_opacity=0.0, specular=False),
                stars_svg([
                    (268, 274, 32),
                    (408, 224, 15),
                    (792, 232, 22),
                    (230, 418, 13),
                ]),
            ))

    elif kind == "cloudy":
        layers.append((
            make_group("Front Cloud", "01-cloud-front.svg", CLOUD_FRONT_FILLS[f"cloudy_{time}"],
                       translucency=0.36, shadow_opacity=0.46),
            cloud_svg(cx=456, cy=592, scale=0.98),
        ))
        layers.append((
            make_group("Back Cloud", "02-cloud-back.svg", CLOUD_BACK_FILLS[f"cloudy_{time}"],
                       translucency=0.34, shadow_opacity=0.38),
            cloud_svg(cx=584, cy=430, scale=0.78),
        ))

    elif kind == "rain":
        layers.append((
            make_group("Cloud", "01-cloud.svg", CLOUD_FRONT_FILLS[f"rain_{time}"],
                       translucency=0.36, shadow_opacity=0.45),
            cloud_svg(cx=512, cy=426, scale=0.95),
        ))
        layers.append((
            make_group("Raindrops", "02-raindrops.svg", RAIN_DROP_FILLS[time],
                       translucency=0.30, shadow_opacity=0.36),
            raindrops_svg([
                (342, 712, 54, 174),
                (504, 744, 54, 174),
                (666, 712, 54, 174),
            ], angle=18.0),
        ))

    elif kind == "thunderstorm":
        layers.append((
            make_group("Lightning", "01-lightning.svg", BOLT_FILL,
                       translucency=0.16, shadow_opacity=0.48),
            lightning_bolt_svg(),
        ))
        layers.append((
            make_group("Cloud", "02-cloud.svg", CLOUD_FRONT_FILLS[f"storm_{time}"],
                       translucency=0.34, shadow_opacity=0.48),
            cloud_svg(cx=512, cy=404, scale=0.96),
        ))
        layers.append((
            make_group("Rain", "03-rain.svg",
                       gradient_fill("#8AEBFF", "#3FA8FF", top_alpha=0.84, bottom_alpha=0.78),
                       translucency=0.38, shadow_opacity=0.28),
            raindrops_svg([
                (316, 704, 44, 140),
                (706, 704, 44, 140),
            ], angle=18.0),
        ))

    elif kind == "snow":
        layers.append((
            make_group("Cloud", "01-cloud.svg", CLOUD_FRONT_FILLS[f"snow_{time}"],
                       translucency=0.36, shadow_opacity=0.44),
            cloud_svg(cx=512, cy=412, scale=0.94),
        ))
        layers.append((
            make_group("Snowflakes", "02-snowflakes.svg", SNOW_FLAKE_FILL,
                       translucency=0.26, shadow_opacity=0.34),
            snowflakes_svg([
                (334, 694, 72, 24),
                (512, 774, 80, 26),
                (690, 694, 72, 24),
            ]),
        ))

    elif kind == "sleet":
        layers.append((
            make_group("Cloud", "01-cloud.svg", CLOUD_FRONT_FILLS[f"rain_{time}"],
                       translucency=0.36, shadow_opacity=0.45),
            cloud_svg(cx=512, cy=412, scale=0.94),
        ))
        layers.append((
            make_group("Snowflake", "02-snowflake.svg", SNOW_FLAKE_FILL,
                       translucency=0.24, shadow_opacity=0.36),
            snowflakes_svg([
                (512, 764, 82, 26),
            ]),
        ))
        layers.append((
            make_group("Raindrops", "03-raindrops.svg", RAIN_DROP_FILLS[time],
                       translucency=0.30, shadow_opacity=0.34),
            raindrops_svg([
                (330, 700, 50, 158),
                (694, 700, 50, 158),
            ], angle=18.0),
        ))

    elif kind == "fog":
        bar_fills = FOG_BAR_FILLS[time]
        layers.append((
            make_group("Fog Front", "01-fog-front.svg", bar_fills[0],
                       translucency=0.48, shadow_opacity=0.32),
            fog_bars_svg([(204, 514, 616, 68)]),
        ))
        layers.append((
            make_group("Fog Mid", "02-fog-mid.svg", bar_fills[1],
                       translucency=0.46, shadow_opacity=0.30),
            fog_bars_svg([(268, 622, 536, 64)]),
        ))
        layers.append((
            make_group("Fog Lower", "03-fog-lower.svg", bar_fills[2],
                       translucency=0.44, shadow_opacity=0.26),
            fog_bars_svg([(220, 726, 484, 58)]),
        ))
        if time == "day":
            layers.append((
                make_group("Sun", "04-sun.svg", SUN_FILLS["fog_day"],
                           translucency=0.30, shadow_opacity=0.24),
                sun_svg(512, 422, 160),
            ))
        elif time == "twilight":
            layers.append((
                make_group("Sun", "04-sun.svg", SUN_FILLS["fog_twilight"],
                           translucency=0.30, shadow_opacity=0.24),
                sun_svg(512, 440, 160),
            ))
        else:
            layers.append((
                make_group("Moon", "04-moon.svg", MOON_FILLS["fog_night"],
                           translucency=0.28, shadow_opacity=0.26),
                crescent_moon_svg(512, 396, 152, tilt_deg=-22),
            ))

    elif kind == "windy":
        layers.append((
            make_group("Wind", "01-wind.svg", WIND_RIBBON_FILLS[time],
                       translucency=0.34, shadow_opacity=0.40),
            wind_ribbons_svg(),
        ))
        if time == "night":
            layers.append((
                make_group("Stars", "02-stars.svg",
                           gradient_fill("#FFFFFF", "#C9DCFF", top_alpha=0.86, bottom_alpha=0.76),
                           glass=False, translucency=0.0, shadow_opacity=0.0, specular=False),
                stars_svg([
                    (276, 268, 34),
                    (746, 254, 24),
                    (466, 224, 15),
                    (784, 738, 20),
                ]),
            ))
        elif time == "twilight":
            layers.append((
                make_group("Sun", "02-sun.svg", SUN_FILLS["twilight"],
                           translucency=0.30, shadow_opacity=0.28),
                sun_svg(334, 304, 108),
            ))
        else:
            layers.append((
                make_group("Sun", "02-sun.svg", SUN_FILLS["day"],
                           translucency=0.30, shadow_opacity=0.28),
                sun_svg(334, 304, 108),
            ))
    else:
        raise ValueError(f"Unknown weather kind: {kind}")

    return tile_fill, layers


def build_static_obsidian_icon() -> tuple[dict, list[tuple[dict, str]]]:
    """Sleek dark Liquid Glass graphite tile with glowing cyan-blue cloud & golden sun."""
    tile_fill = gradient_fill("#22252E", "#0B0C10")
    layers = [
        (
            make_group("Cloud", "01-cloud.svg", gradient_fill("#6AE6FF", "#169CF2"),
                       translucency=0.42, shadow_opacity=0.50),
            cloud_svg(cx=466, cy=592, scale=1.0),
        ),
        (
            make_group("Sun", "02-sun.svg", gradient_fill("#FFE278", "#FF9A2E"),
                       translucency=0.28, shadow_opacity=0.45),
            sun_svg(644, 366, 152),
        ),
    ]
    return tile_fill, layers


def write_icon_bundle(name: str, tile_fill: dict, layers: list[tuple[dict, str]]) -> None:
    bundle_dir = ICONS_DIR / f"{name}.icon"
    assets_dir = bundle_dir / "Assets"
    assets_dir.mkdir(parents=True, exist_ok=True)
    for stale in assets_dir.glob("*.svg"):
        stale.unlink()

    groups = []
    for group_dict, svg_source in layers:
        svg_name = group_dict["layers"][0]["image-name"]
        (assets_dir / svg_name).write_text(svg_source, encoding="utf-8")
        groups.append(group_dict)

    doc = {
        "fill-specializations": [{"value": tile_fill}],
        "groups": groups,
        "supported-platforms": {
            "circles": ["watchOS"],
            "squares": "shared",
        },
    }
    (bundle_dir / "icon.json").write_text(json.dumps(doc, indent=2) + "\n", encoding="utf-8")


WEATHER_KINDS = [
    "clear",
    "partlyCloudy",
    "cloudy",
    "rain",
    "snow",
    "sleet",
    "thunderstorm",
    "windy",
]
TIMES_OF_DAY = ["day", "twilight", "night"]


def main() -> None:
    ICONS_DIR.mkdir(parents=True, exist_ok=True)
    count = 0
    for kind in WEATHER_KINDS:
        for time in TIMES_OF_DAY:
            name = f"AppIcon_{kind}_{time}"
            tile_fill, layers = build_dynamic_icon(kind, time)
            write_icon_bundle(name, tile_fill, layers)
            count += 1

    obsidian_fill, obsidian_layers = build_static_obsidian_icon()
    write_icon_bundle("AppIcon_static_obsidian", obsidian_fill, obsidian_layers)
    count += 1
    print(f"Generated {count} Apple Icon Composer bundles in {ICONS_DIR}")


if __name__ == "__main__":
    main()
