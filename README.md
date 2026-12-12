# <img src="docs/creativeroom-icon.png" width="28" height="28" align="absmiddle" alt=""> CreativeRoom

**A local-first design studio for macOS by [OptiFlowz](https://optiflowz.com/).** Draw an interface, connect its screens into a prototype, or turn the same artwork into a slide deck. Each document keeps its pages, layers and imported media together on your Mac.

![CreativeRoom’s paper arch, Bézier ribbon and folding fan](CreativeRoom/StudioArt.xcassets/StudioScene.imageset/studio-scene.svg)

**[Download for macOS](https://github.com/OptiFlowz/CreativeRoom/releases/latest)** · [Editor guide](docs/Editor-guide.md) · [Build and contribute](CONTRIBUTING.md)

## Inside the studio

| Workspace | What you can do |
| --- | --- |
| Design | Build screens with frames, auto layout, components and variants. Wire up interactions and play the prototype. |
| Vector | Draw and edit Bézier paths, combine shapes and export artwork as SVG, PDF or PNG. |
| Slides | Lay out a deck, animate individual objects, present full screen and export to PowerPoint or PDF. |
| Mockup Studio | Place a design on a device, adjust its materials and lighting, then export the rendered scene. |
| Live collaboration | Invite another Mac into a document to edit together and leave comments on the canvas. |
| [Self-hosted server](Server/README.md) | Store projects on your own server and edit them together even when the author is offline. |

Drag a PDF, Word document, or PowerPoint deck onto the canvas, or choose **Open With → CreativeRoom** in Finder. Each page or slide becomes a frame with editable text and artwork where the file format allows. PDF import works out of the box. PowerPoint and legacy Office import use a local LibreOffice installation. DOCX can also use Microsoft Word to preserve its pagination.

Open the editable welcome design in **Getting Started** or explore the [Mobile UI Kit](Examples/Mobile%20UI%20Kit.creativeroom). The [editor guide](docs/Editor-guide.md) covers keyboard shortcuts, document formats, collaboration and export.

## Install and update

1. On a Mac running **macOS 15 or later**, download the DMG from [Releases](https://github.com/OptiFlowz/CreativeRoom/releases/latest).
2. Open the disk image, drag **CreativeRoom** to **Applications**, eject the image and launch the installed copy.
3. The community build uses a local signature. If macOS blocks the first launch, review the download source, then use **System Settings → Privacy & Security → Open Anyway** for CreativeRoom. [Apple’s guide](https://support.apple.com/en-us/102445)

Choose **CreativeRoom → Check for Updates…** inside the app. Sparkle shows the release notes and verifies the downloaded package before installation. Starting with version **0.1.7**, you can opt into automatic checks. Earlier versions need one manual installation.

## Development

CreativeRoom uses SwiftUI and AppKit, with a Metal canvas and a Rust helper for encrypted collaboration. Open the checked-in Xcode project to build the editor. For prerequisites, tests and pull requests, see [Contributing](CONTRIBUTING.md). Maintainers can follow the [release guide](docs/Releasing.md) to package an update.

## Credits

Device models, photo plates, fonts, icons and bundled libraries carry their own terms. See the [asset credits](CreativeRoom/MockupAssets/CREDITS.md), [font notices](CreativeRoom/StarterFonts) and [import library notices](CreativeRoom/FigmaResources).

## License

CreativeRoom’s original code is licensed under the [GNU General Public License, version 3](LICENSE) (GPL-3.0-only). When redistributing a build, provide its corresponding source under the same license. The public edition uses CreativeRoom’s native Core Image effects. Documents from earlier editions retain their saved shader parameters, and their previews can differ.
