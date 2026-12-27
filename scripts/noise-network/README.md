# The noise network

How `Resources/Models/Denoise.mlmodelc` was made. Everything ran on one MacBook Pro (M1 Pro, 16 GB); no photo left it.

**The idea.** Two photos of the same scene, taken within a second of each other, show the same thing with different noise. A network that is asked to turn one into the other can't guess the noise, so it learns to give the clean picture in between (Noise2Noise, Lehtinen et al. 2018). That works on finished JPEGs with the camera's own processing, for which no clean version exists.

**What it learned from**, mixed in every step:

| Share | Material |
|---|---|
| 7 of 16 | Patches from real pairs of shots, aligned to a fraction of a pixel. Places where something moved are left out |
| 5 of 16 | Clean ISO 100 patches with the real noise of other photos added |
| 3 of 16 | Clean patches with noise as in a RAW file |
| 1 of 16 | Clean patches as they are, so that it learns to leave clean photos alone |

**The network**: a U-Net with 6.5 million weights. It takes 512 × 512 display values and gives what has to be added to them. Its size was chosen for the Neural Engine of an M1 Pro: about 2 seconds for 26 megapixels.

**Results** on pairs of shots that it never saw are printed during training and listed at the end of this file.

## Doing it again

```bash
python3.12 -m venv venv && venv/bin/pip install mlx coremltools numpy scipy pillow
export PHOTERY_NOISE=/path/to/an/empty/folder              # needs about 6 GB
swiftc -O dec.swift -o $PHOTERY_NOISE/dec                  # opens photos the way Photery does
swiftc -O exif.swift -o $PHOTERY_NOISE/exif && $PHOTERY_NOISE/exif ~/Desktop/Photos $PHOTERY_NOISE/exif.json
venv/bin/python pairs.py && venv/bin/python clean.py     # about 10 minutes
venv/bin/python train.py 20000 64 w64                    # about 80 minutes
venv/bin/python export.py w64.npz Denoise.mlpackage      # also compares both versions of the network
xcrun coremlcompiler compile Denoise.mlpackage ../../Resources/Models/
```

`train.py` expects a Sony a6700 for most of the material (`ILCE-6700` in `pairs.py` and `clean.py`). For another camera, change that name.

## Results of the network in the app (25 December 2026)

| On pairs of shots it never saw, ISO 1600 to 6400 | Real noise removed |
|---|---|
| Photery's simple filter | 51 % |
| The network, in Photery at 100 / 100 | **62 %** |

Known noise added to clean pictures: from 33.5 to 35.9 dB. Fine detail kept: 95 %. The Core ML version differs from the trained one by at most 0.001.

Two things that cost quality until they were found: other steps cut off negative values, so the noise is stored with 0.5 added; and JPEGs decode to values slightly outside sRGB, which have to be cut off first.
