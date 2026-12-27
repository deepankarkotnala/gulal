# Makes Resources/Models/Depth.mlmodelc from the official weights of Depth Anything V2 Small (Apache 2.0). See README.md in this folder.
#   python convert.py [photo.jpg ...]     the photos are only used to compare both versions of the network
import glob, sys
import coremltools as ct, numpy as np, torch
from PIL import Image

sys.path.insert(0, glob.glob('Depth-Anything-V2*')[0])
from depth_anything_v2.dpt import DepthAnythingV2

SIDE = 770      # a square of 55 x 55 patches: upright and wide photos are both fitted into it
net = DepthAnythingV2(encoder='vits', features=64, out_channels=[48, 96, 192, 384])
net.load_state_dict(torch.load('depth_anything_v2_vits.pth', map_location='cpu', weights_only=True))
net.eval()

# The place of each patch, worked out once for this size, so that nothing has to be resized inside the network.
with torch.no_grad():
    place = net.pretrained.interpolate_pos_encoding(torch.zeros(1, (SIDE // 14) ** 2 + 1, 384), SIDE, SIDE).clone()
net.pretrained.interpolate_pos_encoding = lambda x, w, h: place


class Whole(torch.nn.Module):
    """Takes an ordinary picture, 0...255, and gives one over the distance."""
    def __init__(self):
        super().__init__()
        self.net = net
        self.register_buffer('mean', torch.tensor([0.485, 0.456, 0.406]).view(1, 3, 1, 1))
        self.register_buffer('std', torch.tensor([0.229, 0.224, 0.225]).view(1, 3, 1, 1))

    def forward(self, image):
        return self.net((image / 255 - self.mean) / self.std)[:, None]


whole, example = Whole().eval(), torch.rand(1, 3, SIDE, SIDE) * 255
with torch.no_grad():
    traced = torch.jit.trace(whole, example, check_trace=False)
model = ct.convert(traced, inputs=[ct.ImageType(name='image', shape=example.shape, color_layout=ct.colorlayout.RGB)],
                   outputs=[ct.ImageType(name='depth', color_layout=ct.colorlayout.GRAYSCALE_FLOAT16)],
                   minimum_deployment_target=ct.target.macOS14, compute_precision=ct.precision.FLOAT16, convert_to='mlprogram')
model.author, model.license, model.version = 'Depth Anything V2 (Lihe Yang et al.)', 'Apache-2.0', 'Small, weights 03876f8651c7'
model.short_description = f'Depth Anything V2 Small, {SIDE} x {SIDE}. Gives one over the distance for every pixel, up to a scale.'
model.save('Depth.mlpackage')

both = ct.models.MLModel('Depth.mlpackage', compute_units=ct.ComputeUnit.CPU_AND_GPU)
for path in sys.argv[1:]:
    picture = Image.open(path).convert('RGB').resize((SIDE, SIDE), Image.LANCZOS)
    with torch.no_grad():
        a = whole(torch.from_numpy(np.asarray(picture).copy()).permute(2, 0, 1)[None].float())[0, 0].numpy()
    b = np.asarray(both.predict({'image': picture})['depth'], dtype=np.float32)
    print(f'largest difference {np.abs(a - b).max():.3f}, average {np.abs(a - b).mean():.4f}, of {a.max():.2f}')
