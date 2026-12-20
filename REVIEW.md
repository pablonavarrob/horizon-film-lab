# Horizon Film Lab engineering review

Reviewed the macOS application at [76da222](https://github.com/pablonavarrob/horizon-film-lab/commit/76da222fea4465c4814c0748de141dc0798e9d21) against this working tree. All test captures were generated locally. No additional packages, cloud services or private photographs were used.

## Findings and changes

| Priority | Finding | Change and verification |
| --- | --- | --- |
| High | The RAW bitmap renderer could return without writing any pixels. This reproduced as a silent black result in a restricted graphics environment. | [CaptureDecoder](Sources/horizon/CaptureDecoder.swift) waits for a throwing Core Image task and checks for written pixels. A synthetic Bayer DNG verifies orientation, channel extraction, both storage modes and export on macOS. |
| High | A stale or interrupted inversion could leave files from a different recipe available on disk. A changed selection of local flat fields could go unnoticed. | [RollInversion](Sources/horizon/RollInversion.swift) tracks the applied reference set and pending settings. [CacheManifest](Sources/horizon/CacheManifest.swift) checks completion, dimensions, sources and the inversion identifier shared by each new manifest and session. Older offline rolls retain a restricted compatibility path. |
| High | A file created between validation and export could be overwritten. Putting finished TIFFs alongside negatives also changed the next import. | [ExportNaming](Sources/horizon/ExportNaming.swift) checks the batch first. [ImageExport](Sources/horizon/ImageExport.swift) finishes each file under a temporary name and publishes it with an exclusive rename on supported filesystems. |
| High | Decoding and inverting every capture, writing every master, then reading it back for a preview imposed an avoidable round trip. | [FrameSource](Sources/horizon/FrameSource.swift) and [CineonImage](Sources/horizon/CineonImage.swift) share the same RGB16 representation across disk and memory. Import can hand previews straight to the editor. |
| Medium | Built-in print rendering repeated nonlinear calculations for each pixel. TIFF plus JPEG repeated the full render. | [PrintRenderer](Sources/horizon/PrintRenderer.swift) evaluates a table of the 65,536 possible input values per channel. [RollExport](Sources/horizon/RollExport.swift) snapshots settings, renders once and writes both formats from the same oriented image. |
| Medium | Repeated edits, scope changes and background work could compete for CPU or publish late results. | [FrameItem](Sources/horizon/FrameItem.swift) prioritizes the selection, limits concurrent renders, rejects stale results and computes only the displayed scope. Switching scopes reuses the displayed image. |
| Medium | Roll-wide pixel insets made measurements inconsistent across different scan sizes. Copying a grade could rotate the receiving frame. | [RollSession](Sources/horizon/RollSession.swift) groups measurement masks by dimensions. [RollEditing](Sources/horizon/RollEditing.swift) keeps the receiving orientation for Hold and Paste. Preview and cropped export use the same exposure measurements. |
| Medium | Re-inverting a single frame reopened the roll and discarded the other previews and Undo history. | [RollStore](Sources/horizon/App.swift) replaces just the selected frame if the other metering masks are unchanged. Tests check the same previews, selection, Undo, Before mode and retained byte count. |
| Medium | A failed RGB flat-field grouping could silently average incomplete channel references. A roll could show a newly selected reference while exporting with the old one. | Flat-field choices are tracked as pending and applied on successful re-inversion. Single white-light references and complete RGB sets are supported. |
| Medium | Camera grouping mistakes surfaced late. Menu state and the actual print transform could diverge. | [CaptureGrouping](Sources/horizon/CaptureGrouping.swift) validates labelled triples, duplicate names and unlabelled ordering in both the sheet and the importer. [PrintControls](Sources/horizon/PrintControls.swift) uses a single print selection. [AppMenus](Sources/horizon/AppMenus.swift) reflects the loaded transform and disables unavailable actions. |
| Medium | Every density press synchronously read and rewrote edits on the main thread. Closing an unchanged roll could rewrite the last backup. | The editor [saves snapshots](Sources/horizon/RollPersistence.swift) on a serial queue, combines changes during a save, preserves unreadable files and waits for outstanding edits before switching rolls or quitting. A failed save leaves a visible warning and can be retried. |
| Medium | Some saved command-line choices had no way to switch back. | The [CLI](Sources/horizon/CLI.swift) preserves omitted settings. Use `--colour` or `--border` to reverse `--mono` or `--no-border`. Use `--auto-lcc` and `--cache-masters` to restore automatic flat fields and disk caching. |
| Maintenance | Large files mixed interface state, low-level pixel operations, workflow and diagnostics. | The entry point creates the window. The menu controller, capture decoder, calibration, frame source, inversion, metering, renderer, export and diagnostics have distinct files. The remaining large class is the main-actor roll store. |

## Editor and roll workflow

[Compare the previous and current editors on the same frame](Docs/editor-comparison.jpg). Horizon’s three slanted stripes and italic wordmark appear on the roll chooser, toolbar and sheets. The Dock icon uses the stripes on a teal face with a silver rim. The console keeps its turquoise header, raised silver keys, pale yellow selections and green Start key. Tahoma labels and recessed fields follow the Windows 98 reference. Lucida Grande headings, engraved rules and Monaco readouts draw on classic Mac interfaces. The opening screen and README share the film illustration.

The frame, filmstrip, grid and Focus mode share a fixed white surround. The old viewing background preference is ignored. This changes only the area outside the scan. It leaves the photograph, print transform and exported margins alone.

- The [roll chooser](Docs/welcome.png) opens immediately. Import, settings, metadata and export share a layout with a fixed action area and space for validation messages.
- **Import Roll…** and **Open Roll…** have consistent names across the welcome screen and both menus. The import sheet checks the capture list again before saving. If a folder becomes unavailable or metadata cannot be saved, the sheet keeps the draft for retry.
- **Clear…** and **File → Open Recent → Clear Recent Folders…** share a confirmation. Clearing removes only the saved recent paths. A rebuild of the current roll leaves the cleared list empty.
- The [export sheet](Docs/export.png) lets you change the destination without losing the draft. Filename checks run off the main thread using a snapshot of the options. Only the latest result can enable Export. The writer independently checks the batch again before creating any files. **Show Exports** opens the last successful destination in Finder.
- The header groups roll actions, navigation, Frame and Grid, history and comparison. [Focus mode](Docs/focus.png) hides the inspector, filmstrip and command row. While hidden, the scope stops processing previews.
- Filmstrip captions sit below each photograph. The review grid uses the same selection and keeps the original column order. Double-clicking a frame opens it for editing.
- The colour and tone panels can be reset independently. Clicking a single value clears only its manual adjustment. The RGB parade now multiplies channel values by alpha, so sparse bins appear dimmer than dense ones.

The console and workflow updates preserved the rendering results. On synthetic frame Proof-05, both builds produced the same 1,834 × 1,255 image in each format. All decoded 16-bit TIFF and 8-bit JPEG samples and ImageIO metadata values matched. The binary files differed in IPTC field order and the corresponding JPEG metadata checksum. Checksums of all six captures and three saved JSON files remained unchanged.

## Storage without intermediate TIFFs

Choose **Storage → Use originals** when importing. For an existing roll, save the change in **File → Roll Settings…** and run **Settings → Re-invert Whole Roll**. The bottom strip reports the applied mode. The initial default remains disk caching for compatibility. New imports remember the last new-roll choice.

| | Use originals | Cache inverted TIFFs |
| --- | --- | --- |
| After import | A session with per-frame film bases, dimensions, masks and source information, plus metadata and edits | Session, metadata and edits, plus a manifest and one RGB16 TIFF per frame |
| Reopening | Reconstruct from the saved film base and captures | Read the committed TIFFs, including offline when the full set is present |
| Disk per 36 × 24 MP roll | JSON overhead | About 5.18 GB of pixel data plus headers and JSON |
| When to choose | Limited disk space or one editing and export pass with the scans nearby | Frequent revisits, slow RAW decoding, or work without the negatives |

The full-resolution retention budget is one twelfth of physical memory with a 1.5 GiB ceiling. It does not bound total process memory. Previews, decoded samples, flat-field buffers, workers and output buffers add to the total. Switching to originals leaves earlier TIFFs inactive. No previous cache is deleted automatically.

To exercise the memory limit, a separate run reused the five synthetic fixtures under 24 capture names. All 24 previews were prepared. Nineteen full-resolution frames stayed in RAM, using 1,539,000,000 bytes against a 1,610,612,736-byte allowance. The other five were reconstructed and matched their baseline pixels and measurements. The process peaked at about 2.80 GiB of memory footprint. In that headless run the workspace contained only `session.json`.

A final export uses a temporary file in the destination directory while ImageIO finishes encoding. This protects the final filename from partial writes. It does not create another inverted master. If an export is cancelled between frames, previous frames remain available. Each output file commits separately, so an I/O failure on the second format can leave the first format in place.

## Performance

Five generated 4,500 × 3,000 uncompressed 16-bit RGB TIFF negatives, one exposure per frame. These local files use the contiguous RGB16 layout from the macOS ImageIO writer and exercise the direct reader. Both revisions ran locally with identical optimized Swift compiler flags on a 12-core Apple silicon Mac with 24 GiB RAM and macOS 26.7.3. Values are medians of elapsed times. They include normal filesystem caching.

| Operation | Runs | Original | Revised | Speedup |
| --- | ---: | ---: | ---: | ---: |
| Invert five frames and write masters | 3 | 6,286.16 ms | 413.31 ms | 15.21× |
| Open one cached preview | 7 | 48.32 ms | 6.25 ms | 7.73× |
| Grade and redraw one preview | 21 | 24.06 ms | 2.83 ms | 8.50× |
| Render full-resolution RA-4 colour | 5 | 357.55 ms | 6.46 ms | 55.35× |
| Render full-resolution RA-4 monochrome | 5 | 520.78 ms | 27.33 ms | 19.06× |
| Export one cropped frame to TIFF and JPEG | 3 | 774.12 ms | 134.83 ms | 5.74× |
| Same export with a quarter-turn | 3 | 957.10 ms | 136.43 ms | 7.02× |

**All 17 files matched byte for byte** across the two revisions. The benchmark compared five masters and twelve exports without roll metadata. This check covers the supplied synthetic benchmark, including rotation and cropping. The 55× result measures the built-in colour transform on already loaded data. Disk I/O, RAW development, ICC and 3D LUT evaluation have different costs.

### What changes when the TIFF cache is turned off?

The next comparison uses the revised code in both columns. Both imports include generating the same five preview buffers for the editor. None of these timings include AppKit drawing a window.

| Operation | Cache inverted TIFFs | Use originals |
| --- | ---: | ---: |
| Import five frames and prepare previews | 446.50 ms | 308.36 ms |
| Open a preview after restarting | 6.25 ms | 12.65 ms |
| Export a rotated, cropped frame to TIFF and JPEG after import | 136.43 ms | 126.27 ms |
| Same export after reopening | 136.43 ms | 136.08 ms |

Skipping TIFFs reduced import time by **31%** in this run. All five full-resolution frames fit in memory. The cached export is the same disk-read measurement in both rows. The two originals exports separately tested a retained frame and a fresh source reconstructed from the saved recipe. Both outputs matched the cached path byte for byte. Small timing differences in otherwise similar operations can fall within normal run-to-run variation.

[BitmapCapture](Sources/horizon/BitmapCapture.swift) can reconstruct a single uncorrected integer capture from its stored film base using a lookup table. RAW, references that vary by pixel and multi-exposure inputs retain the full calculation. [MappedRGB16TIFF](Sources/horizon/MappedRGB16TIFF.swift) reads a narrowly checked contiguous RGB16 layout directly for local captures and cached masters. Compressed TIFFs, other layouts and network volumes use ImageIO. [OrderStatistics](Sources/horizon/OrderStatistics.swift) uses exact two-pass rank selection for large nonnegative density samples.

## Print appearance

![The three RA-4 print contrast settings applied to one synthetic frame](Docs/contrast.jpg)

The local app exported the same synthetic negative three times. Only **Print Contrast** changed. The example comes from a photograph embedded in the original editor screenshot, so it can demonstrate the controls but cannot validate a real scan. Look at the detail in the dog’s coat, the shaded foliage and the sunlit path. The default and explicit **Normal** renders matched in all decoded RGB16 samples and IPTC fields.

![Measured sRGB response of the built-in RA-4 contrast settings](Docs/print-response.svg)

The chart uses equal-channel inputs to the last print stage, sampled by the packaged `--check-grade` command. These values come after metering, tone and colour adjustments. They describe this implementation, without claiming a physical match to a particular processor, scanner or paper batch.

All three settings map 0.5 to 118/118/118 in the eight-bit preview. At Normal contrast, a 0.25 input gives 28/35/34 and 0.75 gives 226/220/213. The different channel responses give the colour model its cool shadows and warm highlights. A neutral reference can therefore have a cast outside the midtones. The monochrome renderer converts the printed colour into linear-light luminance and encodes equal sRGB channels.

The existing tone, white compression and crossover are preserved. **Calmer** gives more room at the ends of the ramp. **Punchier** increases midtone separation and compresses the brightest steps. The external LUT and ICC paths still mix channels per pixel. Their highlight shoulder is separate from the built-in paper response. The white reference surrounds only the displayed image.

## Verification

- The optimized renderer was compared with a scalar reference over every 16-bit code in each channel for six print configurations. Integer bitmap reconstruction also covers all 65,536 sample values and odd image lengths.
- Grade checks exercised 7,350 control combinations, 875 contrast pivots and 168 exposure placements. There were no backward steps. The largest tested exposure-placement error was 5.55 × 10⁻¹⁷.
- Across 192 generated border cases, no synthetic rebate was missed. The largest excess inset was 30 pixels on a 1,224-pixel side, or 2.451%. Check the diagnostic overlay on low-texture frames before choosing export cropping. Carrier masks affect measurements only.
- The edit tests cover a burst of adjustments followed by Undo, saving the latest state before a roll switch, preserving unrelated frame edits and recovering from an unreadable file. A completion from an earlier roll cannot clear an active save warning.
- The packaged CLI test reads the output files back. It checks saved edits, orientation, crop, 16-bit TIFF, 8-bit JPEG, a reduced PNG, sRGB, photographic IPTC fields, collision handling and changed captures. Across processes, ImageIO can change the order of IPTC fields. That test compares decoded pixels and metadata values separately.
- Packaged commands also verified 3D LUT and ICC proofs, direct rendering of a negative with an inverting profile and border reports that leave the saved roll untouched. The bitmap tests compare direct reads with forced ImageIO decoding and cover compressed TIFFs.
- The [editor](Docs/editor.png), [review grid](Docs/grid.png), Before view and pending settings were checked offscreen at sizes from 960 × 600 to 1240 × 820. The six demonstration negatives were synthesized from photos visible in the repository’s earlier UI screenshots. The [import](Docs/import.png), settings, [metadata](Docs/metadata.png) and [export](Docs/export.png) sheets were also inspected, including invalid names and missing flat-field recovery. The menu tests exercise control availability, selection and fallback.
- Local mouse events in a temporary macOS window exercised the Before button, Focus mode, thumbnail selection, opening a grid frame, colour keys, resets, Undo, contrast and scope selection. Regression tests check independent resets, visibility of the active instrument, and premultiplied alpha in the RGB parade.
- An isolated window test exercised clearing from the welcome screen and File menu, Escape, import cancellation, a changed capture list, retry, reopening an originals-only roll and exporting both formats. The native folder picker opened and cancelled. The test passed the selected URL directly to the same change handler for the success case. Returning from Finder was simulated to check an existing file and its removal. [Recent roll tests](Tests/RecentRollTests.swift) also cover unavailable folders and preservation of edits, metadata and cache files.
- The [viewing test](Tests/SourceWorkflowTests.swift) renders an actual preview with both light and dark Mac appearances and checks the four sides for opaque white. Separate samples around the frame, thumbnails and grid tiles measured 255 in all three channels with an older charcoal preference present.

## Reproduce

From the checkout with an installed Swift toolchain on macOS 14 or newer, run the following commands.

```sh
./make-app.sh
codesign --verify --strict Horizon.app
horizon="$PWD/Horizon.app/Contents/MacOS/Horizon"
"$horizon" --check-grade
HORIZON_TEST_CLI="$horizon" ./Tests/run-invert-edge-tests.sh
./Tests/run-invert-edge-tests.sh --raw-only
./Tests/benchmark.sh --compare 76da222 4500 3000 5
./Tests/benchmark.sh --memory
```

The RAW test needs a functioning Core Image renderer. The comparison needs a local copy of the reference commit and several gigabytes of temporary disk space. The optional `--memory` run checks the retention limit, reconstructs missing frames and verifies that only `session.json` was written. Both scripts clean their temporary files.

## Remaining limits

- Generated inputs establish reproducibility and catch workflow errors. A real negative, a measured flat field and a matched lab print are still needed to judge physical colour accuracy, grain, flare and carrier performance. The sample DNG exercises one Bayer layout. Camera support and demosaicing depend on macOS.
- Full-resolution retention is bounded. The set of open previews still grows with the roll, and each RAW decode can require substantial working memory. Very long rolls are the best target for a future bounded preview cache.
- Cache freshness uses paths, sizes and modification dates. Replacing a file while preserving those attributes can evade change detection. Moving a roll can require another inversion. Keep external profiles and calibration files accessible. Use **Detect in roll** to recover from a missing flat field when automatic local detection is appropriate.
- Full interactive operation with real hardware, unusual network filesystems, Intel Macs and the oldest supported macOS release has not been verified. The app is built and ad hoc signed for local use on Apple silicon.
