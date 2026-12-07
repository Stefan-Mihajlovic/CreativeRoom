# Contributing to CreativeRoom

## Build on a Mac

Use Xcode 27, the Xcode command-line tools and Rust installed through rustup. Install both Rust targets for a universal release.

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
open CreativeRoom.xcodeproj
```

Select the **CreativeRoom** scheme and **My Mac**, then press **⌘R**. Xcode resolves the pinned Swift packages and builds the peer helper using Cargo.lock. End users only need the application.

When adding targets, dependencies or files, edit `project.yml`, run `xcodegen generate` and include the regenerated Xcode project with the change.

## Check a change

Run the CreativeRoom scheme’s tests with **⌘U** or use the command below. For canvas performance measurements, use the procedure in the [editor guide](docs/Editor-guide.md).

```sh
xcodebuild test -scheme CreativeRoom -destination 'platform=macOS' CREATIVEROOM_BUNDLE_SUFFIX=.tests
```

For a local Release installation, save your work, quit CreativeRoom and run `Scripts/install-macos.sh`. It verifies the bundle, replaces the shared copy in `/Applications` and cleans obsolete app copies.

The optional bundle suffix gives the test host its own identity so it can launch while the installed editor is open.

## Report an issue or send a pull request

Include the app version, macOS version, steps to reproduce and what you expected to see. For rendering issues, attach a small example document you can share. Remove private project content and live collaboration invite links before uploading.

For a pull request, describe the user-visible change and how you tested it. Add a before-and-after image for an interface change. Include the source and license of any new third-party asset.
