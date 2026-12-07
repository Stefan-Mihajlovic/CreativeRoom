# Vector Studio — local preview

Local experiment based on 84056eb. App version remains 0.1.5 (101). No commit or push is part of this change.

## Workspace and files

- Vector has a dedicated bottom toolbar with visible selection/direct selection, pen/pencil, shapes, text, Shape Builder, variable width, scissors, eraser, tracing, text along a path, artboard, hand and outline controls. Pathfinder, path operations and repeat/blend each have their own menu. Shapes share a current-shape button and a separate dropdown arrow, matching the standard toolbar. Menu triggers and tools share the same 36-point button surface, normalized icons and hover treatment. The strip adapts to two rows on narrower canvases.
- Point editing retains the contextual shelf above the main toolbar.
- New Vector documents use `.crvector` (`studio.creativeroom.vector`). Older Vector documents stored as `.creativeroom` still open. Save As uses the native Vector type.
- The empty inspector lists artboards and can focus them. Outline view is a view-only option in the bottom toolbar.

## Implemented operations

Vector tools exposes existing Shape Builder, variable width, scissors, eraser and live Pathfinder booleans. New operations have a preview, an original/result toggle and an atomic Apply:

- Offset closed paths (positive outset / negative inset), simplify, smooth, reverse, join endpoints and close paths.
- Compound paths with holes and release contours.
- Outline strokes, outline text, and divide overlapping closed shapes.
- Linear, radial and grid repeats; blend matching paths; shear.
- Black-and-white image tracing using Vision contours, preserving the source image.
- Single-line text along one continuous path as outlined glyphs, preserving source text and path.

Results are ordinary editable document objects; normal save, Undo/Redo, collaboration and SVG/PDF export use the existing document path. No editor-only metadata is required to render them.

## Intentional limits — not full Illustrator parity

- Repeats and blends are expanded objects, not live linked effects. Blends require matching contour/anchor topology and interpolate geometry, opacity and solid fill color.
- Simplify flattens curves within a tolerance; it does not fit new Bezier curves.
- Type along a path produces contours, not a live text-on-path object. It supports one line, uses the source layer paint, and does not preserve per-run text colors.
- Image trace is monochrome contour extraction, not full-color Image Trace or Live Paint.
- No CMYK/ICC/spot inks, overprint preview, separations or PDF/X prepress workflow has been added.
- Gradient meshes, envelope/perspective distortion, advanced art/pattern brushes, 3D effects and native AI/EPS round-trip remain unimplemented.
- Outline view shows geometry without effects or clipping, useful for inspecting paths.

## References

- Adobe Illustrator tools: https://helpx.adobe.com/illustrator/using/tools-in-illustrator.html
- Adobe Illustrator guide: https://helpx.adobe.com/illustrator/desktop.html
- Apple Vision contour detection: https://developer.apple.com/documentation/vision/vndetectcontoursrequest

## Validation

The VectorStudioTests suite covers file type recognition and save/reopen, compound holes, offset geometry, hierarchy-safe repeats, divide, blend, path joining, simplification, text on a path inside a rotated parent, contour tracing, arc-length sampling and Undo/Redo. The complete application suite is also run for this preview.

Verified: 203 tests, 3 skipped, 0 failures. Manual checks: dedicated Vector toolbar in one- and two-row layouts, direct Scissors activation and return to selection, Direct selection entering point editing, Offset path preview/apply and Undo in a temporary `.crvector` document. The toolbar-only follow-ups were compiled and checked in the QA app, including menu-button hover, opening/closing Pathfinder and changing the active shape through the shared shape picker.
