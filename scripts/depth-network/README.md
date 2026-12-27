# The depth network

How `Resources/Models/Depth.mlmodelc` was made. Lens blur uses it to find out how far away everything in a photo is.

It is **Depth Anything V2 Small** by Lihe Yang, Bingyi Kang, Zilong Huang, Zhen Zhao, Xiaogang Xu, Jiashi Feng and Hengshuang Zhao, unchanged except for its format: 16-bit instead of 32-bit numbers, and a fixed square input of 770 × 770 pixels. On test photos it differs from the original by 0.02 % on average and 1.2 % at most.

| | |
|---|---|
| Weights | https://huggingface.co/depth-anything/Depth-Anything-V2-Small, revision 03876f8651c7, `depth_anything_v2_vits.pth` |
| SHA-256 | `715fade13be8f229f8a70cc02066f656f2423a59effd0579197bbf57860e1378` |
| Code | https://github.com/DepthAnything/Depth-Anything-V2 |
| Licence | Apache 2.0, for the code and for the *Small* weights. The larger ones may not be used commercially |

## Doing it again

```bash
python3.12 -m venv venv && venv/bin/pip install torch==2.7.0 torchvision==0.22.0 coremltools==9.0 "numpy<2.3" pillow opencv-python-headless
curl -LO https://huggingface.co/depth-anything/Depth-Anything-V2-Small/resolve/03876f8651c73a60fe4c2c48294e09fcb6838fcf/depth_anything_v2_vits.pth
git clone https://github.com/DepthAnything/Depth-Anything-V2
venv/bin/python convert.py some-photo.jpg
xcrun coremlcompiler compile Depth.mlpackage ../../Resources/Models/
```

## Why this one

- **Depth Anything 3 Small** (also Apache 2.0) is newer, but blurs thin things such as leaves and light strings, and doesn't put the sky at infinity.
- **MoGe-2** measures in metres. Its weights are for non-commercial use only since December 2026.
- **Depth Pro** by Apple is for research only.
- The network runs on the graphics processor: 0.12 seconds on an M1 Pro. The Neural Engine takes 0.5 seconds, and prepares it for 20 seconds after every new version of the app.
