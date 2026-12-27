# Gulal: the guide

How to use each tool, and what to expect from it. Download and overview: [README](../README.md).

## Picking the best shots

1. Open a folder and press **P** (or click **Pick** at the top). The photo gets the whole window, and Gulal starts checking the photos in the background: about 25 a second on an M1 Pro, once per photo.
2. Shots of the same moment are joined by a line under the filmstrip. The green one is Gulal's suggestion: eyes open, in focus, good expression.
3. Press **K** to keep the photo you see and reject the rest of its series. Gulal goes on to the best shot of the next one, so a series takes one key.
4. Not sure? Press **C** to compare. Two shots stand side by side; **←** or **→** keeps the better one until one is left. **Z** zooms both to the face.
5. **Show** (bottom left) narrows the filmstrip down, for example to the best of each series, to photos with closed eyes, or to 4 stars and up.
6. Press **E** to edit. **Select All** takes every photo shown and leaves rejected ones out, for looks as well as for exporting.

- Rejecting only marks a photo. The file stays where it is, and **⌘Z** takes a rating back.
- Photos you gave stars are never rejected by **K** or after comparing.
- *Eyes closed* leaves out people who look down on purpose or laugh. *Not in focus* means nobody's eyes are sharp, or nothing is if no face was found. Both are hints: look before you reject.
- While you flip through photos or move a slider, the check waits, so it never slows you down. **Stop** ends it; what is done is kept.
- Series are found by the time in the file, the camera and the picture, so two cameras at one event don't get mixed up. Photos without a time, such as those sent by WhatsApp, aren't grouped.

## Keys

| Key | Does | Key | Does |
|---|---|---|---|
| ← → | Previous, next photo | ⌘Z, ⇧⌘Z | Undo, redo |
| P | Pick the best shots | 1 to 5, 0 | Stars, no stars |
| ↑ ↓ | Previous, next look (while picking: series) | X | Reject, or take back |
| C | Compare two at a time | K | Keep this, reject the rest of the series |
| Hold `\` | Show the original | ⇧⌘C, ⇧⌘V | Copy edits, paste to selected photos |
| Z or double-click | Fit / 100% (while picking: the face) | ⌘U | Auto light |
| E, M, B, R, T | Edit, masks, retouch, crop, text | ⌘E | Export |
| W | White balance picker | ⌘P | Print |
| J | Show lost highlights and shadows | ⌘I | Import presets and LUTs |
| O | Show the masked or painted area | | |
| [ and ] | Smaller, larger brush | ⌘A | Select all photos shown |
| Y | Before and after side by side | ⌥⌘M | Match light and skin of the selection to this photo |
| ⇧⌘L | Straighten automatically | ⇧⌘B | New black-and-white version |
| ⇧⌘F | Fujifilm recipe | | |
| Hold Space | Move the photo while painting | ⇧⌘S | Copy this photo's edits to the selection |

Double-click a slider's name to reset it. Hold Shift while dragging for fine control. ⌘-click or Shift-click photos in the filmstrip to select several.

## Lightroom presets: how close they get

Gulal was measured against 57 pictures that Lightroom itself had rendered with a preset. On the usual scale for colour difference (ΔE 2000), about 1 is only just visible with two pictures side by side.

| Preset | Average difference |
|---|---|
| `.dng` presets, which contain Lightroom's own rendering. Gulal matches itself to it when importing | **1.7** |
| `.xmp` and `.lrtemplate`, which hold only slider values | **3 to 5**: the same character, not identical |

- If a pack has the same preset as DNG and XMP, Gulal keeps the DNG version, because it is closer.
- Some presets use an Adobe profile such as "Vintage 08". Only Lightroom has those, so an `.xmp` that uses one is missing that part. A `.dng` that uses one still matches.
- Masks inside a preset (edits to only the sky or a face) and lens blur aren't applied. **About This Preset…** in the right-click menu says so when it applies.

## Trying looks quickly

Click a look, then press **↓** and **↑**. The photo changes at every step, the list scrolls along, and ⌘Z takes back the whole tour at once. With several photos selected, all of them follow.

- Only open groups are visited. Fold the others, or type something into the search field and press **↓** to go through what was found.
- Some looks bring grain, clarity or sharpness along. When you move on, these go with them, and your own values come back.
- In the recipe editor, scroll over **Film**, press **↓** and **↑**, or open the list and move through it: the photo shows each film before you choose.

## Fujifilm recipes

- **Camera film** holds 17 looks in the manner of the film simulations in Fujifilm cameras. They are Gulal's own versions, not copies of Fujifilm's files, and have names of their own: the initials and a plain word, such as **VV Vivid**, **CC Chrome** or **AC Mono**.
- Recipes from the web use the camera's names. Gulal understands those and picks the matching film.
- **Fujifilm recipe…** opens the settings of the camera: film, dynamic range, highlights, shadows, colour, chrome effects, white balance shift, grain, clarity, sharpness. The photo shows every change at once.
- To use a recipe from a web page, copy its text and click **Fujifilm recipe…**. Most spellings are understood, in any order, as long as a film simulation is named.
- Made for photos that already look normal. On a photo with a strong look of its own, lower the strength.

## Film codes

27 looks under short codes: letters for the kind of film, a number, and the film's speed. **KP1 400** is a soft portrait film, **KG1 200** a sunny holiday film, **PD1 600** an old instant picture.

- Point at a look to read what it does. The A, L, X and Y codes are plain filters.
- The films come with a little grain. Its slider is under **Effects**.

## Noise

Press **Auto** next to *Noise* under **Detail**. Gulal measures the noise of this photo and sets both sliders, so clean photos stay as they are. Then judge at 100% (double-click the photo).

- It takes about 2 seconds for 26 megapixels, once per photo. After that the sliders work without waiting. Exports include it by themselves.
- The network was made for Gulal and runs on your Mac; no photo is uploaded. How it was trained is described in [scripts/noise-network](../scripts/noise-network/README.md).
- At 100 everything goes, which can look too smooth on skin. 60 to 80 usually looks best.

## Removing things

Press **B**, choose **Remove**, and paint over the thing, a little beyond its edges and including its shadow. The gap is filled with what is around it: in about a second for small things, two or three for a whole person.

- Painting roughly over a person is enough: Gulal takes in the whole person. A shadow, or something they hold, has to be painted as well.
- Works best in front of sky, walls, plants, ground or fabric. What was hidden can only be guessed: furniture or a building behind someone isn't rebuilt.
- Not right yet? Paint over the bad part again; it is filled anew together with the rest. Click the round arrow to bring the thing back.

## Evening out a set

Edit one photo, select the others with it, and click **Match Light & Skin to This**. Every photo gets the same edits, and then its own correction of brightness and white balance.

- Where two photos show the same place, the background decides, which is exact. Otherwise the skin of the faces does, within limits. Photos without a face only get the edits.
- It suits photos from one shoot. Mixing day and night in one go doesn't make sense.

## Masks

1. Press **M** and click **Sky**, **Face**, **Skin**, **People** or **Background**. The area shows in red until you move a slider; **O** shows it again. For **Gradient** and **Circle**, drag on the photo.
2. **Auto** sets a sensible start: it brings faces to a pleasant brightness and gives skies more depth. Then use the sliders.
3. If the area isn't quite right, paint on the photo with **Add** or **Erase**.
4. With several faces, click the small pictures to choose which ones to change.

- **Blur behind** softens everything except people. Things they hold can get blurred too, and loose hair is the hard part: look at 100% and correct with **Erase**.
- When you copy edits to other photos, each photo's own sky and faces are found. Masks set with **Auto** are also worked out again, so a dark photo's faces are lifted more than a bright one's. Painted corrections stay on their photo.
- A sky that is burnt out to pure white has no clouds left to bring back, so **Auto** leaves it alone and says so. Darkening it strongly by hand gives flat grey and can leave a faint outline around blurred roofs.
- Everything is found on this Mac. Faces and people use macOS; the sky uses a model published by Apple ([about the models](../Resources/Models/README.txt)), which adds about 40 MB to the app.

## Retouching skin

**Every face at once:** press **B** and switch on **Smooth every face**. To do a whole set, select the photos first (⌘A for all).

- Eyes, brows, lips, hair, beards, bindis, glasses and jewellery stay as they are. **O** shows in red what is smoothed.
- Each face is treated by its own size, so a small face at the back isn't smoothed more than the one in front.
- **Erase** takes part of a face, or a whole face, out again. **Smooth** adds a neck or an arm.
- Copying edits to other photos, and presets saved under *My presets*, include this switch. Painting and spots stay on their photo.
- Very small faces, and small faces seen from the side, can be missed. Paint over those with **Smooth**.
- Moles and freckles are softened too. To keep one, go over it with **Erase**.

**By hand:**

1. Press **B**, zoom in with **Z**, and paint over the skin with **Smooth**. Use a brush about as wide as a cheek; the size of the brush also tells Gulal how large the face is.
2. **Smoothing** calms blotches, **Even out redness** calms colour, **Keep texture** decides how much of the pores stays. They can be changed at any time.
3. For a mole, a pimple or a stray hair choose **Spots**, make the circle slightly larger than the mark, and click it. Click the circle again to bring it back.
4. Hold `\` to compare with the original.

## Getting good prints

1. Crop to the paper shape first (Crop → 4 × 6, A4…), so nothing is cut off later.
2. Press ⌘P and pick the paper. Gulal shows the real sharpness on that paper and warns if the photo is too small.
3. Choose the **Paper type**. The papers of your Epson come from its own driver, so the preview shows how white, how deep and how colourful that paper is. **Mark lost colours** puts stripes on everything the paper can only show weaker.
4. Make one small test print. If it looks darker than the screen, raise **Print brightness** to about +15 and keep that number for that paper.
5. **Print…** opens the normal Mac print window. Choose the borderless paper size, the paper type and high quality there.
6. For **Printery** or a photo lab, use **Save File…** and open that file there. It is already at the exact size, sharpened, in sRGB.

## How the quality is kept

- Everything is calculated in 16-bit floating point, in linear light, with a colour range wider than any screen or printer. Rounding to 8 bits happens once, at the very end, with fine noise that hides banding.
- An unedited photo exports with the same pixel values it came in with, to within one or two 8-bit steps, strong colours included (checked by tests and on real photos).
- Colours a printer or sRGB can't show, such as deep lehenga reds, are eased in rather than cut off, so folds and embroidery stay visible.
- LUTs use tetrahedral interpolation, which keeps greys neutral.
- JPEGs default to quality 100, because Apple's encoder halves the colour detail below that.
- Text is drawn at the final print size, not scaled up.

## Memory

At rest, Gulal takes about 0.4 GB. While you edit, look through photos or have a new folder checked, it is about 1 GB. For a moment it can be more: 1.7 GB when a folder is opened, and 2.7 GB when exporting with everything switched on.

A few seconds after you stop, Gulal gives back what it no longer needs. If macOS reports that memory is getting scarce, it does so at once and checks fewer photos at a time.
