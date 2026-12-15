"""Generate an independent PyTorch HTDemucs reference for the Swift/Core ML host.
Run in an environment with torch, numpy and demucs==4.1.0 installed.
"""
import argparse
import json
from pathlib import Path
import numpy as np
import torch
from demucs.pretrained import get_model

parser = argparse.ArgumentParser()
parser.add_argument('output', type=Path)
args = parser.parse_args()
args.output.mkdir(parents=True, exist_ok=True)
torch.set_num_threads(6)
torch.backends.mha.set_fastpath_enabled(False)
n = 343980
t = np.arange(n, dtype=np.float32) / 44100
rng = np.random.default_rng(7)
left = .18 * np.sin(2*np.pi*55*t) + .10*np.sin(2*np.pi*440*t)
right = .15 * np.sin(2*np.pi*55*t) + .08*np.sin(2*np.pi*660*t)
envelope = np.exp(-np.remainder(t, .5)*28)
mix = np.stack([left, right]) + rng.standard_normal((2,n)).astype(np.float32)*(.01+.25*envelope)
mix = mix.astype('<f4')
mix.tofile(args.output/'input.f32')
model = get_model('htdemucs').models[0].eval()
assert model.sources == ['drums','bass','other','vocals'], model.sources
with torch.inference_mode():
    tensor = torch.from_numpy(mix)[None]
    spectrum = model._magnitude(model._spec(tensor))
    spectrum.numpy().astype('<f4').tofile(args.output/'spec.f32')
    reference = model(tensor)
    reference.numpy().astype('<f4').tofile(args.output/'stems.f32')
json.dump({'sources':model.sources, 'frames':n, 'sample_rate':44100,
           'torch':torch.__version__, 'input_shape':list(tensor.shape),
           'spec_shape':list(spectrum.shape)}, open(args.output/'reference.json','w'), indent=2)
print('Reference generated:',args.output, flush=True)
