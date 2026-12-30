"""Local Speech Relay worker. Only the explicit install command uses the network."""
import base64
import hashlib
import json
import os
from pathlib import Path
import struct
import sys

ROOT = Path.cwd()
MODEL = "Fun-CosyVoice3-0.5B-2512-4bit/resolve/55a6713d54751f1ec2645aa11294676f2067202a"
TOKENIZER = "S3TokenizerV3/resolve/b143914b3e912278104824da706edc9c2d317c4e"
FILES = {
    "config.json": "5061edb7e0881d89e8b7cacadc8295440694df0dbb33f9b1de2b129634073474",
    "tokenizer_config.json": "46a369aa40642d4be780e4842ea299e08764ff8edc64c2ad7738e04d94a51637",
    "tokenizer.json": "5e3855f008ece7e02f09bad5c0aa492cd1594529a796b80193f4ef640200e58b",
    "model.safetensors": "7e11533eb3a8edf42464e3502f7a973da62d56e1d6b55b6de28dea8d1e7cd44a",
    "speech.safetensors": "ee05a65d4472f089d55b5dfcd9e19f42e3245f4f19d612b90c04cb051a80105e",
}


def valid(path, digest):
    if not path.is_file():
        return False
    with path.open("rb") as source:
        return hashlib.file_digest(source, "sha256").hexdigest() == digest


def install():
    import requests
    for name, digest in FILES.items():
        path = ROOT / name
        if valid(path, digest):
            continue
        remote = TOKENIZER + "/model.safetensors" if name == "speech.safetensors" else MODEL + "/" + name
        temp = path.with_suffix(".part")
        with requests.get("https://huggingface.co/mlx-community/" + remote, stream=True, timeout=60) as response:
            response.raise_for_status()
            with temp.open("wb") as output:
                for chunk in response.iter_content(1024 * 1024):
                    output.write(chunk)
        if not valid(temp, digest):
            raise ValueError(name)
        temp.replace(path)


def serve():
    os.environ["HF_HUB_OFFLINE"] = "1"
    import mlx.core as mx
    import numpy as np
    from scipy.signal import resample
    from mlx_audio.codec.models.s3tokenizer import S3TokenizerV3
    from mlx_audio.tts.models.cosyvoice3 import Model, ModelConfig

    if not all(valid(ROOT / name, digest) for name, digest in FILES.items()):
        sys.exit(2)
    model = Model(ModelConfig(model_path=str(ROOT)))
    # The default tokenizer loader downloads the latest revision from the Hub.
    tokenizer = S3TokenizerV3("speech_tokenizer_v3")
    tokenizer.load_weights(list(mx.load("speech.safetensors").items()))
    model._s3_tokenizer = tokenizer
    reference = json.loads(sys.stdin.readline())
    samples = np.frombuffer(base64.b64decode(reference["audio"]), dtype="<f4")
    audio = mx.array(resample(samples, round(len(samples) * 24000 / reference["rate"])))
    for line in sys.stdin:
        result = next(model.generate(text=json.loads(line), ref_audio=audio,
                                     ref_text=reference.get("transcript"), stt_model=None, verbose=False))
        pcm = np.asarray(result.audio, dtype="<f4").reshape(-1)
        if not np.isfinite(pcm).all() or np.max(np.abs(pcm)) < 0.002:
            sys.exit(3)
        output.write(struct.pack("<I", pcm.size))
        output.write(pcm.clip(-1, 1).tobytes())
        output.flush()


if __name__ == "__main__":
    if sys.argv[1] == "install":
        install()
    else:
        output = os.fdopen(os.dup(1), "wb")
        os.dup2(2, 1)
        serve()
