# CreativeRoom 0.1.5 — Figma workflow comparison

Build 101, 12 November 2026. This implements the twenty approved workflow areas. It is not a claim of complete parity with every Figma feature.

## Selection and canvas

1. **Nested selection:** click respects the current container; double-click/Enter descends; Shift–Enter ascends. Command-click deep-selects. Tab and Shift–Tab navigate siblings.
2. **Marquee:** hierarchy-aware selection, locked-layer exclusion, and modifier-based extension/deep selection. Existing behavior has regression coverage.
3. **Multi-selection resize:** resize selected roots together, with Shift proportions and Option center anchoring; child geometry follows the parent transform.
4. **Smart selection:** regular sibling arrangements expose center handles and gap controls. Drag to reorder, Command-drag to swap, mark individual items to duplicate/delete with gap-preserving reflow. Tidy up normalizes spacing. These controls apply to unlocked, unrotated siblings outside auto layout.
5. **Measurements:** Option-hover shows distances; Command–Option reaches nested targets.
6. **Locked layers:** Select layer in the context menu can explicitly select a locked layer without making it draggable.
7. **Selection commands:** inverse selection and matching type, fill, stroke, effects, text, font and component instance.
8. **Selection colors:** inspect and replace colors across selected fills/strokes, or select matching layers.
9. **Scale:** K scales geometry, typography, strokes and effects. The inspector includes a percentage and a nine-point anchor.
10. **Guides:** Shift–R toggles rulers; drag guides from rulers, Command-drag an existing guide, drag outside to remove. Guides snap movement and unrotated resizing. Frames support layout grids.
11. **Nudge:** small and large nudge distances are configurable in Settings.

## Design systems and rendering

12. **Booleans:** editable boolean groups preserve their source layers; canvas, hit testing and SVG export resolve the result.
13. **Masks:** vector and alpha mask groups with nested rendering and export support.
14. **Rich text:** formatting runs preserve mixed fonts, colors, tracking, underline and strikethrough. Native text formatting is available while editing; Command–Option–T opens the font panel.
15. **Styles:** reusable fill, text, effect and layout styles; applying, updating linked uses and detaching. Styles and variables can be exported/imported as `.crlibrary`.
16. **Variables:** collections, modes, aliases, Boolean visibility, String text, timing and easing values. Aliases are type-checked and cycle-checked. Library imports merge by stable IDs.
17. **Components:** exposed text, visibility and instance-swap properties, slots, nested instance refresh, overrides and swap-cycle protection.
18. **Prototype actions:** set variable, conditional destination, set mode, open link, scroll to layer and change component variant. Runtime state is separate from the saved design.
19. **Dev handoff:** ready status, notes, code URL, pinned measurements and version comparison.
20. **History:** named and automatic local checkpoints, before/after previews, layer-change counts and undoable restoration.

## Practical limits

- Libraries are shared through explicit export/import, not a cloud subscription that updates other files automatically.
- Version history is local to this Mac account, keyed by document identity; it is not cloud history or branching.
- Prototype conditions currently compare values for equality; this is not a general expression/programming editor. Scroll-to currently changes the scroll offset directly.
- Smart-selection grid reordering uses row-major slots; single rows/columns support moving marked items together. Arbitrary rotated/sheared arrangements do not expose smart-selection handles.
- Raster-only export formats preserve appearance rather than editable design-system metadata. Both collaboration participants should use 0.1.5 for the new document schema (21).

## Verification

Full suite: 191 tests, 3 opt-in benchmarks skipped, 0 failures. Universal Release build (arm64/x86_64), strict code-signature verification and DMG verification passed. Installed app was opened and About confirmed 0.1.5 (101).

Regression coverage includes nested selection, marquee modifiers, group scaling, guide snapping, smart reorder/reflow, variable modes/aliases, rich text, nested component swaps, boolean holes, mask rendering, style propagation, prototype runtime isolation, history and Undo/Redo. Three performance benchmarks are intentionally opt-in.

Manual checks used a disposable document: multi-selection handles, marked-item drag/duplicate/Undo, creating a variable collection, and side-by-side history previews. User design files were not modified by these checks.

Sources used for the comparison: [Figma selection](https://help.figma.com/hc/en-us/articles/360040449873-Select-layers-and-objects), [smart selection](https://help.figma.com/hc/en-us/articles/360040450233-Arrange-layers-with-Smart-selection), and the user's reference screenshots.
