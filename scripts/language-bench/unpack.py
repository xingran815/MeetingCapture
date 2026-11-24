"""Writes MUSCAT's German and Turkish conversations as WAVs and rows.json: unpack.py <shard.parquet> <out folder>."""
import json, os, sys

import duckdb

source, out = sys.argv[1:]
db = duckdb.connect(":memory:")
rows = []
cursor = db.execute("select conv_lang, lid, text, audio.bytes from read_parquet(?)", [source])
index = 0
while batch := cursor.fetchmany(8):
    for conversation, language, text, audio in batch:
        if conversation in ("en-de", "en-tr"):
            name = f"{index:04d}.wav"
            with open(os.path.join(out, name), "wb") as file:
                file.write(audio)
            rows.append({"file": name, "conv": conversation, "lid": language, "text": text})
        index += 1
with open(os.path.join(out, "rows.json"), "w", encoding="utf-8") as file:
    json.dump(rows, file, ensure_ascii=False)
