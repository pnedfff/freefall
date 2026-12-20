"""Offline, single-session recognizer. Framed memory in, text out; never records."""
import base64
import json
import math
import os
from pathlib import Path
import sys

# Reserve stdout for replies. Dependency diagnostics cannot be mistaken for text.
reply = sys.stdout
sys.stdout = sys.stderr
os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1",
                  HF_HUB_DISABLE_TELEMETRY="1", HF_HUB_DISABLE_IMPLICIT_TOKEN="1",
                  TOKENIZERS_PARALLELISM="false")
import mlx.core as mx
import numpy as np
from mlx_audio.stt import load


def emit(payload):
    print(json.dumps(payload, ensure_ascii=False, separators=(",", ":")), file=reply, flush=True)


def transcribe(model, packet):
    rate = packet["rate"]
    if not isinstance(rate, int) or not 8000 <= rate <= 96000:
        raise ValueError()
    terms = packet["terms"]
    if not isinstance(terms, list) or len(terms) > 40 or not all(
        isinstance(x, str) and 2 <= len(x) <= 72 for x in terms
    ):
        raise ValueError()
    pcm = np.frombuffer(base64.b64decode(packet["samples"], validate=True), dtype="<f4")
    if not 0.075 * rate <= pcm.size <= 25 * rate or not np.all(np.isfinite(pcm)):
        raise ValueError()
    if rate != 16000:
        from scipy.signal import resample_poly
        gcd = math.gcd(16000, rate)
        pcm = resample_poly(pcm, 16000 // gcd, rate // gcd)
    result = model.generate(pcm, language="zh", temperature=0.0, max_tokens=224, hotwords=terms or None)
    mx.synchronize()
    text = " ".join(result.text.splitlines()).strip()
    if not text or len(text) > 510 or result.generation_tokens >= 223:
        raise ValueError()
    return text


def main():
    root = Path(sys.argv[1])
    if root.name not in {"Fun-ASR-Nano-2512", "Qwen3-ASR-1.7B-8bit"} or not root.is_absolute():
        raise ValueError()
    if not (root / "model.safetensors").is_file() or any(root.rglob("*.py")):
        raise ValueError()
    model = load(str(root), strict=True)
    mx.eval(model.parameters())
    # Prepare kernels with silence, not with microphone data.
    model.generate(np.zeros(16000,dtype=np.float32),language="zh",max_tokens=2,temperature=0.0)
    mx.synchronize()
    emit({"ready": True})
    while True:
        payload = sys.stdin.buffer.readline(13_000_000)
        if not payload or not payload.endswith(b"\n"):
            return
        try:
            emit({"text": transcribe(model, json.loads(payload))})
        except Exception:
            emit({"error": "incomplete"})
        finally:
            del payload


if __name__ == "__main__":
    main()
