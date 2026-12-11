"""Word error rate of a transcript against a reference whose lines are tagged by language.

Reference: one `de: text` per line, or `mix:` with each word tagged, `{de}Ich {en}need`. Hypothesis: any text; `[hh:mm:ss] Speaker:` prefixes are removed.
Chinese, Japanese and Thai count per character. Prints the rate, the kinds of error and, for each
language, the share of its reference words that came out right.
"""
import re, sys, unicodedata, json

NO_SPACES = re.compile(r"[฀-๿぀-ヿ㐀-鿿]")

def words(text):
    text = unicodedata.normalize("NFKC", text).replace("İ", "i")
    text = unicodedata.normalize("NFC", text.casefold()).replace("i̇", "i")
    text = re.sub(r"[’'`´]", "", text)
    text = NO_SPACES.sub(lambda m: f" {m.group(0)} ", text)
    return re.findall(r"[^\W_]+", text)

def reference(path):
    out = []
    for line in open(path, encoding="utf-8"):
        m = re.match(r"\s*([a-z]{2,3}|mix):\s*(.*)", line)
        if not m: continue
        # A `mix:` line may tag each word with its language, as in `{de}Ich {en}need`.
        parts = re.split(r"\{([a-z]{2,3})\}", m.group(2))
        if len(parts) == 1: out += [(w, m.group(1)) for w in words(m.group(2))]
        else:
            out += [(w, "mix") for w in words(parts[0])]
            for lang, text in zip(parts[1::2], parts[2::2]): out += [(w, lang) for w in words(text)]
    return out

def hypothesis(path):
    lines = [l for l in open(path, encoding="utf-8") if l.strip()]
    return words(" ".join(re.sub(r"^\[[\d:]+\]\s*[^:]{1,20}:\s*", "", l) for l in lines))

def looped(path):
    """Lines of four words or more that repeat an earlier line word for word."""
    seen, repeats = set(), 0
    for l in open(path, encoding="utf-8"):
        w = words(re.sub(r"^\[[\d:]+\]\s*[^:]{1,20}:\s*", "", l))
        if len(w) >= 4 and " ".join(w) in seen: repeats += 1
        seen.add(" ".join(w))
    return repeats

def align(ref, hyp):
    n, m = len(ref), len(hyp)
    d = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1): d[i][0] = i
    for j in range(m + 1): d[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            d[i][j] = min(d[i-1][j] + 1, d[i][j-1] + 1, d[i-1][j-1] + (ref[i-1][0] != hyp[j-1]))
    i, j, right, sub, dele, ins = n, m, {}, 0, 0, 0
    while i or j:
        if i and j and d[i][j] == d[i-1][j-1] + (ref[i-1][0] != hyp[j-1]):
            if ref[i-1][0] == hyp[j-1]: right[ref[i-1][1]] = right.get(ref[i-1][1], 0) + 1
            else: sub += 1
            i, j = i - 1, j - 1
        elif i and d[i][j] == d[i-1][j] + 1: dele += 1; i -= 1
        else: ins += 1; j -= 1
    return right, sub, dele, ins

def score(ref_path, hyp_path):
    ref, hyp = reference(ref_path), hypothesis(hyp_path)
    right, sub, dele, ins = align(ref, hyp)
    totals = {}
    for _, lang in ref: totals[lang] = totals.get(lang, 0) + 1
    return {"words": len(ref), "wer": round((sub + dele + ins) / max(1, len(ref)), 3),
            "sub": sub, "del": dele, "ins": ins, "looped": looped(hyp_path),
            "recall": {k: round(right.get(k, 0) / v, 3) for k, v in sorted(totals.items())}}

if __name__ == "__main__":
    print(json.dumps(score(sys.argv[1], sys.argv[2])))
