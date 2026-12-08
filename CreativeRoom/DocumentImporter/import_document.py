"""Import a paginated document into a native CreativeRoom layer forest."""
import argparse
from contextlib import suppress
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
import sys
import uuid
import zipfile
from xml.etree import ElementTree

import pypdfium2 as pdf
from pdf_layers import PDFLayers, layer
from presentation_layers import MARKER, assemble_groups, isolate_deck


def convert(engine, source, folder, fmt, fonts=None):
    if not engine:
        raise ValueError("Install LibreOffice to import Office documents.")
    profile = folder / "profile"
    if fonts and fonts.is_dir():
        # Writer reads private fonts from its own profile as well as system fonts.
        (profile / "user").mkdir(parents=True, exist_ok=True)
        (profile / "user" / "fonts").symlink_to(fonts, target_is_directory=True)
    result = subprocess.run([engine, "-env:UserInstallation="+(folder/"profile").as_uri(), "--headless",
                             "--convert-to",fmt,"--outdir",str(folder),str(source)],
                            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    output = folder/(source.stem+"."+fmt.split(":")[0])
    if result.returncode or not output.exists():
        raise ValueError("LibreOffice could not convert this document. Check that it opens and is unlocked.")
    return output


def word_pdf(source, folder, engine, word_app):
    fonts = word_app / "Contents/Resources/DFonts" if word_app else None
    if word_app and source.suffix == ".docx":
        # Only open ordinary, macro-free Open XML documents in the desktop application.
        with zipfile.ZipFile(source) as package:
            content = ElementTree.fromstring(package.read("[Content_Types].xml"))
            types = [part.get("ContentType", "") for part in content]
            ordinary = "application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml" in types
            passive = not any("vba" in kind.lower() or "macroenabled" in kind.lower() for kind in types)
        if ordinary and passive:
            print("Laying out pages in Microsoft Word…", flush=True)
            # Word's sandbox can remember permission for this one exchange folder.
            # Jobs have unique filenames, including when several documents are dropped together.
            exchange = Path.home() / "Library/Caches/CreativeRoom/Word Import"
            copy = exchange / ("CreativeRoom-" + uuid.uuid4().hex + ".docx")
            rendered = copy.with_suffix(".pdf")
            try:
                exchange.mkdir(parents=True, exist_ok=True, mode=0o700)
                shutil.copyfile(source, copy)
                script = Path(__file__).with_name("paginate_word.applescript")
                command = ["/usr/bin/osascript", str(script), str(copy), copy.name, str(rendered)]
                proc = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=300)
                if proc.returncode == 0 and rendered.is_file() and rendered.stat().st_size:
                    return Path(shutil.copyfile(rendered, folder / "pages.pdf"))
                print(proc.stderr.decode(errors="replace"), file=sys.stderr)
            except (OSError, subprocess.TimeoutExpired) as exc:
                print(str(exc), file=sys.stderr)
            finally:
                for path in (copy, rendered):
                    with suppress(OSError):
                        path.unlink(missing_ok=True)
            print("Laying out pages with LibreOffice…", flush=True)
    return convert(engine, source, folder, "pdf:writer_pdf_Export", fonts)


def read_page(doc, index, editable_lines=False):
    page = doc[index]
    try:
        # Bake printable annotations and form widgets into the display list as well.
        pdf.raw.FPDFPage_Flatten(page, 0)
        return PDFLayers(page, editable_lines).read()
    finally:
        page.close()


def merge_text(items, original):
    """Reunite glyph runs of a PowerPoint text box, using UTF-16 offsets for TextKit."""
    words = [o for o in items if o["kind"] == "text"]
    if not words or not original or any(abs(o.get("rotation",0)) > 0.01 for o in words):
        return items
    squashed = lambda text: "".join(text.split())
    if squashed("".join(o["text"] for o in words)) != squashed(original):
        return items
    starts = [i for i,c in enumerate(original) if not c.isspace()]
    if not starts: return items
    offsets = [0]
    for char in original: offsets.append(offsets[-1]+len(char.encode("utf-16-le"))//2)
    runs, cursor = [], 0
    for o in words:
        length = len(squashed(o["text"]))
        if not length: continue
        a,b = starts[cursor], starts[cursor+length-1]+1
        runs.append(dict(location=offsets[a],length=offsets[b]-offsets[a],fontName=o["fontName"],
                         size=o["fontSize"],color=o["fill"],underline=0,strike=0,tracking=0,systemBold=o["bold"]))
        cursor += length
    text = words[0].copy()
    x = min(o["x"] for o in words); y = min(o["y"] for o in words)
    right = max(o["x"]+o["width"] for o in words); bottom = max(o["y"]+o["height"] for o in words)
    text.update(x=x,y=y,width=right-x+text["fontSize"]*0.15,height=bottom-y,text=original,
                textRuns=runs,autoWidth=len(words)==1, fixedTextHeight=False)
    return [text if o is words[0] else o for o in items if o["kind"] != "text" or o is words[0]]


def restore_ellipse(objects):
    result = []
    for obj in objects:
        contours = obj.get("contours", [])
        if obj["kind"] == "pen" and len(contours) == 1:
            points = [edge["to"] for edge in contours[0]["edges"]]
            if points and all(abs((2*x-1)**2 + (2*y-1)**2 - 1) < 0.015 for x,y in points):
                obj.update(kind="ellipse", name="Ellipse")
                del obj["contours"]
                previous = result[-1] if result else None
                if (previous and previous["kind"] == "ellipse" and obj["noFill"] and not previous["noFill"]
                        and all(abs(obj[k]-previous[k]) < 0.001 for k in ("x","y","width","height","opacity"))):
                    previous.update(stroke=obj["stroke"], strokeWidth=obj["strokeWidth"])
                    continue
        result.append(obj)
    return result


def scale_layers(items, sx, sy):
    for item in items:
        for key in ("x","width"): item[key] *= sx
        for key in ("y","height","fontSize","strokeWidth"): item[key] *= sy
        for run in item.get("textRuns",[]): run["size"] = min(2048,max(1,run["size"]*sy))


def import_file(source, folder, engine, origin, word_app=None):
    extension = source.suffix.lower()
    input_file = folder/("input"+extension)
    shutil.copyfile(source,input_file)
    plan = None
    if extension in (".ppt",".pptx"):
        pptx = convert(engine,input_file,folder,"pptx:Impress MS PowerPoint 2007 XML") if extension == ".ppt" else input_file
        isolated = folder/"objects.pptx"
        print("Reading slide objects…", flush=True)
        plan, slide_size = isolate_deck(pptx, isolated)
        print("Preparing slide artwork…", flush=True)
        pdf_file = convert(engine, isolated, folder, "pdf:impress_pdf_Export")
    elif extension == ".pdf":
        pdf_file = input_file
    else:
        print("Preparing document pages…", flush=True)
        pdf_file = word_pdf(input_file, folder, engine, word_app)
    doc = pdf.PdfDocument(pdf_file)
    try:
        doc.init_forms()
        expected = sum(1+sum("picture" not in shape for shape in s["shapes"]) for s in plan) if plan is not None else len(doc)
        if not expected or len(doc) != expected: raise ValueError("Could not match the rendered pages to their document objects.")
        layers, index = [], 0
        x,y = origin
        total = len(plan) if plan is not None else len(doc)
        for i in range(total):
            unit = "Slide" if plan is not None else "Page"
            print(f"{unit}\t{i+1}\t{total}", flush=True)
            page = doc[index]
            pw,ph = page.get_size()
            page.close()
            w,h = slide_size if plan is not None else (pw,ph)
            label = ("Slide" if plan is not None else "Page") + f" {i+1}"
            frame = layer("frame", source.stem+" · "+label,x,y,w,h,fill="FFFFFF",clipsContent=True)
            layers.append(frame)
            background = read_page(doc,index, editable_lines=plan is None)
            scale_layers(background,w/pw,h/ph)
            index += 1
            while plan is not None and background:
                first = background[0]
                if not (first["kind"] == "rectangle" and abs(first["x"]) < 0.2 and abs(first["y"]) < 0.2
                        and abs(first["width"]-w) < 0.5 and abs(first["height"]-h) < 0.5
                        and not first.get("noFill") and first["opacity"] == 1 and not first["strokeWidth"]):
                    break
                frame["fill"] = background.pop(0)["fill"]
            for obj in background: obj["parentID"] = frame["id"]
            layers.extend(background)
            if plan is not None:
                slide = plan[i]
                frame.update(speakerNotes=slide["notes"],slideTransition=slide["transition"],visible=slide["visible"])
                if slide["name"]: frame["name"] = slide["name"]
                entries = []
                for shape in slide["shapes"]:
                    if "picture" in shape:
                        entries.append((shape,[shape["picture"]]))
                        continue
                    objects = read_page(doc,index)
                    index += 1
                    marker = next((i for i,o in enumerate(objects) if o["kind"] == "rectangle" and
                                   o["fill"] == MARKER and abs(o["width"]-pw)<0.5 and abs(o["height"]-ph)<0.5), None)
                    if marker is None:
                        raise ValueError("Could not separate a slide object from its background.")
                    objects = objects[marker+1:]
                    box = shape["box"]
                    words = [o for o in objects if o["kind"] == "text"]
                    if box and any(r["color"] is None for r in box["textRuns"]):
                        # PDF rendering has already applied scheme colors and color transforms.
                        colors = {o["fill"] for o in words}
                        if len(colors) == 1:
                            for run in box["textRuns"]:
                                if run["color"] is None: run["color"] = next(iter(colors))
                            box["fill"] = box["textRuns"][0]["color"]
                        else:
                            box = None
                    if box and words:
                        scale_layers(objects,w/pw,h/ph)
                        first = words[0]
                        objects = [box if o is first else o for o in objects if o is first or o["kind"] != "text"]
                    else:
                        objects = merge_text(objects,shape["text"])
                        scale_layers(objects,w/pw,h/ph)
                    if shape["geom"] == "ellipse":
                        objects = restore_ellipse(objects)
                    entries.append((shape,objects))
                layers.extend(assemble_groups(entries,frame["id"]))
            y += h+96
        return layers
    finally:
        doc.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--word-app", type=Path)
    parser.add_argument("--text-layout", type=Path)
    parser.add_argument("--engine")
    parser.add_argument("--origin", nargs=2, type=float, default=(0,0))
    args = parser.parse_args()
    try:
        with tempfile.TemporaryDirectory() as stage:
            result = import_file(args.source, Path(stage), args.engine, args.origin, args.word_app)
            geometry = {item["id"]: item.pop("_layout") for item in result if "_layout" in item}
            if args.text_layout:
                args.text_layout.write_text(json.dumps(geometry, allow_nan=False, separators=(",", ":")))
            with args.output.open("w") as stream:
                json.dump(result,stream,allow_nan=False,separators=(",",":"))
    except Exception as exc:
        print(str(exc),file=sys.stderr)
        sys.exit(1)
