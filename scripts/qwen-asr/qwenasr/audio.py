"""Reading a recording into 16 kHz mono tracks, with macOS's own afconvert (no ffmpeg needed)."""
import os
import subprocess
import tempfile

import numpy as np
import soundfile as sf

SR = 16000


def read_tracks(path):
    """float32 tracks at 16 kHz: one per channel of the file. A MeetingCapture recording has
    ch1 = the user's mic, ch2 = the call audio."""
    with tempfile.TemporaryDirectory() as d:
        out = os.path.join(d, "a.wav")
        info = sf.info(path) if path.lower().endswith(".wav") else None
        ch = info.channels if info else None
        args = ["/usr/bin/afconvert", "-f", "WAVE", "-d", f"LEI16@{SR}"]
        if ch:
            args += ["-c", str(ch)]
        subprocess.run(args + [path, out], check=True, capture_output=True)
        x, sr = sf.read(out, dtype="float32", always_2d=True)
    assert sr == SR
    return [np.ascontiguousarray(x[:, c]) for c in range(x.shape[1])]


def is_quiet(x, ceiling_db=-55.0):
    """True when even the loud 5% of 20 ms frames stay under `ceiling_db` dBFS: nothing to hear."""
    if len(x) < 320:
        return True
    n = len(x) // 320
    rms = np.sqrt((x[: n * 320].reshape(n, 320) ** 2).mean(1) + 1e-12)
    return float(np.percentile(20 * np.log10(rms), 95)) < ceiling_db
