# Horizon workflow guide

[Back to Horizon](README.md) · [Engineering review](REVIEW.md)

## 1. Import a roll

Put one roll’s scans in a folder. Drop it onto the [roll chooser](Docs/welcome.png) or choose **File → Import Roll…** (⌘N). Horizon accepts 8-bit and 16-bit TIFF and PNG files, plus camera RAW files supported by your Mac.

![Import sheet with Use originals selected](Docs/import.png)

### Captures and film

- Choose **One capture per frame** for a single scan of each negative.
- Choose **Three RGB captures per frame** for red, green and blue exposures. Complete sets ending in `_R`, `_G` and `_B` are detected automatically. Suffixes such as `_1`, `_2` and `_3` or `_1R`, `_2G` and `_3B` also work. A period or hyphen can replace the underscore.
- With unlabelled triples, use zero-padded names that sort into consecutive red, green and blue exposures. Check the order and frame count in the header. Fix incomplete sets, mixed labels or duplicate frame names before starting.
- Choose **Colour negative** or **Black & white negative**. A single grayscale capture automatically selects black and white.

### Storage

**Use originals** keeps measurements, metadata and edits in JSON. It skips inverted TIFFs. Keep the original captures and any flat-field references available for reopening and export. **Cache inverted TIFFs** also stores one RGB16 master per frame, which supports faster reopening and offline work when the cache is complete.

The first import defaults to caching. New imports remember the last new-roll choice. Existing rolls keep their own setting. To switch a saved roll, open **File → Roll Settings…**, change storage, save and choose **Settings → Re-invert Whole Roll**. The bottom strip shows the applied mode. Switching storage leaves earlier TIFFs untouched.

### Photographic details

Record the roll title, film stock, format, box ISO, shooting EI, film camera, lens, date, location and development notes. Unknown details can stay blank. Catalog stocks supply their box ISO. EI follows box speed until you choose a different rating. Custom stocks allow a manual ISO.

Choose an exact date, **Month & year** or **Year only**. Partial dates keep their precision in filenames, metadata and captions. The application never invents a missing day.

Choose **Import Roll**. Horizon checks that the same scans are still in the folder before saving. If the folder goes offline, reconnect it and try again with the sheet still open. If you added or removed scans deliberately, reopen Import Roll to review the new count. Cancelling the sheet leaves the current roll open.

### Reopen a roll or clear history

Use **Open Roll…** (⌘O), drop a folder, or pick an entry in **Recent orders** or **File → Open Recent**. Horizon opens a prepared roll directly. If the scans still need importing, you get the import sheet first.

Horizon remembers up to eight folders. Entries on disconnected drives are hidden until you reconnect them. Choose **Clear…** next to Recent orders or **File → Open Recent → Clear Recent Folders…**. **Cancel** or **Esc** keeps the history. **Clear List** forgets every entry, including disconnected folders. The current roll stays open and all files and edits stay in place.

![Roll metadata](Docs/metadata.png)

The header and recent list show **film stock · camera · year**, omitting empty fields. Click the roll title or open **File → Roll Settings…** to edit the active roll. The folder menu beside the title also lets you open, close or re-invert a roll. The pencil in Recent orders edits metadata without loading the photographs. Metadata changes take effect immediately. Changing storage or capture arrangement needs a whole-roll rebuild.

### Flat-field correction

Choose **Settings → Advanced → Choose Flat-Field Reference…** for uneven scan illumination. The selected reference becomes the default for future imports. A three-exposure setup can use a single white-light flat or complete sets of R, G and B references.

Choose **Settings → Advanced → Detect Flat Fields in Roll** to return to automatic detection. Horizon recognises local names starting with `flat`, `blank` or `lcc`, or containing `_flat` or `_lcc`. With no matches, it proceeds without a correction. If an existing reference is missing, reconnect it and reopen the roll or choose **Detect in roll** in the import sheet.

For an open roll, choose **Settings → Re-invert Whole Roll** to apply a changed reference. Export waits for the updated measurements.

## 2. Choose the print look

Exposure, colour balance and tone are applied before the print model. Choose one transform in **Settings → Print Emulation**.

- **Horizon RA-4 (built-in)** has a neutral midpoint, cooler shadows and warmer highlights. [Compare the measured contrast settings](Docs/print-response.svg).
- **Load .cube…** selects a 3D print LUT for Cineon log input with gamma 2.4 display output.
- **Load ICC Print Emulation…** accepts a positive-input RGB profile with XYZ output and a 16-bit `mft2` A2B0 table. Profiles that already invert a negative belong in the separate `--icc-only` command.

Keep external files at stable paths. Horizon stores their locations. The menu and status strip reflect the model that loaded, including fallback to built-in RA-4 after an unavailable or incompatible file.

**Settings → Curve** defaults to the Shouldered Contrast Curve. An explicitly saved legacy preference is retained.

| Control | When it applies |
| --- | --- |
| Print Contrast · Calmer, Normal or Punchier | Built-in RA-4 |
| Highlight Rolloff · Softer, Normal or Harder | A LUT or ICC profile with the shouldered curve enabled |

![Calmer, Normal and Punchier applied to the same synthetic frame](Docs/contrast.jpg)

### Grade a frame

The [editor](Docs/editor.png) places the photograph beside the printer lights. On [small displays](Docs/compact.png), the tone labels move to the left of the keys.

- **Colour / Density** adjusts cyan, magenta, yellow and density. The left key subtracts one step, the right adds one. Hold Shift for three steps. Click a signed value to clear just that manual adjustment. Automatic roll colour stays in place.
- **Reset** in Colour / Density clears all four lights and automatic colour offsets for this frame. Use **K** for colour alone or **N** for density alone.
- **Tone Adjustment** controls highlights, shadows and per-frame contrast. Contrast runs from −3 to +3 on the default curve, with zero at the centre. Its **Reset** leaves colour, density and orientation alone. Undo works on both sections.
- The bottom strip shows the applied storage mode, print model and selected export formats. For built-in RA-4 it also shows the global Print Contrast setting. The numbered contrast keys in the inspector change only the selected frame.

### Judge the photograph

The white area around each photograph gives you a consistent reference for the brightest tones. Frame, Grid, the filmstrip and Focus mode all use sRGB white (255, 255, 255), even if an older version saved a different background. A dark edge inside a scan remains visible. Export uses the image and your chosen crop, with no added white margin.

Press **F** or choose **View → Focus Mode** for a [larger preview](Docs/focus.png). Frame navigation, Grid and comparison remain available. Press **F** again or **Esc** to restore the controls. Hold **B** or the **Before** button to see the selected frame without its grade. Release to return to the edit. The comparison keeps the frame’s rotation.

## 3. Balance the roll

![Review Grid with six synthetic frames on white](Docs/grid.png)

Choose **Grid** or **View → Review Grid** (⌘G). The number beside Grid sets the view to 6, 8 or 12 frames. Frames run down each column, then across. Scroll horizontally or use the left and right arrows to move through the roll in capture order. A click selects a frame for adjustments. A double-click opens it in **Frame** view.

The filmstrip and grid show the same frame numbers and corrections. Hover over a caption to read the full settings. **Histogram** plots the three channels against brightness, with the exposure target marked by a vertical line. **Parade** shows where each channel’s values fall across the width of the photograph. Collapse **Scopes** to stop updating the plot.

**Edit → Correct Roll Colour** (⌘K) estimates a shared cast from repeated neutral colours. It accounts for the selected print model and applies the correction before that model. It leaves the roll unchanged if it lacks consistent evidence and is unavailable for black-and-white film. Undo reverses the whole correction.

Use **Copy** and **Paste** to grade another frame. **Paste All** applies the clipboard settings to the entire roll. **H** applies the selected frame’s corrections to all following frames. Each receiving frame keeps its own orientation. Use **Rotate All** to change the orientation of the entire roll.

**Re-invert Selected Frame** normally keeps the other previews, selection and undo history. If the source files or shared measurements change, Horizon may need to refresh more frames.

Horizon saves edits in the background. When a save is still running, further adjustments are combined into the next save. The latest changes are saved before a roll switch, re-inversion or quit. If a write fails, check that the drive is available and writable. A warning stays visible while edits are unsaved.

## 4. Inspect borders

**Settings → Automatic Carrier Handling — Beta** starts enabled for new rolls. It looks for repeated opaque edges across at least three frames of matching dimensions. It only supplements frames where the ordinary detector found no border. The extra mask affects exposure measurements. Film-base estimation and export cropping use the ordinary border.

Debug images are generated on request. **Settings → Generate Border Debug Images…** opens a preview. **Show Border Debug Images** opens the reports in `Horizon/debug/borders`. The PNGs show averages by image size plus ordinary, proposed and saved geometry. Generating them leaves the roll and its measurements unchanged.

To compare the same frames with the feature disabled, toggle the setting and choose **Settings → Re-invert Whole Roll**. Repeat to enable it again. Changing the feature needs the original captures and a readable roll session. Restoring the applied choice cancels a pending request if the roll is complete.

While a rebuild is pending, the old measurements remain visible. **Re-invert Whole Roll** takes the place of the two export buttons. Export, selected-frame re-inversion and roll colour correction wait for a successful whole-roll rebuild. Low-texture frames and moving carriers deserve a manual check before cropping.

## 5. Export photographs

Click **Export Frame** (⌘E) or **Export All** (⇧⌘E) at the lower right and select a destination. Both actions are also available in **File**.

<img src="Docs/export.png" width="620" alt="Exporting 35 frames as 70 TIFF and JPEG files">

1. Choose **Use chosen folder**, **Roll title subfolder** or **Custom subfolder**. The path below the choices shows the final destination. **Change…** picks a different parent folder and keeps your subfolder, filename pattern, formats and crop. Keep TIFFs in a separate directory or a subfolder so that the next import does not pick them up as negatives.
2. Set a pattern without a file extension. A token button inserts at the cursor or replaces selected text. Add any fixed text and separators.
3. Choose **16-bit TIFF**, **JPEG** or both. Set **Crop to detected frame** if wanted.
4. Check the example filenames and the total file count. Missing information expands to an empty value. Choose **Export**.
5. After a successful export, click **Show Exports** in the bottom strip to open the folder in Finder.

| Token | Meaning |
| --- | --- |
| `{roll}` | Roll title |
| `{stock}` | Film stock |
| `{date}` | Photograph date with its saved precision |
| `{frame:03}` | One-based frame number padded to three digits |
| `{original}` | Frame name without the extension |

For a roll named Valencia dated September 2026, `{date}_{roll}_{frame:03}` produces `2026-09_Valencia_012.tif` for frame 12. Exporting it on its own keeps the same number.

Horizon checks the folder and filenames in the background, then checks the whole batch again before creating an optional folder. Duplicate names and existing files stop the export. Change the pattern or location, or move the conflicting file in Finder and return to Horizon.

Cancellation finishes the current frame and leaves completed photographs in place. Each file commits independently. Both formats use the same oriented, cropped sRGB render. Photographic metadata is embedded where supported. Horizon does not substitute scan-camera EXIF for the film camera’s details.

## Useful shortcuts

| Action | Shortcut |
| --- | --- |
| Previous / next frame | ← / → |
| Darker / lighter | ↑ / ↓ with Shift for larger steps |
| Add / remove cyan, magenta or yellow | 7, 8, 9 / 4, 5, 6 |
| Reset density / colour | N / K |
| Compare before edits | Hold B |
| Toggle Focus mode / restore controls | F / Esc |
| Undo / redo | ⌘Z / ⇧⌘Z |
| Correct Roll Colour | ⌘K |
| Review Grid | ⌘G |
| Re-invert selected frame | F1 |
| Rotate frame / roll | F2 / F3 or ⌘R / ⇧⌘R |
| Copy / paste / paste all | F4 / F5 / F6 |
| Apply corrections to following frames | H |
| Export frame / roll | ⌘E / ⇧⌘E |

Keep the `Horizon` workspace together with the original scans when backing up a roll. Keep external LUT and ICC files in stable locations too.
