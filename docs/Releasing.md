# Publishing a CreativeRoom update

The app reads the `appcast.xml` asset on the latest stable [OptiFlowz/CreativeRoom release](https://github.com/OptiFlowz/CreativeRoom/releases/latest). Each enclosure points to a version-specific DMG. Sparkle verifies its Ed25519 signature with the public key embedded in CreativeRoom.

Build 128 and later use the OptiFlowz feed directly. Keep the former personal repository path vacant so GitHub can redirect earlier installations. Before announcing an update, check that both feed URLs serve the same build and that its signed DMG downloads from OptiFlowz.

## Prepare

1. Increase `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in `project.yml`, run `xcodegen generate` and commit the generated project and resolved dependencies with the release. Sparkle compares the numeric build.
2. Run `Scripts/build-document-importer.sh /absolute/path/to/import-helpers` on an Apple Silicon Mac and an Intel Mac with python.org Python 3.14. Collect both native helpers in the same output folder. Build the CreativeRoom scheme in Release for **Any Mac** with the Xcode build setting `CREATIVEROOM_IMPORT_HELPERS=/absolute/path/to/import-helpers`. Keep the resulting application bundle intact.
3. Use the Sparkle tools bundled with the pinned Swift package or the matching official Sparkle distribution. The release Mac needs the original signing key in the Keychain account `studio.creativeroom.editor`. Back it up securely outside the repository. A different private key cannot sign an update for existing installations.
4. Create a Python virtual environment and install `Scripts/dmg/requirements.txt`. Write the user-facing release notes to a plain-text file.

```sh
python Scripts/dmg/prepare-update.py /path/to/CreativeRoom.app notes.txt /path/to/new-release-dir --sparkle-bin /path/to/Sparkle/bin
```

For a build-only update, increase only `CURRENT_PROJECT_VERSION`, pass `--build-only` to the script, and publish under `v<marketing-version>-build.<build>`.

The script checks the embedded public key, builds and mounts the DMG, verifies the app, embeds the notes in the feed and verifies the enclosure signature and versioned URL.

## Publish

Use the public source tree for both the release build and its tag so users can obtain the corresponding GPL source. Push the release commit and use the corresponding release tag (normally `v<marketing-version>`). Create a **draft** GitHub release at that tag. Upload both files from the output directory, attach the notes, then publish it as the **latest stable release**. Keeping both assets in the draft makes the package and feed available together.

From a Mac with the previous release installed in Applications, choose **CreativeRoom → Check for Updates…**. Check the offered version, install it, confirm the new build in **About CreativeRoom**, then check again. Sparkle should report that the app is up to date.
