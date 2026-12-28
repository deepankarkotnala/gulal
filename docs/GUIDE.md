# Photery: the guide

How to use each tool, and what to expect from it. Download and overview: [README](../README.md).

Photery was called **Gulal** before version 1.1. When it starts for the first time, it takes over your edits, ratings, looks and settings. The old data stays where it is.

## The home screen

Photery starts with everything you can do, as tiles.

- **Click a tile** and choose the photos, or drop photos or a folder on it. If photos are open already, Photery asks whether you mean those.
- Photos opened here take the place of those in the filmstrip. Edits and stars stay with every photo, so nothing is lost. **Open…** at the top adds photos to the filmstrip instead.
- **Continue** goes back to the photos that are open, with Return or Esc as well. **Open again** brings back folders from before; right-click one to take it off the list.
- **Home** at the top left, or ⇧⌘H, brings you here at any time. To start with your last photos instead, untick **Show this screen when Photery starts**.

## Sorting a folder

Click **Sort a Folder** on the home screen and choose the folder, or drop the folder on that tile. The File menu has it, too (**⌥⌘S**). Photery looks at every photo and shows what would go where. Nothing moves until you click **Sort**.

| What | Goes into |
|---|---|
| Blurred photos | `Blurred` |
| RAW files | `RAW` |
| JPEG, PNG, HEIF | `Photos`, or a folder for each type |
| Videos | `Videos` |
| Closed eyes, and photos in which no face is in focus (both off at first) | `Eyes closed`, `Face not in focus` |

- Every line can be switched off, and every folder can have another name. What you switch off stays where it is.
- The new folders are made inside the one you sort. With **Folders inside, too**, each folder further down is sorted in itself.
- The most blurred photos come first. Click a photo to leave it with the others, or one of the almost blurred ones below to add it. **Sharpest spot** shows the finest detail of each one closely: if even that is soft, the photo is blurred. For closed eyes it shows the face instead.
- The magnifier shows a photo large. There, **←** and **→** go to the next one, **B** puts it away or back, and the space bar goes closer.
- A photo counts as blurred only if nothing in it is sharp, whether it is out of focus or was shaken. A soft background doesn't matter, nor does a soft face if the hands are in focus on purpose. **How strict** moves the limit: at first it takes what is clearly blurred, further right also what only shows at full size.
- RAW and JPEG of one shot are judged together. Lightroom's `.xmp` files, the film of a Live Photo and the data files of a video go wherever their photo or video goes.
- Nothing is deleted or replaced: if a name is taken, the new file gets a number. **Undo** puts everything back, also days later: choose the folder again and click **Undo Last Sorting**.
- Edits and stars stay with the photos, and photos open in the filmstrip follow to their new place.
- An M1 Pro looks at about 30 photos a second, or 18 with the faces, and only once at each. Moving 4,000 files takes a second.

## Picking the best shots

1. Open a folder and press **P** (or click **Pick** at the top). The photo gets the whole window, and Photery starts checking the photos in the background: about 20 a second on an M1 Pro, once per photo.
2. Shots of the same moment are joined by a line under the filmstrip. The green one is Photery's suggestion: eyes open, in focus, good expression.
3. Press **K** to keep the photo you see and reject the rest of its series. Photery goes on to the best shot of the next one, so a series takes one key.
4. Not sure? Press **C** to compare. Two shots stand side by side; **←** or **→** keeps the better one until one is left. **Z** zooms both to the face.
5. **Show** (bottom left) narrows the filmstrip down, for example to the best of each series, to photos with closed eyes, or to 4 stars and up.
6. Press **E** to edit. **Select All** takes every photo shown and leaves rejected ones out, for looks as well as for exporting.

- Rejecting only marks a photo. The file stays where it is, and **⌘Z** takes a rating back.
- Photos you gave stars are never rejected by **K** or after comparing.
- *Eyes closed* leaves out people who look down on purpose or laugh. *Not in focus* means nobody's eyes are sharp, or nothing in the photo is, for example because the camera was shaken. Both are hints: look before you reject.
- While you flip through photos or move a slider, the check waits, so it never slows you down. **Stop** ends it; what is done is kept.
- Series are found by the time in the file, the camera and the picture, so two cameras at one event don't get mixed up. Photos without a time, such as those sent by WhatsApp, aren't grouped.

## Best faces

Somebody always blinks. Select the shots of a group (2 to 12, taken one right after the other) and press **G**, or press it while picking, and Photery uses the similar shots by itself.

It takes the shot in which most people look good as the main photo, and suggests a better face only for those who need one. One row for each person shows their face in every shot. Click another face, and the photo changes; the view goes closer, at full resolution, so that you can check it. **Hold to See Original** shows the main photo as it was.

**Save as New Photo** writes a new file at full size next to the main one, with its camera data, edits and stars. The shots themselves are never changed. From a RAW, TIFF or PNG file comes a 16-bit TIFF, from the others a JPEG in the highest quality.

How it goes together: the person and the wall behind them are two layers, because they don't move together from one shot to the next. The wall stays the main photo's own. Where the old head was in front of it, the other shots show what is behind. If that is somebody's shoulder, it is moved to where they are in the main photo. At the edge of the hair only the share of wall in each pixel is exchanged, so every hair stays. Below the chin a seam runs along the way where both shots look the same.

A face with **!** belongs to somebody who sat or stood quite differently there, for example with an arm raised, or who had a hand in front of them. Photery never suggests these. You can still choose them, but look closely at the neck, the shoulders and the hands. Photos that show something else are left out.

## Keys

| Key | Does | Key | Does |
|---|---|---|---|
| ← → | Previous, next photo (with Shift: select on the way) | ⌘Z, ⇧⌘Z | Undo, redo |
| P | Pick the best shots | 1 to 5, 0 | Stars, no stars |
| ↑ ↓ | Previous, next look (while picking: series) | X | Reject, or take back |
| C | Compare two at a time | K | Keep this, reject the rest of the series |
| G | Best faces of a group photo | ⌫ (while picking: ⌘⌫) | Move the selected photos to the Trash |
| Hold `\` | Show the original | ⇧⌘C, ⇧⌘V | Copy edits, paste to selected photos |
| Z or double-click | Fit / 100% (while picking: the face) | ⌘U | Auto light |
| E, M, H, B, R, T | Edit, masks, heal, retouch, crop, text | ⌘E | Export |
| W | White balance picker | ⌘P | Print |
| J | Show lost highlights and shadows | ⌘I | Import presets and LUTs |
| O | Show the masked or painted area | | |
| [ and ] | Smaller, larger brush | ⌘A | Select all photos shown |
| Y | Before and after side by side | ⌥⌘M | Match light and skin of the selection to this photo |
| ⇧⌘L | Straighten automatically | ⇧⌘B | New black-and-white version |
| ⇧⌘F | Fujifilm recipe | ⌥⌘F | Finish the selected photos |
| L | Six looks side by side, first those that suit the photo; 1 to 6 chooses one | F | Star the look, or take the star away |
| ⌥⌘I | Make ready for Instagram | ⌥⌘G | Gallery for the couple |
| ⌥⌘A | Album pages | | |
| ⇧⌘I | Import from a memory card | ⌥⌘P | Open in Printery |
| ⌥⌘S | Sort a folder | ⇧⌘H | Home screen |
| Hold Space | Move the photo while painting | ⇧⌘S | Copy this photo's edits to the selection |

**The arrow keys follow your last click.** Click in the filmstrip, and all four go through the photos. Click in the list of looks, and they go through the looks. After a click on the large photo, ← and → change the photo, ↑ and ↓ the look.

Double-click a slider's name to reset it. Hold Shift while dragging for fine control.

## Selecting and deleting

- **Checkboxes:** every picture in the filmstrip has one in its corner. What you tick stays ticked while you look at other photos. Only ticked photos count, not the one that happens to be open.
- **Everything in between:** click a photo, hold Shift and click another. This works with the checkboxes, too. Shift with ← or → makes the selection longer or shorter, ⌘-click adds single photos, ⌘A takes all that are shown. A click on another photo ends such a selection.
- **Delete…** above the filmstrip, or **⌫**, moves the files to the Trash after a question. **⌘Z** puts them back right afterwards, with their edits and stars; later you can get them from the Trash in Finder. If you only want to tidy up the filmstrip, choose **Remove from Filmstrip** there: the files stay where they are.
- **After picking:** choose **Show › Rejected** and click **Delete All…**, or use **Pick › Move Rejected Photos to the Trash…**.
- While several photos are selected and the open one is among them, a look goes on all of them. If it isn't one of them, edits stay on it alone.

## Lightroom presets: how close they get

Photery was measured against 57 pictures that Lightroom itself had rendered with a preset. On the usual scale for colour difference (ΔE 2000), about 1 is only just visible with two pictures side by side.

| Preset | Average difference |
|---|---|
| `.dng` presets, which contain Lightroom's own rendering. Photery matches itself to it when importing | **1.7** |
| `.xmp` and `.lrtemplate`, which hold only slider values | **3 to 5**: the same character, not identical |

- If a pack has the same preset as DNG and XMP, Photery keeps the DNG version, because it is closer.
- Some presets use an Adobe profile such as "Vintage 08". Only Lightroom has those, so an `.xmp` that uses one is missing that part. A `.dng` that uses one still matches.
- Masks inside a preset (edits to only the sky or a face) and lens blur aren't applied. **About This Preset…** in the right-click menu says so when it applies.

## Finding a look

There is a tab for each kind of photo: **People**, **Places**, **Film** and **B&W**. Each starts with twelve looks that are good and clearly different from one another. The others are below them in groups; click a title to open one.

- **★** holds your favourites. **Mine** holds your own presets, recipes and imported LUTs, and appears as soon as there is one.
- The search goes through all tabs at once.
- **Hide This Look** in the right-click menu takes a look off the list. The **+** menu brings back all hidden ones.
- The **+** menu also imports presets and LUTs, builds a look from another photo, and opens a Fujifilm recipe.

## Looks that suit a photo

Click **For this photo** above the list (or press **L** on a photo without a look). Photery shows it in the six looks that suit it best, side by side; **↓** brings the next ones. Click one, or press its number.

It tries every look on a tiny copy, in about a third of a second, and judges the result: skin has to stay skin, white walls white, light and shade must keep their detail, and the mood should fit what is in the photo. The six are always different from each other.

It also learns: a look you leave on a photo counts for photos like it, so your taste for portraits and for night scenes is kept apart. This stays on your Mac. **+ › Forget What Photery Learned About Your Taste** starts afresh.

## Trying looks quickly

Click a look, then press the arrow keys. The photo changes at every step, the list scrolls along, and ⌘Z takes back the whole tour at once. With several photos selected, all of them follow.

- **↓** goes through the twelve best of the tab, then through the groups that are open. Or type something into the search field and press **↓** to go through what was found.
- Some looks bring grain, clarity or sharpness along. When you move on, these go with them, and your own values come back.
- **Six side by side:** press **L**, or click the six squares above the list. Each picture is your photo with another look, starting with the best of the tab. Click one or press its number; the arrow keys show the next and the previous six, **esc** closes.
- In the recipe editor, scroll over **Film**, press **↓** and **↑**, or open the list and move through it: the photo shows each film before you choose.

## Favourites, and your own order

- Point at a look and click its star, or press **F** for the look on the photo. Or drag it onto the **★** above the list. It then also appears under **★**, and stays where it was as well.
- Drag a look up or down to change the order, also among your favourites. Drag the title of a group to move the whole group.
- **Note…** in the right-click menu keeps a few words with a look, such as "good for haldi". They appear when you point at it, and the search finds them.

## Looks in the manner of photographers

The groups **Photographers: people** (24 looks, under **People**) and **Photographers: places** (18, under **Places**) follow the way popular portrait, wedding, travel and landscape photographers show their colours. For 40 of them the colours of public pictures were measured and compared with the average of all of them; two black-and-white ones were set by hand.

- They are Photery's own looks, not anybody's presets, so they are named after their colours. Photos taken in other light will come out differently.
- Skin is kept natural in all of them, and none of them breaks up skies or shadows.

## Fujifilm recipes

- The group **Camera film**, under **Film**, holds 17 film simulations, under short codes such as `CC Chrome` or `CN Classic`. They are Photery's own versions in the manner of the camera's, not copies of Fujifilm's files.
- **Fujifilm Recipe…** in the **+** menu (⇧⌘F) opens the settings of the camera: film, dynamic range, highlights, shadows, colour, chrome effects, white balance shift, grain, clarity, sharpness. The photo shows every change at once.
- To use a recipe from a web page, copy its text, then open **Fujifilm Recipe…**: Photery reads it by itself. Most spellings are understood, in any order, as long as a film simulation is named.
- Made for photos that already look normal. On a photo with a strong look of its own, lower the strength.

## Film codes

27 looks in the manner of classic films, in a group under **Film**, with short codes such as `KP1 400`: a few letters for the film and its speed. They were measured from pictures that showed all of them on the same photo, and differ from those by 1.8 on average (on the ΔE scale above, about 1 is only just visible).

- They come with a little grain. Its slider is under **Effects**.

## From the memory card

Put the card in. Photery offers to import it; **File → Import from Memory Card…** does the same, also for any folder.

- The photos go into one folder a day, for example `2026-12-24 Garden wedding`, if you type an event.
- Every copy is read again and compared with the original. With **Second copy as a backup** that happens on both disks.
- The card is never changed, and nothing is ever overwritten. If you import the same card again, only new files are copied.
- If a file can't be copied, Photery names it and tells you not to erase the card yet.

## Finishing a whole shoot

Select the photos (⌘A for all) and click **Finish…** in the bar below, or press **⌥⌘F**. Tick what should be done: light, noise, straightening, skin, pimples, dark circles, and the look of the photo on screen for all.

- Every photo is measured by itself. A dark one gets more light than a bright one, and only noisy ones lose noise.
- What you have already set by hand stays as it is.
- It takes about half a second per photo on an M1 Pro. You can keep working in the meantime, and one **⌘Z** takes everything back.

## Lens blur

Under **Edit → Lens blur**, click an aperture, for example **ƒ/1.4**. The main person stays sharp, and everything else gets softer the further away it is, as if the photo had been taken with a wide-open lens.

1. To make something else sharp, click **Choose** and then a person or a thing in the photo. **Main person** goes back.
2. **Amount** at 100 is what the lens would really do at that aperture. How strong that looks depends on focal length and distance: a portrait at 55 mm gets a lot, a wide-angle photo from 4 metres very little. Raise it for more.
3. **Lights** decides how brightly lamps shine when they become discs.
4. **Keep people sharp** is on at first. Switched off, hands in front of the face and ears behind it get soft too, as at a real ƒ/1.2.

- The distances are found once per photo, in about a second. After that the aperture moves live.
- A lens can only get wider here: a photo taken at ƒ/2.8 can look like ƒ/1.4, not like ƒ/8. Blur that is already in the photo is taken into account.
- Blurred parts get the fine noise of the photo back, so people don't look cut out.
- Hair is the hardest part. In front of sky, a wall or anything that is soft already, single strands stay. In front of sharp leaves or patterns only the outline is kept. Look at it at 100% before you print.
- With several photos selected, each one finds its own main person. For phones, the apertures are meant as on a full-frame camera.

## New sky

Under **Edit → New sky**, choose a blue, golden or pink sky. With **+** you add skies from your own photos; Photery cuts out the part without roofs and trees and keeps it for later.

- Best for skies that are only white. Move, enlarge or mirror the new one, and change its strength and brightness.
- **Light on the ground** decides how much of its colour falls on people and buildings. Without it, a new sky looks stuck on.
- Edges are exchanged in exact proportion: a pixel that is half roof and half sky gets half of the new sky. This also works when the background is strongly out of focus.
- White walls that touch a white sky are the hard part. Look at the edges at 100% before you print.
- With several photos selected, each gets the sky in its own right place. Photos without a sky stay as they are.

## Noise

Press **Auto** next to *Noise* under **Detail**. Photery measures the noise of this photo and sets both sliders, so clean photos stay as they are. Then judge at 100% (double-click the photo).

- It takes about 2 seconds for 26 megapixels, once per photo. After that the sliders work without waiting. Exports include it by themselves.
- The network was trained with pairs of photos that were taken within a second of each other. How it was made is described in [scripts/noise-network](../scripts/noise-network/README.md).
- At 100 everything goes, which can look too smooth on skin. 60 to 80 usually looks best.

## Healing

Press **H** and click a pimple, or paint over anything that should go: a bright spot, a wire, a sign, a person in the background. It is gone in a moment; a large area takes a second or two.

- **Paint roughly.** Of a pimple beside the rim of a pair of glasses, only the pimple goes. A spot next to a head goes too, and every hair stays. The faint glow around a spot is taken along, even if you miss it.
- **It works on what you see.** A new sky, lens blur and masks come after the retouching, so a flaw can also be healed if only they show it. Change them later, and healed places follow.
- **The brush keeps its size on screen.** Zoom in to work more exactly: point at a place and press **Z**.
- **Something left?** Paint over the same place again. The second time, everything you paint over goes.
- **Bring one back:** hold **Option** and click it. **⌘Z** takes back the last one.
- **A whole person:** paint over them roughly, and Photery takes in all of them. A shadow, or something they hold, has to be painted as well.
- What was hidden can only be guessed. Sky, walls, plants, ground, fabric and skin come out well; furniture or a building behind someone isn't rebuilt.

## Evening out a set

Edit one photo, select the others with it, and click **Match Light & Skin to This**. Every photo gets the same edits, and then its own correction of brightness and white balance.

- Where two photos show the same place, the background decides, which is exact. Otherwise the skin of the faces does, within limits. Photos without a face only get the edits.
- It suits photos from one shoot. Mixing day and night in one go doesn't make sense.

## Masks

1. Press **M** and click **Sky**, **Face**, **Skin**, **People** or **Background**. The area shows in red until you move a slider; **O** shows it again. For **Gradient** and **Circle**, drag on the photo.
2. **Auto** sets a sensible start: it brings faces to a pleasant brightness and gives skies more depth. Then use the sliders.
3. If the area isn't quite right, paint on the photo with **Add** or **Erase**.
4. With several faces, click the small pictures to choose which ones to change.

- **Blur behind** opens **Lens blur** in the Edit tab. Photos that were blurred with a mask before stay as they are.
- When you copy edits to other photos, each photo's own sky and faces are found. Masks set with **Auto** are also worked out again, so a dark photo's faces are lifted more than a bright one's. Painted corrections stay on their photo.
- A sky that is burnt out to pure white has no clouds left to bring back, so **Auto** leaves it alone and says so. Darkening it strongly by hand gives flat grey and can leave a faint outline around blurred roofs.
- Everything is found on this Mac. Faces and people use macOS; the sky uses a model published by Apple ([about the models](../Resources/Models/README.txt)).

## Retouching skin

**Every face at once:** press **B** and switch on **Smooth every face**. To do a whole set, select the photos first (⌘A for all).

- Eyes, brows, lips, hair, beards, bindis, glasses and jewellery stay as they are. **O** shows in red what is smoothed.
- Each face is treated by its own size, so a small face at the back isn't smoothed more than the one in front.
- **Erase** takes part of a face, or a whole face, out again. **Smooth** adds a neck or an arm.
- Copying edits to other photos, and presets saved under **Mine**, include this switch. Painting and spots stay on their photo.
- Very small faces, and small faces seen from the side, can be missed. Paint over those with **Smooth**.
- Moles and freckles are softened too. To keep one, go over it with **Erase**.
- **Remove pimples on every face** takes out small red marks and leaves moles, freckles, nose rings and bindis. The middle of the forehead is never touched, because of the bindi; use **Heal** there.
- **Lighten dark circles** moves the skin under the eyes towards the colour of the cheek below it. 40 to 60 looks natural.

**By hand:**

1. Press **B**, zoom in with **Z**, and paint over the skin with **Smooth**. Use a brush about as wide as a cheek; the size of the brush also tells Photery how large the face is.
2. **Smoothing** calms blotches, **Even out redness** calms colour, **Keep texture** decides how much of the pores stays. They can be changed at any time.
3. For a mole, a pimple or a stray hair press **H** for **Heal** and click it.
4. Hold `\` to compare with the original.

## Getting good prints

1. Crop to the paper shape first (Crop → 4 × 6, A4…), so nothing is cut off later.
2. Press ⌘P and pick the paper. Photery shows the real sharpness on that paper and warns if the photo is too small.
3. Choose the **Paper type**. The papers of your Epson come from its own driver, so the preview shows how white, how deep and how colourful that paper is. **Mark lost colours** puts stripes on everything the paper can only show weaker.
4. Make one small test print. If it looks darker than the screen, raise **Print brightness** to about +15 and keep that number for that paper.
5. **Print…** opens the normal Mac print window. Choose the borderless paper size, the paper type and high quality there.
6. For **Printery**, click the arrow next to **Print…** and choose **Open in Printery** (⌥⌘P). The selected photos open there at full size, with all edits. Copies are kept in *Pictures › Photery for Printery*.
7. For a photo lab, use **Save File…**. The file has the exact paper size, is sharpened, and is in sRGB.

## Instagram

Click the arrow beside **Export…** and choose **Instagram…** (⌥⌘I).

- **Shapes:** 3 : 4, 4 : 5, 1 : 1, 1.91 : 1, and 9 : 16 for stories, each in exactly the size Instagram shows. So it has nothing to make smaller, and the photo stays sharp.
- **One wide photo across several slides:** choose the number of slides. Whoever swipes sees the photo go on without a break. Photery places it so that no cut goes through a face; drag it to change that. A photo of 26 megapixels is enough for 7 slides.
- **Several photos in one post:** select them first. They all get the same shape, and each is placed by its faces.
- **Fill** cuts off what doesn't fit. **White**, **Black** and **Blurred** keep the whole photo.
- **AirDrop to iPhone…** sends the finished pictures to Photos on your iPhone, in the right order. **Save…** writes them to a folder.

Collages and posts with several photos on a slide are made in Collagery: **Open in Collagery** in the same menu hands over the selected photos with their edits.

## Gallery for the couple

Select the photos to choose from (or none, for all that are shown and not rejected), click the arrow beside **Export…** and choose **Gallery for the Couple…** (⌥⌘G). Type the names, and **Create Gallery**. 300 photos take well under a minute.

- **In the same Wi-Fi:** a QR code appears. The couple scans it with their phones, swipes through the photos and taps hearts, and you see them arrive. The photos go straight from the Mac to the phone, only while the window is open, and only to those who have the code. Two phones can choose at the same time.
- **Anywhere else:** put the folder on a website and send the link. (An iPhone doesn't run a page from its Files app.) At the end the page writes a message for WhatsApp or email. Copy it, and click **Paste Message** or choose **File › Favourites from a Copied Message…**. Numbers typed by hand, like "3, 17, 20-22", work too.
- **Take Over** selects the favourites in the filmstrip and gives them 5 stars if you like. ⌘Z takes the stars back.

The page is in English or Hindi. It holds nothing from elsewhere: no fonts, no counting of visitors, and it asks search engines to stay away. Still, whoever has the link of a website can see the photos. They are 2048 pixels wide, without camera data or places; turn on your watermark in **Export…** to have it on every photo. The galleries are in Pictures › Photery Galleries, where you can delete them.

## Album pages

Select the photos (for example **Show › 5 stars**, then ⌘A), click the arrow beside **Print…** and choose **Album Pages…** (⌥⌘A). The album is laid out at once.

- The photos follow the time they were taken. A long pause begins a new page, the best ones get more room or a page of their own, and of a series of similar shots only the best takes part.
- Pages are cut to suit the shapes of the photos, so hardly anything is cropped, and nobody's head.
- **Paper:** A4 for the Epson L8050, 8 × 10, squares, 12 × 18, and sheets with a fold in the middle for labs (8 × 24, 10 × 24, 12 × 36 inches). White, ivory or black.
- **By hand:** drag a photo onto another one, and they change places. Click a page for **Another Layout**, for one photo more or less on it, or for a heading such as *Mehendi* or *हल्दी*. ⌘Z takes a step back.
- **Out:** **Open in Printery**, or **Save** the pages as JPEG or as one PDF. Every photo is made to fit from its own full pixels at 300 dpi and sharpened for paper. A4 pages take about a second each.

What you see is drawn by the same code as the printed page. An album you gave a name or changed is kept: **Earlier** opens it again, with the edits the photos have by then.

## ID and passport photos

**File → ID and Passport Photos…** has the sizes for Indian, UK and US passports, OCI, US and Schengen visas, the PAN card, and common forms.

1. Choose the document. Photery finds the face, sets its size, and lists what is right and what isn't: turned head, closed eyes, open mouth, uneven background.
2. **Save Photo…** writes the file for uploading, below the size limit you set. **Sheet** puts as many as fit on 4 × 6, 5 × 7 or A4 paper, ready to print and cut.

- Most passport offices refuse photos that were changed by software. That is why looks and retouching are left out, and **Put a white background behind** is off at first. A white wall is the safe way. For forms and other uses it is fine.
- Rules change. Check them with the office before you hand in a photo.

## How the quality is kept

- Everything is calculated in 16-bit floating point, in linear light, with a colour range wider than any screen or printer. Rounding to 8 bits happens once, at the very end, with fine noise that hides banding.
- An unedited photo exports with the same pixel values it came in with, to within one or two 8-bit steps, strong colours included (checked by tests and on real photos).
- Colours a printer or sRGB can't show, such as deep lehenga reds, are eased in rather than cut off, so folds and embroidery stay visible.
- LUTs use tetrahedral interpolation, which keeps greys neutral.
- JPEGs default to quality 100, because Apple's encoder halves the colour detail below that.
- Text is drawn at the final print size, not scaled up.

## Memory

At rest, Photery takes about 0.4 GB. While you edit, look through photos or have a new folder checked, it is about 1 GB. For a moment it can be more: 2 GB when going quickly through photos with a new sky, masks or lens blur, and 2.7 GB when exporting with everything switched on.

A few seconds after you stop, Photery gives back what it no longer needs, and after a minute also the networks that find skies, distances and noise. If macOS reports that memory is getting scarce, it does so at once and checks fewer photos at a time.
