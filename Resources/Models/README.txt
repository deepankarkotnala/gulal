Scene.mlmodelc recognises what is in a photo (sky, trees, water, buildings...). Photery uses it to find the sky.
It is "DETR ResNet50 Semantic Segmentation" (F16P8), published by Apple under the Apache 2.0 licence:
https://huggingface.co/apple/coreml-detr-semantic-segmentation (revision 7c771f8), compiled with xcrun coremlcompiler.
Based on DETR by Carion et al., https://github.com/facebookresearch/detr. It runs on this Mac only; no photo is sent anywhere.

Denoise.mlmodelc finds the noise in a photo. It was made for this app, with pairs of photos taken within a second of each
other (scripts/noise-network). It runs on the Neural Engine; no photo is sent anywhere.
Input "x": 1 x 3 x 512 x 512 display values (sRGB, 0...1). Output "y": what has to be added to them.

Depth.mlmodelc finds out how far away everything in a photo is, for the lens blur.
It is "Depth Anything V2 Small" by Lihe Yang et al., under the Apache 2.0 licence:
https://huggingface.co/depth-anything/Depth-Anything-V2-Small (revision 03876f8651c7), code at
https://github.com/DepthAnything/Depth-Anything-V2. The official weights (depth_anything_v2_vits.pth, SHA-256
715fade13be8f229f8a70cc02066f656f2423a59effd0579197bbf57860e1378) were converted to 16-bit Core ML with a fixed input of
770 x 770 pixels and not changed otherwise (scripts/depth-network). It runs on this Mac only; no photo is sent anywhere.
