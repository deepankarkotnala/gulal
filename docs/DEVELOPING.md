# Developing Photery

```bash
xcode-select --install          # Apple's developer tools, once
git clone https://github.com/deepankarkotnala/photery.git
cd photery
./build.sh             # builds Photery.app in this folder
./build.sh --install   # also copies it to Applications
```

`Sources/PhoteryCore` is the engine (Swift and Metal), `Sources/Photery` the app, `Sources/photery-cli` a command-line version of the engine.

```bash
swift test --parallel -c release -Xswiftc -enable-testing
swift run -c release photery-cli render in.arw out.jpg --look sindoor --set shadows=20
swift run -c release photery-cli proof in.jpg folder/     # every look on one photo
swift run -c release photery-cli bench in.jpg             # speed of drawing
swift run -c release photery-cli open *.jpg               # speed of opening
swift run -c release photery-cli check folder/            # closed eyes, focus and series in a folder
swift run -c release photery-cli lightroom presets/       # how close each preset comes to Lightroom
swift run -c release photery-cli masks in.jpg folder/     # every automatic mask, drawn in red
swift run -c release photery-cli noise in.jpg folder/     # before, simple filter, network
swift run -c release photery-cli straighten in.jpg folder/
swift run -c release photery-cli render in.jpg out.jpg --sky plain-blue     # or a photo of a sky
swift run -c release photery-cli render in.jpg out.jpg --lens 1.4 --focus 0.5,0.4
swift run -c release photery-cli faces *.jpg folder/      # pimples and dark circles, before and after
swift run -c release photery-cli finish *.jpg             # what finishing a shoot would change
swift run -c release photery-cli idphoto india in.jpg folder/     # an ID photo, single and as a sheet
swift run -c release photery-cli card card/ folder/       # imports a card or a folder
swift run -c release photery-cli papers                   # the paper profiles on this Mac
PHOTERY_APP=/tmp/Test.app PHOTERY_ID=local.photery.test ./build.sh   # a separate copy for testing
```

Looks are recipes in `Sources/PhoteryCore/Looks.swift`, `MoreLooks.swift`, `FilmCodes.swift` and `PhotographerStyles.swift`; add one there and it appears in the app. `Shelves.swift` says which tab a group belongs to and which twelve looks come first. macOS keeps large blocks of memory that a program has given back. `Info.plist` switches that off (`MallocLargeCache`), which only works when the app is opened normally, not when its program file is started from a terminal. How the Lightroom constants were measured is described in `scripts/lightroom-fit`, how the noise network was trained in `scripts/noise-network`, and where the depth network comes from in `scripts/depth-network`. The bundled fonts are under the SIL Open Font License (`Resources/Fonts/Licences`).
