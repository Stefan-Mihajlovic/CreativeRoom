# Device model attribution

These artist-authored models depict real devices; they are not official Apple CAD assets.
All device models are licensed under Creative Commons Attribution 4.0:
https://creativecommons.org/licenses/by/4.0/

- **iPhone 15 Pro** by **Sketcher (@jnanbr07)**: https://sketchfab.com/3d-models/iphone-15-pro-9e045e469d514fea9dda2ccd161f5fa3
- **iPhone 17 Pro** by **Ranguel**: https://sketchfab.com/3d-models/iphone-17-pro-4541aa8a28324b33a2baaf81d263aaec
- **iPhone 17 Pro Max** by **MajdyModels (@MG990)**: https://sketchfab.com/3d-models/iphone-17-pro-max-87fc1df741384124a8ce0226d2b2058d

Source GLBs are redistributed by quentin-pla/phone-mockup-studio with separate model attribution in CREDITS.md. See manifest.json for pinned downloads and checksums. The 15 model's upstream filename says Pro Max, but its attribution identifies the source as iPhone 15 Pro; CreativeRoom uses the attributed title.

Adaptations by CreativeRoom: converted from GLB to USDZ; normalized coordinates and scale; remapped display UVs for replacement artwork; adapted glass and body materials for SceneKit. Original device geometry is preserved. Scene presets, lighting and screen artwork are separate CreativeRoom content. No code from the source application is incorporated.

When sharing rendered mockups, credit the model author and CC BY 4.0, link the source, and indicate changes. The studio's Model credits popover provides a copyable credit.

Apple and iPhone are trademarks of Apple Inc. No endorsement is implied.

- **iPad mini 6 (2021)** by **DatSketch**: https://sketchfab.com/3d-models/ipad-mini-6-2021-f363c2b1c74a462588db184bd4fb024e . CC BY 4.0. Redistributed by SceneView; attribution verified against assets/CREDITS.md at bdacb25e3a01fc0d6acaa0d7688f5277a4cdaa2e.
- **MacBook Pro M3 16-inch (2024)** by **jackbaeten**: https://sketchfab.com/3d-models/macbook-pro-m3-16-inch-2024-8e34fc2b303144f78490007d91ff57c4 . CC BY 4.0. Redistributed by dionisiusyose/macbook-web-landing; attribution verified against README at 1d05fd605ef409de36146fdfd6a06d77cc983065.
- **Studio Small 09 HDRI**, Poly Haven: https://polyhaven.com/a/studio_small_09 . CC0. https://polyhaven.com/license . Bundled 1K HDR from https://dl.polyhaven.org/file/ph-assets/HDRIs/hdr/1k/studio_small_09_1k.hdr .

PBR texture factors, packed channels and normal-map scale/transform are retained in material sidecars. Finish variants are CreativeRoom material adaptations, not manufacturer colorimetric measurements.

Packaging optimization: byte-identical material textures are shared between models, and eligible PNGs are stored as lossless WebP at their original dimensions. Device USDZ files retain their geometry and UVs, with redundant embedded texture payloads replaced by placeholders; the full-resolution material sidecars supply the rendered textures. ScannedStone keeps its original embedded maps.

- **MacBook Pro 13-inch (2020)** by **timblewee**: https://sketchfab.com/3d-models/macbook-pro-13-inch-2020-efab224280fd4c3993c808107f7c0b38 . CC BY 4.0. Redistributed by SceneView at the revision above. Adaptation also opens the original display around its hinge for screen replacement.

- **MacBookNeo** by **Ranguel**: https://sketchfab.com/3d-models/macbook-neo-f3dd26684f114b1baffd1b0800876627 . CC BY 4.0. Downloaded directly from Sketchfab.

- **GalaxyS26Ultra** by **Sagar Modi**: https://sketchfab.com/3d-models/samsung-s26-ultra-7ff228963ea446f39f46a5541f71e352 . CC BY 4.0. Downloaded directly from Sketchfab.

- **iPhoneDuo** by **PikkmeStudios**: https://sketchfab.com/3d-models/iphone-duo-3d-model-by-pikkme-studio-d2ca6bff92c141d1b1c5759b19d533e0 . CC BY 4.0. Downloaded directly from Sketchfab.

- **iMac2021** by **DatSketch**: https://sketchfab.com/3d-models/imac-2021-304cb06ffb554883a7a642b2b56754c1 . CC BY 4.0. Downloaded directly from Sketchfab.

- **ProDisplayXDR** by **CG Asura**: https://sketchfab.com/3d-models/apple-pro-display-xdr-d1df9f232006487c90be4adbf9e61bf4 . CC BY 4.0. Downloaded directly from Sketchfab.

Additional adaptations: the Duo source contains four copies; one open assembly is retained with its evaluated fold and a replacement display material. Pro Display XDR control guides and loose cables are omitted; a calibrated front display surface accepts artwork. MacBook Neo multi-material meshes are separated before screen UV projection; keycap seams are welded, its keyboard atlas is reprojected, and UV/normal interpolation is normalized for SceneKit. These are artist interpretations, not guaranteed manufacturer CAD dimensions.

New finish names referenced from https://www.apple.com/macbook-neo/specs/ and https://www.samsung.com/us/smartphones/galaxy-s26-ultra/ . Finish colors are approximations under studio lighting.

Photo plates are original AI-generated generic-device compositions, separate from the branded artist-model catalog. See PHOTO-SCENES.md. They do not use the Figma plugin's assets.

## Photographic scenes (November 2026)

The gallery uses nine licensed photographs, locally bundled for perspective-mapped design compositions. The original generated plates remain only for reopening legacy recipes. No network request is needed to render or export.

- **Stay in touch** — Shopify Photos, [source](https://www.shopify.com/stock-photos/photos/mobile-contact-us-form). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **In conversation** — Shopify Partners, [source](https://www.shopify.com/stock-photos/photos/businessmen-hold-blank-iphone). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **Rose studio** — Avelino Calvar Martinez, [source](https://www.shopify.com/stock-photos/photos/floating-mobile-phone-on-pink-surface). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **Saffron studio** — Avelino Calvar Martinez, [source](https://www.shopify.com/stock-photos/photos/yellow-background-with-a-mobile-floating). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **Walnut flat lay** — Tyler Lastovich, [source](https://www.shopify.com/stock-photos/photos/black-smartphone-displays-the-word-hello). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **At the desk** — Matthew Henry, [source](https://www.shopify.com/stock-photos/photos/macbook-air-on-desk). License: CC0-1.0. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **Golden hour café** — Patchanu Noree, [source](https://www.shopify.com/stock-photos/photos/laptop-computer-on-wooden-table). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **Coffee by the window** — Karan Thukral, [source](https://www.shopify.com/stock-photos/photos/laptop-coffee). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.
- **Midnight colour** — Matthew Henry, [source](https://www.shopify.com/stock-photos/photos/portrait-of-illuminated-laptop). License: Burst. Adaptation: calibrated screen replacement, optional cropping and colour adjustments.

Burst license: https://www.shopify.com/stock-photos/licenses/shopify-some-rights-reserved
CC0: https://creativecommons.org/publicdomain/zero/1.0/
Burst terms: https://www.shopify.com/stock-photos/legal/terms
Photo sources, native calibration coordinates and SHA-256 hashes are recorded in `photo-scenes.json`. Photos are not offered as standalone stock downloads. Do not imply endorsement by contributors.

Duo adaptation: separate inner/outer artwork material slots and planar UVs; rear display preserves its original mesh and camera cutout.

## Walnut material
American Walnut Veneer by Poly Haven — CC0. Diffuse, roughness and normal maps at 1K.
https://polyhaven.com/a/american_walnut_veneer
https://polyhaven.com/license

## Modern device photo plates

- **Citrus · iPhone 17** — Daniel Romero, [source](https://unsplash.com/photos/hand-holding-a-smartphone-with-a-grid-of-icons-QDPOqgwP9qc). [Unsplash License](https://unsplash.com/license). Adaptation: calibrated screen replacement and camera cutouts.
- **Graphite · iPhone 17 Pro** — Hudai Gayiran, [source](https://unsplash.com/photos/a-modern-smartphone-with-a-blank-white-screen-J5nqcKfrkpk). [Unsplash License](https://unsplash.com/license). Adaptation: calibrated screen replacement and camera cutouts.
- **Silver study · iPhone 15 Pro** — Mockupnest.com, [source](https://unsplash.com/photos/a-mockup-of-a-smartphone-with-a-blank-screen-wMNfU6oIGkk). [Unsplash License](https://unsplash.com/license). Adaptation: calibrated screen replacement and camera cutouts.
- **Titanium pair · iPhone 15 Pro** — Mockupnest.com, [source](https://unsplash.com/photos/an-iphone-with-a-white-back-and-a-black-back-FsHmmMgVfxU). [Unsplash License](https://unsplash.com/license). Adaptation: calibrated screen replacement and camera cutouts.
- **Quiet desk · iPhone 17 Pro Max** — Adrian Regeci, [source](https://unsplash.com/photos/smartphone-with-teal-striped-screen-and-white-wireless-earbuds-Mb3nHdUHv2o). [Unsplash License](https://unsplash.com/license). Adaptation: calibrated screen replacement and camera cutouts.
- **Launch day · Galaxy S26 Ultra** — Gavin Phillips, [source](https://unsplash.com/photos/hand-holding-a-smartphone-displaying-a-colorful-user-interface-7-OfZyW1nH8). [Unsplash License](https://unsplash.com/license). Adaptation: calibrated screen replacement and camera cutouts.

The iPhone studio plates are author-created product renders; the handheld and desk plates are photographs. Original plates are not offered as standalone stock downloads. Legacy Burst phone scenes remain bundled only to reopen saved documents.

## Scanned environment geometry

**Boulder 01** by Rico Cilliers / Poly Haven — [source](https://polyhaven.com/a/boulder_01), [CC0](https://creativecommons.org/publicdomain/zero/1.0/). Converted to USDZ, normalized, and darkened for the Basalt forms composition. 2K PBR texture maps.

## Studio surface scans

- [Plaster Stone Wall 01](https://polyhaven.com/a/plaster_stone_wall_01) by Charlotte Baglioni, Poly Haven, CC0.
- [Rough Linen](https://polyhaven.com/a/rough_linen) by colormass and Rico Cilliers, Poly Haven, CC0.

The sets use 1K diffuse, OpenGL normal and roughness maps. Diffuse maps were neutralized for studio palette tinting and the maps were JPEG-compressed.
