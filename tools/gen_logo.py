# SPDX-License-Identifier: GPL-3.0-or-later

# /// script
# requires-python = ">=3.11"
# ///
"""Generates iHyper's original geometric emblem and icons:

  app/res/drawable/ic_launcher_foreground.xml   adaptive launcher foreground (108dp viewport)
  app/res/drawable/ic_launcher_monochrome.xml   monochrome themed launcher icon
  assets/ihyper-logo.svg                        standalone vector emblem

Shapes match app/src/dev/ihyper/panel/BootAnimation.java.
"""
import math
import os


def poly_path(pts, cx=0.0, cy=0.0, scale=1.0):
    cmds = []
    for i, (x, y) in enumerate(pts):
        sx = cx + x * scale
        sy = cy + y * scale
        cmds.append(f"{'M' if i == 0 else 'L'}{sx:.2f},{sy:.2f}")
    cmds.append("Z")
    return "".join(cmds)


def arc_band(r_out, r_in, deg0, deg1, steps=28, cx=0.0, cy=0.0, scale=1.0):
    pts = []
    for i in range(steps + 1):
        a = math.radians(deg0 + (deg1 - deg0) * i / steps)
        pts.append((r_out * math.cos(a), r_out * math.sin(a)))
    for i in range(steps, -1, -1):
        a = math.radians(deg0 + (deg1 - deg0) * i / steps)
        pts.append((r_in * math.cos(a), r_in * math.sin(a)))
    return poly_path(pts, cx=cx, cy=cy, scale=scale)


# Local artwork coordinates centered at (0, 0), safe span within [-86, 86].
LEFT_PILLAR = [(-48, -42), (-24, -30), (-24, 48), (-48, 36)]
LEFT_SPECULAR = [(-45, -37), (-37, -33), (-37, 41), (-45, 37)]

RIGHT_PILLAR = [(24, -48), (48, -36), (48, 42), (24, 30)]
RIGHT_SPECULAR = [(27, -43), (35, -39), (35, 35), (27, 31)]

BRIDGE = [(-24, -4), (24, -22), (24, -4), (-24, 14)]
BRIDGE_SHEEN = [(-20, -2), (20, -17), (20, -11), (-20, 4)]

CORE_DIAMOND = [(0, -56), (11, -43), (0, -30), (-11, -43)]
LOWER_FIN = [(0, 12), (9, 24), (0, 36), (-9, 24)]


def write_foreground(path):
    cx, cy, s = 54.0, 54.0, 0.285  # span +/-24.5dp well inside 66dp adaptive safe zone
    p_arc1 = arc_band(84, 77, -148, -32, cx=cx, cy=cy, scale=s)
    p_arc2 = arc_band(84, 77, 32, 148, cx=cx, cy=cy, scale=s)
    xml = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:fillColor="#2A38BDF8" android:pathData="{p_arc1}" />
    <path android:fillColor="#2A818CF8" android:pathData="{p_arc2}" />
    <path android:fillColor="#38BDF8" android:pathData="{poly_path(LEFT_PILLAR, cx, cy, s)}" />
    <path android:fillColor="#48FFFFFF" android:pathData="{poly_path(LEFT_SPECULAR, cx, cy, s)}" />
    <path android:fillColor="#6366F1" android:pathData="{poly_path(RIGHT_PILLAR, cx, cy, s)}" />
    <path android:fillColor="#38FFFFFF" android:pathData="{poly_path(RIGHT_SPECULAR, cx, cy, s)}" />
    <path android:fillColor="#E0F2FE" android:pathData="{poly_path(BRIDGE, cx, cy, s)}" />
    <path android:fillColor="#FFFFFFFF" android:pathData="{poly_path(BRIDGE_SHEEN, cx, cy, s)}" />
    <path android:fillColor="#F8FAFC" android:pathData="{poly_path(CORE_DIAMOND, cx, cy, s)}" />
    <path android:fillColor="#B338BDF8" android:pathData="{poly_path(LOWER_FIN, cx, cy, s)}" />
</vector>
"""
    with open(path, "w", newline="\n", encoding="utf-8") as f:
        f.write(xml)


def write_monochrome(path):
    cx, cy, s = 54.0, 54.0, 0.285
    p_arc1 = arc_band(84, 77, -148, -32, cx=cx, cy=cy, scale=s)
    p_arc2 = arc_band(84, 77, 32, 148, cx=cx, cy=cy, scale=s)
    xml = f"""<?xml version="1.0" encoding="utf-8"?>
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:fillColor="#FFFFFFFF" android:pathData="{p_arc1}" />
    <path android:fillColor="#FFFFFFFF" android:pathData="{p_arc2}" />
    <path android:fillColor="#FFFFFFFF" android:pathData="{poly_path(LEFT_PILLAR, cx, cy, s)}" />
    <path android:fillColor="#FFFFFFFF" android:pathData="{poly_path(RIGHT_PILLAR, cx, cy, s)}" />
    <path android:fillColor="#FFFFFFFF" android:pathData="{poly_path(BRIDGE, cx, cy, s)}" />
    <path android:fillColor="#FFFFFFFF" android:pathData="{poly_path(CORE_DIAMOND, cx, cy, s)}" />
</vector>
"""
    with open(path, "w", newline="\n", encoding="utf-8") as f:
        f.write(xml)


def write_svg(path):
    cx, cy, s = 128.0, 128.0, 1.0
    p_arc1 = arc_band(84, 77, -148, -32, cx=cx, cy=cy, scale=s)
    p_arc2 = arc_band(84, 77, 32, 148, cx=cx, cy=cy, scale=s)
    svg = f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 256 256" width="256" height="256">
  <defs>
    <radialGradient id="bgGlow" cx="50%" cy="38%" r="70%">
      <stop offset="0%" stop-color="#112247"/>
      <stop offset="65%" stop-color="#080D1A"/>
      <stop offset="100%" stop-color="#050811"/>
    </radialGradient>
    <linearGradient id="leftGrad" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#7DD3FC"/>
      <stop offset="100%" stop-color="#0284C7"/>
    </linearGradient>
    <linearGradient id="rightGrad" x1="0%" y1="0%" x2="0%" y2="100%">
      <stop offset="0%" stop-color="#A5B4FC"/>
      <stop offset="100%" stop-color="#4F46E5"/>
    </linearGradient>
    <linearGradient id="bridgeGrad" x1="0%" y1="0%" x2="100%" y2="0%">
      <stop offset="0%" stop-color="#E0F2FE"/>
      <stop offset="50%" stop-color="#FFFFFF"/>
      <stop offset="100%" stop-color="#E0E7FF"/>
    </linearGradient>
  </defs>
  <rect x="8" y="8" width="240" height="240" rx="56" fill="url(#bgGlow)"/>
  <rect x="9" y="9" width="238" height="238" rx="55" fill="none" stroke="#1E3A5F" stroke-width="2" opacity="0.7"/>
  <path d="{p_arc1}" fill="#38BDF8" opacity="0.32"/>
  <path d="{p_arc2}" fill="#818CF8" opacity="0.32"/>
  <path d="{poly_path(LEFT_PILLAR, cx, cy, s)}" fill="url(#leftGrad)"/>
  <path d="{poly_path(LEFT_SPECULAR, cx, cy, s)}" fill="#FFFFFF" opacity="0.28"/>
  <path d="{poly_path(RIGHT_PILLAR, cx, cy, s)}" fill="url(#rightGrad)"/>
  <path d="{poly_path(RIGHT_SPECULAR, cx, cy, s)}" fill="#FFFFFF" opacity="0.22"/>
  <path d="{poly_path(BRIDGE, cx, cy, s)}" fill="url(#bridgeGrad)"/>
  <path d="{poly_path(BRIDGE_SHEEN, cx, cy, s)}" fill="#FFFFFF" opacity="0.7"/>
  <path d="{poly_path(CORE_DIAMOND, cx, cy, s)}" fill="#F8FAFC"/>
  <path d="{poly_path(LOWER_FIN, cx, cy, s)}" fill="#38BDF8" opacity="0.75"/>
</svg>
"""
    with open(path, "w", newline="\n", encoding="utf-8") as f:
        f.write(svg)


def main():
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    write_foreground(os.path.join(root, "app/res/drawable/ic_launcher_foreground.xml"))
    write_monochrome(os.path.join(root, "app/res/drawable/ic_launcher_monochrome.xml"))
    write_svg(os.path.join(root, "assets/ihyper-logo.svg"))


if __name__ == "__main__":
    main()
