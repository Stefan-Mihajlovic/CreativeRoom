"""Build a drag-to-install disk image from a finished CreativeRoom app bundle."""
import argparse
import plistlib
import subprocess
import tempfile
from pathlib import Path
from string import Template
from xml.etree import ElementTree as ET

import dmgbuild
import resvg_py

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]


def render_background(folder):
    scene = ROOT / "CreativeRoom/StudioArt.xcassets/StudioScene.imageset/studio-scene.svg"
    ET.register_namespace("", "http://www.w3.org/2000/svg")
    art = "".join(ET.tostring(el, encoding="unicode") for el in ET.parse(scene).getroot())
    svg = Template((HERE / "background.svg").read_text()).substitute(
        scene=art)
    pngs = []
    for scale in (1, 2):
        png = folder / f"paper-{scale}x.png"
        png.write_bytes(resvg_py.svg_to_bytes(svg_string=svg, zoom=scale))
        pngs.append(png)
    background = folder / "paper.tiff"
    subprocess.run(["tiffutil", "-cathidpicheck", *pngs, "-out", background], check=True)
    return background


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("output", type=Path)
    args = parser.parse_args()
    app = args.app.resolve()
    output = args.output.resolve()
    if output.exists():
        parser.error(f"Output already exists: {output}")
    with (app / "Contents/Info.plist").open("rb") as f:
        info = plistlib.load(f)
    if info.get("CFBundleExecutable") != "CreativeRoom":
        parser.error("Expected the CreativeRoom app bundle")
    with tempfile.TemporaryDirectory(dir=output.parent) as tmp:
        folder = Path(tmp)
        bg = render_background(folder)
        image = folder / "CreativeRoom.dmg"
        dmgbuild.build_dmg(str(image), "Install CreativeRoom", settings={
            "files": [(str(app), "CreativeRoom.app")], "symlinks": {"Applications": "/Applications"},
            "icon": str(app / "Contents/Resources/AppIcon.icns"),
            "background": str(bg), "format": "UDZO", "default_view": "icon-view",
            "window_rect": ((180, 150), (560, 284)), "icon_size": 80, "text_size": 13,
            "icon_locations": {"CreativeRoom.app": (102, 92), "Applications": (458, 92)},
        })
        subprocess.run(["hdiutil", "verify", image], check=True)
        mount = folder / "verify"
        mount.mkdir()
        subprocess.run(["hdiutil", "attach", "-readonly", "-nobrowse", "-mountpoint", mount, image], check=True)
        try:
            subprocess.run(["codesign", "--verify", "--deep", "--strict", mount / "CreativeRoom.app"], check=True)
            if (mount / "Applications").readlink() != Path("/Applications"):
                raise ValueError("Invalid Applications shortcut")
        finally:
            subprocess.run(["hdiutil", "detach", mount], check=True)
        image.rename(output)
    print(output)


if __name__ == "__main__":
    main()
