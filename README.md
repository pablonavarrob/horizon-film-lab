![Horizon](Resources/icon-readme.png)

Horizon is a macOS app for turning camera scans of colour and black-and-white film negatives into positive photographs. Import a roll, balance its frames, and export with your own filenames and photographic metadata.

![Horizon editor showing a synthetic roll with Use originals and a white surround](Docs/editor.png)

[Roll chooser](Docs/welcome.png) · [Review grid](Docs/grid.png) · [Focus mode](Docs/focus.png) · [Compact workspace](Docs/compact.png)

The editor and grid examples use synthetic negatives generated from the photos in the repository’s [earlier editor](Resources/sample.png) and [grid](Resources/grid%20mode.png) screenshots. They illustrate the interface and workflow. They cannot establish colour accuracy.

## Requirements and formats

Horizon runs on **macOS 14 or later**. Building from source requires an installed Swift toolchain from Xcode or Command Line Tools. There are no third-party Swift package dependencies.

| Area | Supported workflow |
| --- | --- |
| Capture files | 8-bit or 16-bit TIFF and PNG, plus camera RAW supported by the installed Apple decoder |
| Capture arrangement | One capture per frame, or three RGB captures per frame |
| Film | Colour negative or black-and-white negative |
| App exports | 16-bit TIFF, JPEG, or both, rendered to sRGB |

RAW is demosaiced in memory through Apple's Core Image decoder and enters the same inversion path as TIFF. Optional decoder enhancements are disabled, including exposure compensation, tone mapping, sharpening, noise reduction, and lens correction. Apple's required demosaicing, camera-to-RGB conversion, and camera white point remain part of decoding. Horizon never writes a debayered TIFF. Choose **Use originals** during import to skip writing inverted masters too. Camera and file support depend on macOS. For bitmap captures, 16-bit files retain more density precision than 8-bit files.

## Start a roll

1. Drop a capture folder onto Horizon, or choose **File → Import Roll…** (⌘N).
2. Check capture arrangement, film type and frame count. Choose **Use originals** to avoid intermediate TIFFs or **Cache inverted TIFFs** for faster reopening. Add roll metadata, then choose **Import Roll**.
3. Choose a print model under **Settings → Print Emulation**, adjust the photographs, and compare frames in **View → Review Grid**.
4. Choose **Export Frame** (⌘E) or **Export All** (⇧⌘E). Select a destination and check the example filenames. **Change…** switches locations while keeping your choices. After export, **Show Exports** opens the output folder in Finder.

Reopen a saved roll from **Recent orders**, **File → Open Recent** or **Open Roll…** (⌘O). Horizon checks the saved roll against its sources. Choose **Clear…** beside Recent orders and confirm **Clear List** to forget the folders. Your scans, edits and metadata stay in place.

The [workflow guide](WORKFLOW_GUIDE.md) covers the controls, metadata, print settings, border checks and export tokens. Read the [engineering review](REVIEW.md) for the code findings, measured timings and test coverage.

## At the console

Use **Frame** to grade a single photograph or **Grid** (⌘G) to compare 6, 8 or 12 at a time. Click a thumbnail to select it. Double-click a grid frame to open it. The header’s folder menu holds the roll actions. Click the roll title to edit settings.

- **F** hides the controls and filmstrip for a larger view. Press **F** again or **Esc** to restore them. Hold **B** or **Before** to see the selected photograph without corrections.
- The four printer lights adjust cyan, magenta, yellow and density. Click a signed value to zero just that light. Colour and tone each have an undoable **Reset**.
- The preview, filmstrip and grid use a fixed white surround for judging highlights. It stays white in Focus mode and in macOS dark appearance. The surround is outside the scan and never appears in exported files.

## Working without intermediate TIFFs

Choose **Storage → Use originals** in the import sheet. For an existing roll, choose **File → Roll Settings… → Use originals**, save, then **Settings → Re-invert Whole Roll**. The storage indicator at the bottom shows the applied mode.

| Storage | Saved beside the scans | Trade-off |
| --- | --- | --- |
| Use originals | Small JSON files for measurements, settings, metadata and edits | Keep the captures and any flat field available. Reopening and some exports repeat the decode. |
| Cache inverted TIFFs | The same roll data plus an uncompressed 16-bit RGB master for each frame | Faster reopening and offline access when the complete cache is available. About 6 bytes per pixel plus TIFF headers. |

The first import defaults to **Cache inverted TIFFs**. The editor remembers the storage choice from the most recent new import. Saved rolls keep their own setting. Switching to **Use originals** leaves any earlier cache files untouched. Keep the JSON files, the scans and any flat-field reference together. Moving or modifying a scan can require a whole-roll rebuild.

Both modes use the same quantized Cineon data, metering grid, grade and crop. A 36-frame roll at 24 megapixels per frame avoids roughly 5.2 GB of intermediate TIFFs with **Use originals**. Import builds previews directly from memory. In originals mode, full-size frames retained after import have a separate memory allowance of one twelfth of physical RAM, capped at 1.5 GiB. When a frame is unavailable in memory, Horizon recreates it from its captures and saved film base. Previews and temporary processing buffers use additional memory.

## Image processing and print emulation

```text
TIFF / PNG / in-memory RAW decode
  → negative inversion and film-base subtraction
  → 16-bit Cineon codes in memory or in a cached master
  → frame levels, exposure, colour balance, and tone adjustments
  → built-in RA-4 model, one .cube LUT, or one ICC print profile
  → sRGB output
```

**Exposure and colour adjustments happen before print emulation.** Editing re-renders an in-memory preview. The original capture stays unchanged. Choose one print model at a time. The built-in RA-4 approximation keeps a neutral midpoint with cooler shadows and warmer highlights. [Compare the three contrast settings](Docs/print-response.svg).

## Where your work lives

Horizon leaves the captures under their original names and saves a workspace inside the same folder.

| Path inside the capture folder | Contents |
| --- | --- |
| `Horizon/metadata.json` | Photographic roll metadata |
| `Horizon/edits.json` | Frame adjustments |
| `Horizon/session.json` | Saved capture recipe, border measurements, and carrier choice |
| `Horizon/cache/` | Optional inverted TIFF masters and cache manifest |
| `Horizon/debug/borders/` | Requested diagnostic reports |

Keep the workspace with the original captures when moving or backing up a roll. Existing rolls using a `Frontier/` workspace continue to use it. Cache checks detect incomplete masters and changed sources or inversion settings. Horizon reports failed saves and preserves unreadable edit and metadata files.

## Build and checks

Build and open the app from the repository folder.

```sh
./make-app.sh
open Horizon.app
```

The build uses the installed toolchain and produces `Horizon.app` beside the source. The script signs and verifies the local bundle with an ad hoc signature. Distribution with Developer ID and notarization is separate. `SDKROOT` can select an installed macOS SDK when needed. The script cleans its temporary build and compiler caches and may regenerate the app icon from the included source image.

The [wordmark and film strip](Sources/horizon/HorizonMark.swift) are drawn in SwiftUI. The [artwork exporter](Tools/RenderArtwork.swift) uses the same shapes for the transparent wordmark, README banner and 1,024-pixel icon. If you change the artwork, regenerate the images before building.

```sh
mkdir -p .build
swiftc Sources/horizon/Chrome.swift Sources/horizon/HorizonMark.swift Tools/RenderArtwork.swift -o .build/RenderArtwork
.build/RenderArtwork
```

The regression suite and numerical checks use generated inputs.

```sh
./Tests/run-invert-edge-tests.sh
./Horizon.app/Contents/MacOS/Horizon --check-grade
```

The regression runner generates its own captures and removes its temporary directory on exit. Include packaged-app checks by setting `HORIZON_TEST_CLI` to the path of the built executable. The separate RAW test generates a Bayer DNG and needs a working Core Image renderer.

```sh
HORIZON_TEST_CLI="$PWD/Horizon.app/Contents/MacOS/Horizon" ./Tests/run-invert-edge-tests.sh
./Tests/run-invert-edge-tests.sh --raw-only
./Tests/benchmark.sh --compare 76da222 4500 3000 5
./Tests/benchmark.sh --memory
```

## Command-line use

After building, run the packaged executable from the repository. Replace the example paths and frame name with your own. The destination folder must already exist.

```sh
horizon="./Horizon.app/Contents/MacOS/Horizon"
"$horizon" --invert "/path/to/scans" --no-cache
"$horizon" --render "/path/to/scans" "/path/to/prints/scan01.tif" --only scan01 --crop
"$horizon" --render "/path/to/scans" "/path/to/prints/proof.jpg" --only scan01 --max-edge 1400 --print-contrast calmer
"$horizon" --help
```

Use `--cache-masters` to switch back to disk caching. Use `--auto-lcc` to return to automatic flat-field detection, or `--lcc DIR` to choose a directory of references. Without a storage flag, inversion follows the saved setting and defaults to caching on a fresh roll. New rolls share the editor’s workspace. Older command-line sessions beside `.cache` still open in place.

Inversion keeps saved film and border choices when the corresponding flags are omitted. Use `--colour` to return a colour-capable roll to colour after `--mono`. Use `--border` to restore automatic border detection after `--no-border`.

Rendering the roll folder uses saved edits, geometry, film type and photographic metadata. Specify a print model or curve options to match non-default editor preferences. Headless rendering starts with built-in RA-4 and Normal contrast. `--only` takes the frame stem without its extension. For labelled three-shot groups, omit the channel suffix too. `--max-edge` limits the longest side using integer box reduction. The result can be smaller than the limit.

## Current limits

- Camera support depends on the macOS RAW decoder. Testing so far covers a generated Bayer DNG.
- Carrier handling remains Beta. Its automated coverage is synthetic. Moving or inconsistent carrier geometry can leave the ordinary detector unchanged. Real-roll quality still needs review.
- The screenshots use offscreen renders. Selected controls were exercised in a temporary macOS window. A complete interactive pass with real scans remains outstanding.
- Open-roll previews remain in memory, so unusually large rolls can use substantial RAM.

![Comparison with a real Frontier scan, from Malvarrosa Film Lab in Valencia](Resources/comparison.png)
