"""Translate the PDF display list into CreativeRoom layers in paint order."""
import base64
import ctypes as C
import io
import math
import uuid

from PIL import ImageChops, ImageFilter, ImageStat

import pypdfium2 as pdf
import pypdfium2.raw as raw


def layer(kind, name, x, y, width, height, **properties):
    result = dict(id=str(uuid.uuid4()), kind=kind, name=name, x=x, y=y,
                  width=max(0.01, width), height=max(0.01, height), fill="000000",
                  stroke="000000", strokeWidth=0, corner=0, opacity=1, text="",
                  fontSize=12, bold=False, visible=True, locked=False, points=[])
    result.update(properties)
    return result


def color(obj, getter):
    rgba = [C.c_uint() for _ in range(4)]
    if getter(obj, *(C.byref(n) for n in rgba)):
        return "".join(f"{n.value:02X}" for n in rgba[:3]), rgba[3].value / 255
    return None


def bounds(points):
    xs, ys = zip(*points)
    return min(xs), min(ys), max(xs), max(ys)


class PDFLayers:
    def __init__(self, page, editable_lines=False):
        self.page = page
        self.width, self.height = page.get_size()
        left, bottom, right, top = page.get_bbox()
        self.canvas = {
            0: pdf.PdfMatrix(1, 0, 0, -1, -left, top),
            90: pdf.PdfMatrix(0, 1, 1, 0, -bottom, -left),
            180: pdf.PdfMatrix(-1, 0, 0, 1, right, -bottom),
            270: pdf.PdfMatrix(0, -1, -1, 0, top, right),
        }[page.get_rotation()]
        self.textpage = page.get_textpage()
        self.origins = self._character_origins() if editable_lines else None

    def _character_origins(self):
        # Text objects can contain custom advances (justification, kerning and tabs).
        # PDFium returns character origins in page coordinates, including form matrices.
        result = {}
        for index in range(self.textpage.count_chars()):
            obj = raw.FPDFText_GetTextObject(self.textpage, index)
            if not obj:
                continue
            x, y = C.c_double(), C.c_double()
            code = raw.FPDFText_GetUnicode(self.textpage, index)
            if code > 0x10ffff or not raw.FPDFText_GetCharOrigin(self.textpage, index, C.byref(x), C.byref(y)):
                continue
            key = C.cast(obj, C.c_void_p).value
            result.setdefault(key, []).append((chr(code), *self.canvas.on_point(x.value, y.value)))
        return result

    def read(self):
        try:
            items = self._objects(None, self.canvas)
            return join_text_lines(items) if self.origins is not None else items
        finally:
            self.textpage.close()

    def _objects(self, form, parent):
        objects = list(self.page.get_objects(max_depth=1, form=form, textpage=self.textpage))
        active = []
        for obj in objects:
            flag = C.c_int()
            if raw.FPDFPageObj_GetIsActive(obj, C.byref(flag)) and flag.value:
                active.append(obj)
                raw.FPDFPageObj_SetIsActive(obj, 0)
        result = []
        try:
            for obj in active:
                raw.FPDFPageObj_SetIsActive(obj, 1)
                matrix = obj.get_matrix().multiply(parent)
                if obj.type == raw.FPDF_PAGEOBJ_FORM:
                    result.extend(self._objects(obj, matrix))
                else:
                    item = None
                    if obj.type == raw.FPDF_PAGEOBJ_TEXT:
                        try:
                            item = self._text(obj, matrix, parent)
                        except pdf.PdfiumError:
                            pass
                    elif obj.type == raw.FPDF_PAGEOBJ_PATH:
                        item = self._path(obj, matrix)
                    if item is None:
                        item = self._image(obj, parent)
                    if item:
                        result.append(item)
                raw.FPDFPageObj_SetIsActive(obj, 0)
        finally:
            for obj in active:
                raw.FPDFPageObj_SetIsActive(obj, 1)
        return result

    def _text(self, obj, matrix, parent):
        if raw.FPDFTextObj_GetTextRenderMode(obj) == 3:
            return {}
        text = obj.extract().rstrip("\x00")
        if not text.strip():
            return None if not text else {}
        ink = color(obj, raw.FPDFPageObj_GetFillColor)
        if not ink:
            return None
        font = obj.get_font()
        size = max(1, min(2048, obj.get_font_size() * math.hypot(matrix.c, matrix.d)))
        # The text matrix origin is the baseline. Font ascent positions the editable box.
        angle = math.atan2(matrix.b, matrix.a)
        # PDFium's quad is already in the parent coordinate space.
        quad = obj.get_quad_points()
        projected = [parent.on_point(*p) for p in quad]
        direction = (math.cos(angle), math.sin(angle))
        extents = [x * direction[0] + y * direction[1] for x, y in projected]
        width = max(size * 0.25, max(extents) - min(extents) + size * 0.10)
        height = size * 1.22
        dx, dy = width / 2, height / 2 - size * 0.93
        cx = matrix.e + dx * math.cos(angle) - dy * math.sin(angle)
        cy = matrix.f + dx * math.sin(angle) + dy * math.cos(angle)
        name = font.get_base_name().split("+")[-1]
        item = layer("text", text.strip()[:80], cx-width/2, cy-height/2, width, height,
                     text=text, fontName=name or font.get_family_name(), fontSize=size,
                     bold=(font.get_weight() or 0) >= 600 or "bold" in name.lower(),
                     autoWidth=True, fill=ink[0], opacity=ink[1], rotation=-math.degrees(angle))

        if self.origins is not None:
            chars = self.origins.get(C.cast(obj.raw, C.c_void_p).value, [])
            positions = []
            cursor = offset = 0
            for char, x, y in chars:
                # Extraction can add spaces with no counterpart in the display list.
                if cursor >= len(text):
                    break
                while cursor < len(text) and text[cursor].isspace() and char != text[cursor]:
                    cursor += 1
                    offset += 1
                if cursor >= len(text) or char != text[cursor]:
                    break
                distance = (x - matrix.e) * direction[0] + (y - matrix.f) * direction[1]
                positions.append([offset, distance])
                offset += 2 if ord(char) > 0xffff else 1
                cursor += 1
            stroke = C.c_float()
            if (raw.FPDFTextObj_GetTextRenderMode(obj) == 2 and raw.FPDFPageObj_GetStrokeWidth(obj, C.byref(stroke))
                    and color(obj, raw.FPDFPageObj_GetStrokeColor) == ink):
                item["_pen"] = stroke.value
                item["_stroke"] = -100 * self._text_stroke(obj) * math.hypot(parent.a, parent.b) / size
            item["_layout"] = dict(x=matrix.e, y=matrix.f, positions=positions)
            item["_end"] = max(extents) - matrix.e * direction[0] - matrix.f * direction[1]
        return item

    def _text_stroke(self, obj):
        # PDFium exposes the pen width before the graphics-state transform, while
        # the text matrix already includes it. Measure the extra ink in object
        # coordinates so text and pen transforms can differ (e.g. Quartz PDFs).
        left, bottom, right, top = obj.get_bounds()
        scale = min(8, 1200 / max(right - left, top - bottom, 1))
        def alpha():
            handle = raw.FPDFTextObj_GetRenderedBitmap(self.page.pdf, self.page, obj, scale)
            if not handle:
                return None
            # getchannel copies the alpha mask; the PDFium-owned buffer then expires.
            return pdf.PdfBitmap.from_raw(handle).to_pil().convert("RGBA").getchannel("A")
        painted = alpha()
        if painted is None or not raw.FPDFTextObj_SetTextRenderMode(obj, 0):
            return 0
        try:
            filled = alpha()
        finally:
            raw.FPDFTextObj_SetTextRenderMode(obj, 2)
        if filled is None or painted.size != filled.size:
            return 0
        extra = ImageStat.Stat(ImageChops.subtract(painted, filled)).sum[0]
        square = filled.filter(ImageFilter.MaxFilter(3))
        # One-pixel dilation changes the filled area in proportion to the perimeter.
        ring = ImageStat.Stat(ImageChops.subtract(square, filled)).sum[0]
        return 2 * extra / (scale * ring) if ring else 0

    def _path(self, obj, matrix):
        fill_mode, stroked = C.c_int(), C.c_int()
        raw.FPDFPath_GetDrawMode(obj, C.byref(fill_mode), C.byref(stroked))
        fill = color(obj, raw.FPDFPageObj_GetFillColor) if fill_mode.value else None
        stroke = color(obj, raw.FPDFPageObj_GetStrokeColor) if stroked.value else None
        if not fill and not stroke:
            return None
        contours, curve, points = [], [], []
        for i in range(raw.FPDFPath_CountSegments(obj)):
            segment = raw.FPDFPath_GetPathSegment(obj, i)
            x, y = C.c_float(), C.c_float()
            if not raw.FPDFPathSegment_GetPoint(segment, C.byref(x), C.byref(y)):
                return None
            point = matrix.on_point(x.value, y.value)
            points.append(point)
            kind = raw.FPDFPathSegment_GetType(segment)
            if kind == raw.FPDF_SEGMENT_MOVETO:
                contours.append(dict(start=point, edges=[], closed=False))
                previous = point
            elif not contours:
                return None
            elif kind == raw.FPDF_SEGMENT_LINETO:
                contours[-1]["edges"].append((previous, point, point))
                previous = point
            elif kind == raw.FPDF_SEGMENT_BEZIERTO:
                curve.append(point)
                if len(curve) == 3:
                    contours[-1]["edges"].append(tuple(curve))
                    curve = []
                    previous = point
            if raw.FPDFPathSegment_GetClose(segment) and contours:
                contours[-1]["closed"] = True
        if not points or not any(c["edges"] for c in contours):
            return {}
        x, y, right, bottom = bounds(points)
        width, height = max(0.01, right-x), max(0.01, bottom-y)
        def normalized(p):
            return [(p[0]-x)/width, (p[1]-y)/height]
        geometry = [dict(start=normalized(c["start"]), closed=c["closed"],
                         edges=[dict(control1=normalized(a), control2=normalized(b), to=normalized(end))
                                for a, b, end in c["edges"]]) for c in contours]
        pen_width = C.c_float()
        raw.FPDFPageObj_GetStrokeWidth(obj, C.byref(pen_width))
        item = layer("pen", "Path", x, y, width, height, contours=geometry,
                     closedPath=bool(fill_mode.value or all(c["closed"] for c in contours)),
                     noFill=not bool(fill), fill=fill[0] if fill else "000000",
                     opacity=(fill or stroke)[1], stroke=stroke[0] if stroke else "000000",
                     strokeWidth=pen_width.value * math.hypot(matrix.a, matrix.b) if stroke else 0)
        corners = {(round(px, 3), round(py, 3)) for px, py in points}
        axis_aligned = all(abs(a[0]-b[0]) < 0.001 or abs(a[1]-b[1]) < 0.001
                           for a,b in zip(points, points[1:] + points[:1]))
        if (len(contours) == 1 and (fill or contours[0]["closed"]) and axis_aligned
                and len(corners) == 4 and len({p[0] for p in corners}) == len({p[1] for p in corners}) == 2):
            item.update(kind="rectangle", name="Rectangle")
            del item["contours"]
        return item

    def _image(self, obj, parent):
        x, y, right, bottom = parent.on_rect(*obj.get_bounds())
        x, y = max(0, math.floor(x)), max(0, math.floor(y))
        right, bottom = min(self.width, math.ceil(right)), min(self.height, math.ceil(bottom))
        if right <= x or bottom <= y:
            return None
        scale = min(2, 4096/max(self.width, self.height))
        bitmap = self.page.render(scale=scale, crop=(x, self.height-bottom, self.width-right, y),
                                  fill_color=(0, 0, 0, 0), draw_annots=False)
        try:
            image = bitmap.to_pil().convert("RGBA")
            if not image.getbbox():
                return None
            out = io.BytesIO()
            image.save(out, format="PNG")
        finally:
            bitmap.close()
        return layer("image", "Image", x, y, right-x, bottom-y,
                     imageData=base64.b64encode(out.getvalue()).decode("ascii"))


def join_text_lines(items):
    """Join consecutive, equally styled spans on a baseline without crossing columns or artwork."""
    result = []
    for item in items:
        previous = result[-1] if result else {}
        if "_layout" in previous and "_layout" in item and all(
                previous.get(key) == item.get(key) for key in ("fontName", "fill", "opacity", "bold", "_pen")
        ) and abs(previous["fontSize"] - item["fontSize"]) < 0.01 and abs(previous["rotation"] - item["rotation"]) < 0.01:
            a, b = previous["_layout"], item["_layout"]
            angle = math.radians(-previous["rotation"])
            dx, dy = b["x"] - a["x"], b["y"] - a["y"]
            along = dx * math.cos(angle) + dy * math.sin(angle)
            across = dy * math.cos(angle) - dx * math.sin(angle)
            gap = along - previous["_end"]
            size = item["fontSize"]
            if along > 0 and abs(across) < max(0.05, size * 0.015) and -size * 0.25 <= gap <= size * 0.65:
                spacer = " " if gap > size * 0.24 and not (previous["text"][-1].isspace() or item["text"][0].isspace()) else ""
                prefix = previous["text"] + spacer
                offset = len(prefix.encode("utf-16-le")) // 2
                a["positions"].extend([offset + idx, along + pos] for idx, pos in b["positions"])
                previous["text"] = prefix + item["text"]
                previous["name"] = previous["text"].strip()[:80]
                previous["_end"] = along + item["_end"]
                previous["width"] = max(previous["width"], along + item["width"])
                continue
        result.append(item)
    for item in result:
        if "_layout" in item:
            item.pop("_end")
            item.pop("_pen", None)
            geometry = item["_layout"]
            geometry["stroke"] = item.pop("_stroke", 0)
            geometry["positions"] = [dict(offset=offset, x=x) for offset, x in geometry["positions"]]
    return result
