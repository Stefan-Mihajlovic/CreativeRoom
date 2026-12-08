"""Package a release and verify the exact enclosure that Sparkle will download."""
import argparse
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
import xml.etree.ElementTree as ET

ACCOUNT = "studio.creativeroom.editor"
RELEASES = "https://github.com/Stefan-Mihajlovic/CreativeRoom/releases"
NS = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("notes", type=Path, help="Plain-text release notes")
    parser.add_argument("output", type=Path, help="New directory for the release assets")
    parser.add_argument("--sparkle-bin", type=Path, required=True)
    parser.add_argument("--build-only", action="store_true", help="Publish a new build of the same marketing version")
    args = parser.parse_args()
    with (args.app / "Contents/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    version = info["CFBundleShortVersionString"]
    build = info["CFBundleVersion"]
    if info["CFBundleIdentifier"] != ACCOUNT or info["SUFeedURL"] != f"{RELEASES}/latest/download/appcast.xml":
        parser.error("Expected a CreativeRoom release build configured for GitHub Releases")
    contents = args.app / "Contents"
    obsolete = ("Resources/LegacyShaderFields.json", "Resources/ShaderRuntime", "Resources/CreativeRoomShaderHost", "Helpers/CreativeRoomShaderHost")
    if any((contents / item).exists() for item in obsolete):
        parser.error("This bundle still contains the retired shader runtime. Build in a clean DerivedData directory.")
    if not (contents / "Resources/LICENSE").is_file():
        parser.error("Expected the GPL license in the release bundle")
    for arch in ("arm64", "x86_64"):
        helper = contents / "MacOS" / f"document-import-{arch}"
        if not helper.is_file():
            parser.error(f"Missing release importer: {helper.name}")
        subprocess.run(["lipo", helper, "-verify_arch", arch], check=True)
    public_key = subprocess.check_output(
        [args.sparkle_bin / "generate_keys", "--account", ACCOUNT, "-p"], text=True
    ).strip()
    if public_key != info["SUPublicEDKey"]:
        parser.error("The Keychain signing account does not match the public key in this build")
    if args.output.exists():
        parser.error("Choose a new release directory")
    release_id = f"{version}-build.{build}" if args.build_only else version
    prefix = f"{RELEASES}/download/v{release_id}/"
    with tempfile.TemporaryDirectory(dir=args.output.parent) as tmp:
        stage = Path(tmp) / "assets"
        stage.mkdir()
        dmg = stage / f"CreativeRoom-{release_id}.dmg"
        subprocess.run([sys.executable, Path(__file__).with_name("build.py"), args.app, dmg], check=True)
        notes = dmg.with_suffix(".txt")
        notes.write_bytes(args.notes.read_bytes())
        subprocess.run([args.sparkle_bin / "generate_appcast", "--account", ACCOUNT,
                        "--maximum-deltas", "0", "--embed-release-notes",
                        "--download-url-prefix", prefix, stage], check=True)
        item = ET.parse(stage / "appcast.xml").find("./channel/item")
        enclosure = item.find("enclosure") if item is not None else None
        if (enclosure is None or item.findtext(NS + "version") != build
                or item.findtext(NS + "shortVersionString") != version
                or enclosure.get("url") != prefix + dmg.name
                or int(enclosure.get("length", 0)) != dmg.stat().st_size):
            raise ValueError("Appcast does not match this build and release URL")
        subprocess.run([args.sparkle_bin / "sign_update", "--account", ACCOUNT, "--verify",
                        dmg, enclosure.attrib[NS + "edSignature"]], check=True)
        notes.unlink()
        stage.rename(args.output)
    print(args.output.resolve())


if __name__ == "__main__":
    main()
