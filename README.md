<p align="center"><img src="docs/images/icon.png" width="112" alt="Photery app icon"></p>

<h1 align="center">Photery</h1>

<p align="center"><b>Photo Editor for Mac. Free and open source: a fast alternative to Adobe Lightroom, with the retouching you would open Photoshop for.</b></p>

<p align="center">
  <a href="https://github.com/deepankarkotnala/photery/releases/latest"><b>⬇ Download for Mac (.dmg)</b></a> ·
  <a href="docs/GUIDE.md">Guide</a> ·
  <a href="#roadmap">Roadmap</a> ·
  <a href="CONTRIBUTING.md">Contribute</a>
</p>

<p align="center">
  <img alt="macOS 14 or later" src="https://img.shields.io/badge/macOS-14%2B-black">
  <img alt="Apple Silicon" src="https://img.shields.io/badge/Apple%20Silicon-M1%20and%20later-black">
  <img alt="Swift and Metal" src="https://img.shields.io/badge/Swift%20%2B%20Metal-native-orange">
  <a href="LICENSE"><img alt="GPL v3" src="https://img.shields.io/badge/license-GPLv3-blue"></a>
</p>

![Photery with a before and after view of a landscape](docs/images/before-after.jpg)

No subscription, no account, no upload. Everything, including the automatic masks and the noise reduction, runs on your own Mac.

> Photery was created by **[Deepankar Kotnala](https://github.com/deepankarkotnala)** as a contribution to the photographers' community. Use it, share it, and help make it better.

## What it does

| | |
|---|---|
| **Home screen** | Every job is a tile: edit, sort a folder, pick the best shots, import a card, albums, Instagram, ID photos and more. Click it, or drop photos or a folder on it |
| **From the card to the album** | Imports a memory card with a verified second copy, groups similar shots, suggests the best of each, and points out closed eyes and missed focus |
| **Sort a folder** | Finds the blurred and shaken photos of a shoot and puts them, RAW files, pictures and videos into folders of their own. You see everything before it moves, and one click puts it all back |
| **Select and delete** | Tick photos, or click one and Shift-click another for everything in between. **Delete** moves them to the Trash, and undo brings them back with their edits |
| **Best faces** | One group photo in which everybody looks good. Each person is taken from the shot where their eyes are open, and put into the main photo at full resolution |
| **RAW and everything else** | Sony ARW, Nikon NEF, Canon CR2/CR3, Fujifilm RAF, DNG/ProRAW and every other RAW macOS knows, plus JPEG, HEIC, PNG, TIFF, WebP and AVIF |
| **Light and colour** | Exposure, highlights, shadows, curves, colour mixer, colour grading, skin tone, clarity, texture, dehaze and more |
| **Lens blur** | Makes a photo look as if it was taken at ƒ/1.4 or ƒ/1.2: the blur grows with distance, and lights become discs |
| **New sky** | Puts a blue, golden or pink sky, or one from your own photos, in place of a white one |
| **148 looks** | For people, places, film and black & white, with the twelve best of each in front. **For this photo** shows the six that suit it best and learns your taste. Star your favourites, hide the rest, or copy a Fujifilm recipe from the web |
| **Your Lightroom presets** | Imports `.xmp`, `.lrtemplate`, mobile `.dng` and `.zip` packs. Also `.cube` and `.3dl` LUTs |
| **Match a photo** | Pick any picture whose colours you like, and Photery builds a look from it |
| **Automatic masks** | Sky, faces, skin, people and background in one click, plus gradients, circles and a brush |
| **Skin retouching** | Smooths every face at once and keeps the pores; removes pimples, lightens dark circles, brightens eyes, whitens teeth |
| **Heal** | Click a pimple, or paint over a spot, a wire or a whole person, and it is gone. Hair, glasses and edges beside it stay |
| **Noise reduction** | A neural network on the Neural Engine |
| **Whole shoots** | **Finish** gives every photo its own light, noise reduction and straightening. Or even out light and skin colour across a set |
| **Instagram** | All its shapes, or one wide photo across several slides. No cut goes through a face |
| **Gallery for the couple** | A web page on which clients tap a heart on the photos they love, on their own phones. Photery takes the favourites over. No upload needed in the same Wi-Fi |
| **Album pages** | Lays out pages for printing by itself, from A4 to folded 12 × 36 inch sheets, as JPEG or PDF |
| **ID and passport photos** | Cut to size, checked against the rules, several on one sheet |
| **Text** | Couple names, dates and signatures, with Hindi fonts included |
| **Print and export** | Paper preview, watermark, borders; JPEG, 10-bit HEIC, 16-bit TIFF and PNG in sRGB, Display P3 or Adobe RGB. **Open in Printery** hands photos to the [printing app](https://github.com/deepankarkotnala/printery) |

![The home screen, with a tile for every job](docs/images/home.jpg)

![Six looks side by side on one photo](docs/images/six-looks.jpg)

![Sorting a folder: the blurred photos come first](docs/images/sort.jpg)

![Album pages, laid out automatically](docs/images/album.jpg)

![The sky, found automatically and shown in red](docs/images/masks.jpg)

## Fast on Apple Silicon

Photery is written in Swift with its own Metal engine. Measured on a MacBook Pro with M1 Pro and 16 GB, with 26-megapixel photos:

- **About 20 photos a second** checked for focus, closed eyes and similar shots, or 30 when sorting out only the blurred ones
- **About 2 seconds** for neural noise reduction, once per photo; after that the sliders are live
- **About 1 second** to work out the distances for the lens blur, then the aperture moves live
- **About half a second per photo** to finish a whole shoot
- **About 0.4 GB of memory** at rest and 1 GB while editing (exports can briefly take up to 2.7 GB)

## Install

1. [Download the latest `.dmg`](https://github.com/deepankarkotnala/photery/releases/latest) and drag **Photery** into **Applications**.
2. Open it once. macOS says it can't check the app, because Photery isn't notarised by Apple yet (that needs a paid developer account).
3. Go to **System Settings → Privacy & Security**, scroll down to **Security**, and click **Open Anyway**. You only do this once.

Only do this for apps you trust. All of Photery's code is here to read, each release lists the SHA-256 checksum of its download, and you can [build it yourself](#build-it-yourself) instead.

**Coming from Gulal?** That was Photery's name before version 1.1. Photery takes over your edits, ratings and settings the first time it starts.

**Needs** a Mac with an M-series chip (M1 or later) and macOS 14 or later (tested on macOS 27). Intel Macs aren't supported.

## How it compares

| | Photery | Lightroom | Photoshop |
|---|---|---|---|
| Price | Free | Subscription | Subscription |
| Open source | Yes | No | No |
| RAW, light, colour, curves | Yes | Yes | Yes |
| Lightroom presets | Yes, [closely but not identically](docs/GUIDE.md#lightroom-presets-how-close-they-get) | Yes | Yes, in Camera Raw |
| Automatic sky and people masks | Yes | Yes | Yes |
| Skin retouching, object removal | Yes | Yes | Yes |
| Albums for sorting photos, cloud sync, mobile apps | No | Yes | Partly |
| Layers, compositing, generative fill | No | No | Yes |

Need layers? [GIMP](https://www.gimp.org) and [Krita](https://krita.org) are free. Need Linux or Windows today? Have a look at [darktable](https://www.darktable.org) and [RawTherapee](https://www.rawtherapee.com).

## Roadmap

- [x] Mac app for Apple Silicon
- [ ] Notarised download that opens without extra steps
- [ ] Albums for sorting photos
- [ ] **Windows version.** Planned, not started. The engine is written for Apple's Metal, so this is a big piece of work, and help is very welcome

Missing something? [Open an issue](https://github.com/deepankarkotnala/photery/issues).

## Build it yourself

```bash
xcode-select --install          # Apple's developer tools, once
git clone https://github.com/deepankarkotnala/photery.git
cd photery
./build.sh --install            # builds Photery and copies it to Applications
```

More in [docs/DEVELOPING.md](docs/DEVELOPING.md).

## See also

**[Printery](https://github.com/deepankarkotnala/printery)**, the sister project: a free alternative to Epson Photo+ for printing photos on Mac so that they match the screen.

## Licence

© 2026 [Deepankar Kotnala](AUTHORS.md) and contributors. Free software under the [GNU GPL v3](LICENSE) or later. Bundled fonts and models have [their own licences](THIRD_PARTY.md).

Photery is an independent project. It isn't affiliated with or endorsed by Adobe, Fujifilm, Apple, Epson or any other company. Their names belong to them and are used here only to say what Photery works with.
