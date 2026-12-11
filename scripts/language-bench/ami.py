"""One-language English calls made from AMI meetings (M10), and their scores.

build <download> <annotations> <sets>
    Each meeting becomes a two-track call like the app records: channel 1 (the mic) is headset 0,
    channel 2 (the other side) is headsets 1-3 added together. Every headset also hears the others,
    so outside its own speaker's annotated segments (plus 0.2 s) it is turned down 40 dB, as a call's
    separate tracks would be. Writes <meeting>.wav and two
    references, <meeting>.mic.ref.txt and <meeting>.system.ref.txt, from the manual word
    annotations of the speaker on each channel.
score <sets> <meeting> <transcript.txt>
    Word error rate per track and together, and looped lines (four words or more, repeated word for
    word in the same track), as one line of JSON. `You:` lines are the mic, every other line the
    other side. Fillers (um, uh, hmm, mm-hmm) are left out of both sides, as Whisper drops them.
"""
import json, re, sys, unicodedata, wave
from pathlib import Path
import xml.etree.ElementTree as ET

import numpy as np
from rapidfuzz.distance import Levenshtein

FILLERS = {"um", "uh", "hmm", "mm", "mhm", "mmm", "hm", "uhm", "ah", "eh", "er", "erm", "huh", "uh-huh", "mm-hmm"}


def words(text):
    text = unicodedata.normalize("NFKC", text).casefold()
    text = re.sub(r"[’'`´]", "", text)
    return [w for w in re.findall(r"[^\W_]+", text) if w not in FILLERS]


def channels(annotations, meeting):
    """nxt_agent letter for each headset channel."""
    root = ET.parse(Path(annotations) / "corpusResources" / "meetings.xml").getroot()
    for m in root.iter("meeting"):
        if m.get("observation") == meeting:
            return {int(s.get("channel")): s.get("nxt_agent") for s in m.iter("speaker")}
    raise SystemExit(f"{meeting} isn't in meetings.xml")


def timed_words(annotations, meeting, agent):
    root = ET.parse(Path(annotations) / "words" / f"{meeting}.{agent}.words.xml").getroot()
    out = []
    for w in root.iter("w"):
        if w.get("punc") == "true" or not (w.text or "").strip() or w.get("starttime") is None:
            continue
        out.append((float(w.get("starttime")), w.text.strip()))
    return out


def write_reference(path, timed):
    """`en: …` lines, a new line wherever 1 s passes without a word."""
    timed = sorted(timed)
    lines, line, last = [], [], None
    for start, word in timed:
        if line and last is not None and start - last > 1.0:
            lines.append(line)
            line = []
        line.append(word)
        last = start
    if line:
        lines.append(line)
    Path(path).write_text("".join("en: " + " ".join(l) + "\n" for l in lines), encoding="utf-8")


def segments(annotations, meeting, agent):
    root = ET.parse(Path(annotations) / "segments" / f"{meeting}.{agent}.segments.xml").getroot()
    return [(float(s.get("transcriber_start")), float(s.get("transcriber_end"))) for s in root.iter("segment")]


def gate(samples, rate, spans, pad=0.2, floor=0.01, fade=0.05):
    """Full level inside `spans`, `floor` (-40 dB) elsewhere, with short fades."""
    gain = np.full(len(samples), floor, dtype=np.float32)
    for start, end in spans:
        gain[max(0, int((start - pad) * rate)):int((end + pad) * rate)] = 1
    width = int(fade * rate)
    gain = np.convolve(gain, np.ones(width, dtype=np.float32) / width, mode="same")
    return samples * gain


def read_mono(path):
    with wave.open(str(path)) as f:
        assert f.getnchannels() == 1 and f.getsampwidth() == 2, path
        return f.getframerate(), np.frombuffer(f.readframes(f.getnframes()), dtype="<i2").astype(np.float32)


def build(download, annotations, sets):
    sets = Path(sets)
    sets.mkdir(parents=True, exist_ok=True)
    meetings = sorted({p.name.split(".")[0] for p in Path(download).glob("*.Headset-0.wav")})
    for meeting in meetings:
        agents = channels(annotations, meeting)
        rate, mic = read_mono(Path(download) / f"{meeting}.Headset-0.wav")
        mic = gate(mic, rate, segments(annotations, meeting, agents[0]))
        others = [
            gate(read_mono(Path(download) / f"{meeting}.Headset-{c}.wav")[1], rate,
                 segments(annotations, meeting, agents[c]))
            for c in (1, 2, 3)]
        n = min([len(mic)] + [len(o) for o in others])
        system = sum(o[:n] for o in others)
        peak = np.abs(system).max()
        if peak > 32767:
            system *= 32767 / peak
        stereo = np.stack([mic[:n], system], axis=1).round().clip(-32768, 32767).astype("<i2")
        with wave.open(str(sets / f"{meeting}.wav"), "wb") as f:
            f.setnchannels(2)
            f.setsampwidth(2)
            f.setframerate(rate)
            f.writeframes(stereo.tobytes())
        write_reference(sets / f"{meeting}.mic.ref.txt", timed_words(annotations, meeting, agents[0]))
        write_reference(
            sets / f"{meeting}.system.ref.txt",
            [w for c in (1, 2, 3) for w in timed_words(annotations, meeting, agents[c])])
        print(f"{meeting}: {n / rate / 60:.1f} min")


def reference(path):
    return [w for line in open(path, encoding="utf-8") for w in words(line.partition(":")[2])]


def transcript(path):
    """Words of the mic's lines and of the other side's, and each one's lines."""
    mic, system = [], []
    for line in open(path, encoding="utf-8"):
        m = re.match(r"^\[[\d:]+\]\s*([^:]{1,30}):\s*(.*)", line)
        if m:
            (mic if m.group(1) == "You" else system).append(m.group(2))
    return mic, system


def looped(lines):
    """Lines of four words or more that repeat an earlier line of the same track word for word."""
    seen, repeats = set(), 0
    for line in lines:
        w = words(line)
        if len(w) >= 4 and " ".join(w) in seen:
            repeats += 1
        seen.add(" ".join(w))
    return repeats


def errors(ref, hyp):
    ops = Levenshtein.editops(ref, hyp)
    kinds = [op.tag for op in ops]
    return {"sub": kinds.count("replace"), "del": kinds.count("delete"), "ins": kinds.count("insert")}


def score(sets, meeting, hyp_path):
    mic_lines, system_lines = transcript(hyp_path)
    out = {}
    for track, lines in (("mic", mic_lines), ("system", system_lines)):
        ref = reference(Path(sets) / f"{meeting}.{track}.ref.txt")
        hyp = [w for line in lines for w in words(line)]
        e = errors(ref, hyp)
        out[track] = {"words": len(ref), "wer": round(sum(e.values()) / max(1, len(ref)), 4), **e,
                      "looped": looped(lines)}
    total = sum(out[t]["words"] for t in out)
    wrong = sum(out[t][k] for t in out for k in ("sub", "del", "ins"))
    out["wer"] = round(wrong / max(1, total), 4)
    out["looped"] = out["mic"]["looped"] + out["system"]["looped"]
    return out


if __name__ == "__main__":
    if sys.argv[1] == "build":
        build(*sys.argv[2:5])
    elif sys.argv[1] == "score":
        print(json.dumps(score(*sys.argv[2:5])))
    else:
        raise SystemExit(__doc__)
