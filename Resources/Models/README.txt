Scene.mlmodelc recognises what is in a photo (sky, trees, water, buildings...). Gulal uses it to find the sky.
It is "DETR ResNet50 Semantic Segmentation" (F16P8), published by Apple under the Apache 2.0 licence:
https://huggingface.co/apple/coreml-detr-semantic-segmentation (revision 7c771f8), compiled with xcrun coremlcompiler.
Based on DETR by Carion et al., https://github.com/facebookresearch/detr. It runs on this Mac only; no photo is sent anywhere.

Denoise.mlmodelc finds the noise in a photo. It was made for Gulal, from pairs of photos taken within a second of each
other (scripts/noise-network). It runs on the Neural Engine; no photo is sent anywhere.
Input "x": 1 x 3 x 512 x 512 display values (sRGB, 0...1). Output "y": what has to be added to them.
