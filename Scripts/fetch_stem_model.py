"""Fetch the pinned MIT HTDemucs conversion used by CHOPSHOP, validating every file."""
import hashlib
from pathlib import Path
import tempfile
import urllib.request
import shutil

revision = 'f46494c39557da0b318e8e33af2acc8b354504f6'
base = f'https://huggingface.co/TrevorJS/htdemucs-CoreML/resolve/{revision}/htdemucs_fp32.mlpackage/'
files = {
    'Manifest.json': '3e531ba0529b4afa31f003ace2973f43edac96eefadbf89940ffe1ea5ab8a118',
    'Data/com.apple.CoreML/model.mlmodel': '1b97e7f457df338347ee0049246f2701e95977e25cdfb12896e00b0a26d2e28c',
    'Data/com.apple.CoreML/weights/weight.bin': 'a901ad380afd63e364931b20174392063146ebdb56e33c4e06afb265a651e5ec',
}
root = Path(__file__).resolve().parent.parent/'ModelsDownloaded'
root.mkdir(exist_ok=True)
target = root/'htdemucs_fp32.mlpackage'
if target.exists():
    for name, expected in files.items():
        if hashlib.sha256((target/name).read_bytes()).hexdigest() != expected:
            raise SystemExit(f'Existing model file {name} failed its checksum. Move that package aside and retry.')
    print('Pinned HTDemucs package already present and verified.')
else:
    with tempfile.TemporaryDirectory(dir=root) as temporary:
        staging = Path(temporary)/'htdemucs_fp32.mlpackage'
        for name, expected in files.items():
            destination = staging/name
            destination.parent.mkdir(parents=True, exist_ok=True)
            print('Downloading', name, flush=True)
            with urllib.request.urlopen(base+name, timeout=60) as response, destination.open('wb') as out:
                shutil.copyfileobj(response, out)
            if hashlib.sha256(destination.read_bytes()).hexdigest() != expected:
                raise SystemExit(f'Checksum failed: {name}')
        staging.rename(target)
    print('Installed', target)
