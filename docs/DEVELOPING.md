# Developing Gulal

`Sources/GulalCore` is the engine (Swift and Metal), `Sources/Gulal` the app, `Sources/gulal-cli` a command-line version of the engine.

```bash
swift test --parallel -c release -Xswiftc -enable-testing
swift run -c release gulal-cli render in.arw out.jpg --look sindoor --set shadows=20
swift run -c release gulal-cli proof in.jpg folder/     # every look on one photo
swift run -c release gulal-cli bench in.jpg             # speed of drawing
swift run -c release gulal-cli open *.jpg               # speed of opening
swift run -c release gulal-cli check folder/            # closed eyes, focus and series in a folder
swift run -c release gulal-cli lightroom presets/       # how close each preset comes to Lightroom
swift run -c release gulal-cli masks in.jpg folder/     # every automatic mask, drawn in red
swift run -c release gulal-cli noise in.jpg folder/     # before, simple filter, network
swift run -c release gulal-cli straighten in.jpg folder/
swift run -c release gulal-cli papers                   # the paper profiles on this Mac
GULAL_APP=/tmp/Test.app GULAL_ID=local.gulal.test ./build.sh   # a separate copy for testing
```

Looks are recipes in `Sources/GulalCore/Looks.swift`, `MoreLooks.swift` and `SnapseedStyles.swift`; add one there and it appears in the app. macOS keeps large blocks of memory that a program has given back. `Info.plist` switches that off (`MallocLargeCache`), which only works when the app is opened normally, not when its program file is started from a terminal. How the Lightroom constants were measured is described in `scripts/lightroom-fit`, and how the noise network was trained in `scripts/noise-network`. The bundled fonts are under the SIL Open Font License (`Resources/Fonts/Licences`).
