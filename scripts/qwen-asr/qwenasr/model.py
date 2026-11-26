"""Where the environment and the model live, and loading the model offline.

The model is mlx-community/Qwen3-ASR-1.7B-8bit at one pinned revision, downloaded once by
setup.sh into QWEN_HOME. Loading never touches the network (HF_HUB_OFFLINE=1).
"""
import os
from pathlib import Path

REPO = "mlx-community/Qwen3-ASR-1.7B-8bit"
REVISION = "a8379a2e2f9e313c9292cdf1af4055ab56d50d55"


def home():
    return Path(os.environ.get("QWEN_HOME", Path.home() / ".local/share/meetingcapture/qwen"))


def snapshot():
    p = home() / "hf/hub" / ("models--" + REPO.replace("/", "--")) / "snapshots" / REVISION
    if not (p / "config.json").exists():
        raise SystemExit(f"The model isn't installed at {p}. Run scripts/qwen-asr/setup.sh first.")
    return p


def offline_env():
    os.environ["HF_HOME"] = str(home() / "hf")
    os.environ["HF_HUB_OFFLINE"] = "1"
    os.environ["TRANSFORMERS_OFFLINE"] = "1"
    os.environ["HF_HUB_DISABLE_TELEMETRY"] = "1"
    os.environ["DO_NOT_TRACK"] = "1"


def load():
    offline_env()
    import mlx.core as mx
    from mlx_audio.stt.utils import load_model

    mx.set_cache_limit(1 << 29)
    return load_model(str(snapshot()))
