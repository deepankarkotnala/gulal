# How the Lightroom constants were measured

A preset DNG holds two pictures: the untouched photo, and Lightroom's own rendering of it with the preset. These scripts
fit a model of Lightroom's sliders to such pairs and write `Sources/PhoteryCore/LightroomConstants.swift`.

```bash
pip install numpy scipy pillow tifffile imagecodecs torch
export PRESETS=/folder/with/preset/dngs DEV=cpu LRT=.04
python3 data.py                                   # collect the pairs (data.pkl)
./cv.sh "split2,calk,hsv|.05|300"                 # score on presets the model hasn't seen
python3 fit1.py split2,calk,hsv -1 900            # final fit on everything
python3 calib.py m_split2-calk-hsv_-1.pt split2,calk,hsv   # what the per-file correction adds
python3 export.py m_split2-calk-hsv_-1.pt ../../Sources/PhoteryCore/LightroomConstants.swift ref.json
```

Results on 24 December 2026, as average CIE ΔE 2000 (about 1 is just visible side by side; doing nothing scores 9.7):

| | |
|---|---|
| Slider values only, on presets used for the fit | 3.2 |
| Slider values only, on presets never seen | 5.1 |
| With the correction from the rendering in the file | 1.7 |
| The same, fitted on the left half of a photo and scored on the right half | 1.9 to 2.0 |

Things that are easy to get wrong: some DNGs store their photo in ProPhoto, so the colour matrix must be read; and presets
that use an Adobe profile ("Vintage 08") must be left out of the fit, because the profile isn't in the file.
