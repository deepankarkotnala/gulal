# Contributing to Photery

Thank you for helping! Photery was started by Deepankar Kotnala as a contribution to the photographers' community, and everyone is welcome.

- **Found a bug or miss something?** [Open an issue](https://github.com/deepankarkotnala/photery/issues). Say which Mac and which macOS version you use, and what you did.
- **Please don't attach private photos.** A drawn or free picture that shows the same problem is ideal. Photos can carry the place they were taken.
- **Want to change the code?** Read [docs/DEVELOPING.md](docs/DEVELOPING.md), run the tests, and open a pull request. For anything big, such as the Windows version, open an issue first so we can agree on the way.

## Where help is most useful

| | What | Where to start |
|---|---|---|
| **Your camera** | Open RAW files from your camera and tell us if anything looks wrong | [Open an issue](https://github.com/deepankarkotnala/photery/issues) |
| **Looks** | A new look is a short recipe: a tone curve and a few numbers | `Sources/PhoteryCore/MoreLooks.swift` |
| **Albums** | Photery works with folders so far | `Sources/Photery/Library.swift` |
| **Other languages** | The interface is English only | `Sources/Photery` |
| **Windows** | The engine is written for Apple's Metal. A plan for a second one is the first step | `Sources/PhoteryCore/Kernels.swift`, `GPU.swift` |

Looks need names of their own: no brands and no people. A test checks the brands. Smaller tasks carry the label [good first issue](https://github.com/deepankarkotnala/photery/labels/good%20first%20issue). Not sure where to begin? Open an issue and ask.

By contributing you agree that your work is published under the project's licence, the GNU GPL v3 or later.
