"""Render each PowerPoint object in its own slide context, retaining its native metadata."""
import base64
from copy import deepcopy
import posixpath
from pathlib import PurePosixPath
import uuid
import zipfile
from lxml import etree as ET

from pdf_layers import layer

P = "{http://schemas.openxmlformats.org/presentationml/2006/main}"
A = "{http://schemas.openxmlformats.org/drawingml/2006/main}"
R = "{http://schemas.openxmlformats.org/officeDocument/2006/relationships}"
PKG = "{http://schemas.openxmlformats.org/package/2006/relationships}"
TYPES = "{http://schemas.openxmlformats.org/package/2006/content-types}"
SHAPES = {P+n for n in ("sp", "grpSp", "cxnSp", "pic", "graphicFrame", "contentPart")}
MARKER = "01FE02"


def xml(archive, name):
    return ET.fromstring(archive.read(name), parser=ET.XMLParser(resolve_entities=False, no_network=True))


def relationships(archive, name):
    path = PurePosixPath(name)
    relname = str(path.parent / "_rels" / (path.name + ".rels"))
    if relname not in archive.namelist():
        return {}
    return {rel.get("Id"): (rel.get("Type").split("/")[-1],
                            posixpath.normpath(posixpath.join(str(path.parent), rel.get("Target"))).lstrip("/"))
            for rel in xml(archive, relname) if rel.get("TargetMode") != "External"}


def paragraphs(body):
    if body is None:
        return ""
    return "\n".join("".join(n.text or "" if n.tag == A+"t" else "\n"
                              for n in p.iter() if n.tag in (A+"t", A+"br"))
                     for p in body.findall(A+"p"))


def notes(archive, rels):
    for kind, name in rels.values():
        if kind == "notesSlide":
            for shape in xml(archive, name).iter(P+"sp"):
                ph = shape.find("./*/"+P+"nvPr/"+P+"ph")
                if ph is not None and ph.get("type") == "body":
                    return paragraphs(shape.find(P+"txBody"))
    return ""


def transition(slide):
    for t in slide.iter(P+"transition"):
        for effect in t:
            name = ET.QName(effect).localname
            if name in ("cut", "sndAc", "extLst"):
                continue
            kind = {"push":"Push", "cover":"Cover", "wipe":"Cover", "pull":"Push", "morph":"Smart animate"}.get(name, "Fade")
            duration = next((v for k,v in t.attrib.items() if k.endswith("}dur")), None)
            ms = int(duration) if duration and duration.isdigit() else {"fast":300, "slow":1000}.get(t.get("spd"), 500)
            direction = {"l":"Left", "r":"Right", "u":"Up", "d":"Down"}.get(effect.get("dir"), "Left")
            return dict(kind=kind, duration=max(1,min(10000,ms)), direction=direction)


def animations(slide):
    effects = {}
    for node in slide.iter(P+"cTn"):
        category = node.get("presetClass")
        if category not in ("entr","exit","emph"):
            continue
        targets = {x.get("spid") for x in node.iter(P+"spTgt")}
        if not targets:
            continue
        preset = node.get("presetID")
        kind = ("Pulse" if category == "emph" else
                {"1":"Appear","2":"Fly in"}.get(preset,"Fade in") if category == "entr" else
                {"1":"Disappear","2":"Fly out"}.get(preset,"Fade out"))
        durations = [int(x.get("dur")) for x in node.iter(P+"cTn") if (x.get("dur") or "").isdigit()]
        cond = node.find("./"+P+"stCondLst/"+P+"cond")
        delay = cond.get("delay","0") if cond is not None else "0"
        for target in targets:
            effect = dict(id=str(uuid.uuid4()), kind=kind, order=min(9999, 1+sum(map(len,effects.values()))),
                          start={"withEffect":"With previous","afterEffect":"After previous"}.get(node.get("nodeType"),"On click"),
                          duration=min(10000,max(1,max(durations,default=500))), delay=min(10000,int(delay)) if delay.isdigit() else 0)
            effects.setdefault(target,[]).append(effect)
    return effects


def slide_objects(shapes):
    def walk(node, ancestors):
        if node.tag == P+"grpSp":
            for child in node:
                if child.tag in SHAPES or ET.QName(child).localname == "AlternateContent":
                    yield from walk(child, ancestors+[node])
        else:
            yield node, ancestors
    for shape in shapes:
        yield from walk(shape, [])


def shape_identity(shape):
    prop = next(shape.iter(P+"cNvPr"),None)
    return (prop.get("id"), prop.get("name")) if prop is not None else (None,None)


def text_box(shape, ancestors, scale):
    """Use DrawingML layout when one native CreativeRoom text box can represent it."""
    body = shape.find(P+"txBody")
    if body is None:
        return None
    props = body.find(A+"bodyPr")
    xfrm = shape.find("./"+P+"spPr/"+A+"xfrm")
    if props is None or xfrm is None or props.get("vert","horz") != "horz" or props.get("rot","0") != "0":
        return None
    off, size = xfrm.find(A+"off"), xfrm.find(A+"ext")
    if off is None or size is None:
        return None
    x, y = int(off.get("x")), int(off.get("y"))
    w, h = int(size.get("cx")), int(size.get("cy"))
    left, right = (int(props.get(k,91440)) for k in ("lIns","rIns"))
    top, bottom = (int(props.get(k,45720)) for k in ("tIns","bIns"))
    x += left; y += top; w -= left+right; h -= top+bottom
    sy = scale
    transforms = [xfrm]
    for group in reversed(ancestors):
        g = group.find("./"+P+"grpSpPr/"+A+"xfrm")
        if g is None: continue
        transforms.append(g)
        offset, extent, inner, inner_extent = [g.find(A+k) for k in ("off","ext","chOff","chExt")]
        if any(v is None for v in (offset,extent,inner,inner_extent)): return None
        iw, ih = int(inner_extent.get("cx")), int(inner_extent.get("cy"))
        if iw <= 0 or ih <= 0: return None
        kx, ky = int(extent.get("cx"))/iw, int(extent.get("cy"))/ih
        x = int(offset.get("x")) + (x-int(inner.get("x")))*kx
        y = int(offset.get("y")) + (y-int(inner.get("y")))*ky
        w *= kx; h *= ky; sy *= ky
    if w <= 0 or h <= 0 or any(t.get("rot","0") != "0" or t.get("flipH","0") in ("1","true") or
                                t.get("flipV","0") in ("1","true") for t in transforms):
        return None

    runs, texts, alignments = [], [], set()
    position = 0
    for para in body.findall(A+"p"):
        pp = para.find(A+"pPr")
        if pp is not None and any(pp.find(A+k) is not None for k in ("buAutoNum","buChar","buBlip")):
            return None
        level = int(pp.get("lvl",0)) if pp is not None else 0
        inherited = body.find("./"+A+"lstStyle/"+A+f"lvl{level+1}pPr")
        if inherited is None: inherited = body.find("./"+A+"lstStyle/"+A+"defPPr")
        default_align = inherited.get("algn","l") if inherited is not None else "l"
        alignment = pp.get("algn",default_align) if pp is not None else default_align
        alignments.add(alignment)
        if texts:
            position += 1
        parts = []
        for child in para:
            if child.tag == A+"br":
                parts.append("\n"); position += 1; continue
            if child.tag not in (A+"r", A+"fld"): continue
            value = child.findtext(A+"t", "")
            length = len(value.encode("utf-16-le"))//2
            if not length: continue
            style = {}
            family = ink = None
            for rp in (inherited.find(A+"defRPr") if inherited is not None else None,
                       pp.find(A+"defRPr") if pp is not None else None, child.find(A+"rPr")):
                if rp is None: continue
                style.update(rp.attrib)
                latin = rp.find(A+"latin")
                if latin is not None: family = latin.get("typeface")
                fill = rp.find(A+"solidFill")
                if fill is not None:
                    rgb = fill.find(A+"srgbClr")
                    ink = rgb.get("val") if rgb is not None and not len(rgb) else None
            if not style.get("sz") or not family or family.startswith("+"): return None
            runs.append(dict(location=position, length=length, fontName=family,
                             size=max(1,min(2048,int(style["sz"])*127*sy)), color=ink,
                             systemBold=style.get("b") in ("1","true"), italic=style.get("i") in ("1","true"),
                             underline=int(style.get("u","none") != "none"), strike=int(style.get("strike","noStrike") != "noStrike"),
                             tracking=int(style.get("spc","0"))*127*sy))
            position += length
            parts.append(value)
        texts.append("".join(parts))
    if not runs or len(alignments) != 1: return None
    align = {"l":"left","r":"right","ctr":"center","just":"justified"}.get(alignments.pop())
    if align is None: return None
    first = runs[0]
    return layer("text", "Text", x*scale, y*scale, w*scale, h*scale, text="\n".join(texts),
                 fontName=first["fontName"], fill=first["color"], fontSize=first["size"], bold=first["systemBold"],
                 autoWidth=False, fixedTextHeight=True, textRuns=runs, typeSettings=dict(
                     tracking=0, lineHeight=0, alignment=align,
                     verticalAlignment={"ctr":"center","b":"bottom"}.get(props.get("anchor"),"top")))


def embedded_picture(archive, rels, shape, scale):
    """Keep supported picture bytes and transforms, including pixels outside the slide."""
    if shape.tag != P+"pic" or shape.find(P+"style") is not None:
        return None
    props, fill = shape.find(P+"spPr"), shape.find(P+"blipFill")
    if props is None or fill is None: return None
    if any(child.tag not in (A+"xfrm", A+"prstGeom") for child in props): return None
    geom = props.find(A+"prstGeom")
    if geom is not None and geom.get("prst") != "rect": return None
    blip = fill.find(A+"blip")
    stretch = fill.find("./"+A+"stretch/"+A+"fillRect")
    if blip is None or stretch is None or any(int(v) for v in stretch.attrib.values()): return None
    crop = fill.find(A+"srcRect")
    if crop is not None and any(int(v) for v in crop.attrib.values()): return None
    if any(child.tag != A+"alphaModFix" for child in blip): return None
    kind, path = rels.get(blip.get(R+"embed"), (None, ""))
    if kind != "image" or PurePosixPath(path).suffix.lower() not in (".png",".jpg",".jpeg"): return None
    transform = props.find(A+"xfrm")
    if transform is None: return None
    start, size = transform.find(A+"off"), transform.find(A+"ext")
    if start is None or size is None: return None
    rotation = (-int(transform.get("rot",0)) / 60000 + 180) % 360 - 180
    alpha = 1.0
    for effect in blip: alpha *= int(effect.get("amt",100000))/100000
    return layer("image", shape_identity(shape)[1] or "Picture",
                 int(start.get("x"))*scale, int(start.get("y"))*scale,
                 int(size.get("cx"))*scale, int(size.get("cy"))*scale,
                 rotation=rotation, flippedX=transform.get("flipH") in ("1","true"),
                 flippedY=transform.get("flipV") in ("1","true"), opacity=max(0,min(1,alpha)),
                 imageData=base64.b64encode(archive.read(path)).decode("ascii"))


def isolate_deck(source, output):
    """Master/background and individual shapes share the source layout, fonts and relationships."""
    plan = []
    with zipfile.ZipFile(source) as src, zipfile.ZipFile(output, "w", zipfile.ZIP_DEFLATED) as dest:
        main = "ppt/presentation.xml"
        mainrels = "ppt/_rels/presentation.xml.rels"
        presentation = xml(src, main)
        rels = xml(src, mainrels)
        types = xml(src, "[Content_Types].xml")
        slide_ids = presentation.find(P+"sldIdLst")
        links = relationships(src, main)
        sources = [links[n.get(R+"id")][1] for n in slide_ids]
        size = presentation.find(P+"sldSz")
        # Keep the same page coordinate scale as the rest of the app's PowerPoint exporter.
        scale = 1280 / max(int(size.get("cx")),int(size.get("cy")))
        page_size = (int(size.get("cx"))*scale, int(size.get("cy"))*scale)
        for n in list(slide_ids): slide_ids.remove(n)
        for rel in list(rels):
            if rel.get("Type").endswith("/slide"): rels.remove(rel)
        for info in src.infolist():
            if info.filename not in (main,mainrels,"[Content_Types].xml"):
                dest.writestr(info.filename,src.read(info))
        token = uuid.uuid4().hex
        serial = 0
        for source_path in sources:
            root = xml(src, source_path)
            content = root.find(P+"cSld")
            tree = content.find(P+"spTree")
            shapes = [s for s in tree if s.tag in SHAPES or ET.QName(s).localname == "AlternateContent"]
            slide_rels = relationships(src, source_path)
            source_part = PurePosixPath(source_path)
            rel_path = str(source_part.parent / "_rels" / (source_part.name + ".rels"))
            object_rels = xml(src, rel_path) if rel_path in src.namelist() else ET.Element(PKG+"Relationships")
            for rel in list(object_rels):
                if rel.get("Type").split("/")[-1] in ("notesSlide", "comments", "slide") or rel.get("TargetMode") == "External":
                    object_rels.remove(rel)
            rel_bytes = ET.tostring(object_rels)
            effects = animations(root)
            base = deepcopy(root)
            base.set("show","1")
            for n in list(base):
                if n.tag in (P+"timing",P+"transition") or ET.QName(n).localname == "AlternateContent": base.remove(n)
            base_tree = base.find(P+"cSld/"+P+"spTree")
            for n in list(base_tree):
                if n.tag not in (P+"nvGrpSpPr",P+"grpSpPr"): base_tree.remove(n)
            slide = dict(name=content.get("name"), visible=root.get("show","1") not in ("0","false"),
                         notes=notes(src,slide_rels), transition=transition(root), shapes=[])
            plan.append(slide)
            for shape, ancestors in [(None,[])]+list(slide_objects(shapes)):
                if shape is not None and not ancestors:
                    picture = embedded_picture(src, slide_rels, shape, scale)
                    if picture:
                        key, name = shape_identity(shape)
                        slide["shapes"].append(dict(name=name, groups=[], picture=picture, effects=effects.get(key,[])))
                        continue
                page = deepcopy(base)
                cs = page.find(P+"cSld")
                if shape is not None:
                    page.set("showMasterSp","0")
                    bg = cs.find(P+"bg")
                    if bg is not None: cs.remove(bg)
                    bg = ET.Element(P+"bg"); cs.insert(0,bg)
                    bgpr = ET.SubElement(bg,P+"bgPr")
                    ET.SubElement(ET.SubElement(bgpr,A+"solidFill"),A+"srgbClr",val=MARKER)
                    tree = cs.find(P+"spTree")
                    groups = []
                    for ancestor in ancestors:
                        # Copy only the group transform and nonvisual properties.
                        wrapper = ET.SubElement(tree, P+"grpSp", attrib=ancestor.attrib)
                        for prop in ancestor:
                            if prop.tag in (P+"nvGrpSpPr",P+"grpSpPr"): wrapper.append(deepcopy(prop))
                        tree = wrapper
                        key,name = shape_identity(ancestor)
                        groups.append(dict(key=key,name=name,effects=effects.get(key,[])))
                    tree.append(deepcopy(shape))
                    key,name = shape_identity(shape)
                    geom = shape.find("./"+P+"spPr/"+A+"prstGeom")
                    slide["shapes"].append(dict(name=name, groups=groups,
                        text=paragraphs(shape.find(P+"txBody")), box=text_box(shape, ancestors, scale),
                        geom=geom.get("prst") if geom is not None else None,
                        effects=effects.get(key,[])))
                serial += 1
                stem = f"cr{token}{serial}"
                path = str(PurePosixPath(source_path).parent / (stem+".xml"))
                dest.writestr(path,ET.tostring(page))
                dest.writestr(str(PurePosixPath(path).parent/"_rels"/(stem+".xml.rels")), rel_bytes)
                ET.SubElement(rels,PKG+"Relationship",Id=stem,Type=R[1:-1]+"/slide",Target=posixpath.relpath(path,"ppt"))
                ET.SubElement(slide_ids,P+"sldId",id=str(255+serial),attrib={R+"id":stem})
                ET.SubElement(types,TYPES+"Override",PartName="/"+path,ContentType="application/vnd.openxmlformats-officedocument.presentationml.slide+xml")
        for name, node in [(main,presentation),(mainrels,rels),("[Content_Types].xml",types)]:
            dest.writestr(name,ET.tostring(node))
    return plan, page_size


def group_shape(items, name, parent, effects=None):
    if not items:
        return []
    roots = [item for item in items if "parentID" not in item]
    if len(roots) == 1 and not (effects and roots[0].get("slideEffects")):
        root = roots[0]
        if parent: root["parentID"] = parent
        if name: root["name"] = name
        result = items
    else:
        x = min(o["x"] for o in roots); y = min(o["y"] for o in roots)
        right = max(o["x"]+o["width"] for o in roots); bottom = max(o["y"]+o["height"] for o in roots)
        root = layer("frame", name or "Group", x,y,right-x,bottom-y,
                     isGroup=True, frameFill=False, clipsContent=False)
        if parent: root["parentID"] = parent
        for o in roots:
            o["x"] -= x; o["y"] -= y; o["parentID"] = root["id"]
        result = [root]+items
    if effects: root["slideEffects"] = effects
    return result


def assemble_groups(entries, parent, depth=0):
    # Adjacent descendants of the same source group share a local coordinate system.
    result = []
    i = 0
    while i < len(entries):
        shape, objects = entries[i]
        if len(shape["groups"]) == depth:
            result.extend(group_shape(objects,shape["name"],parent,shape["effects"]))
            i += 1
            continue
        group = shape["groups"][depth]
        end = i+1
        while end < len(entries):
            chain = entries[end][0]["groups"]
            if len(chain) <= depth or chain[depth]["key"] != group["key"]: break
            end += 1
        children = assemble_groups(entries[i:end], None, depth+1)
        result.extend(group_shape(children,group["name"],parent,group["effects"]))
        i = end
    return result
