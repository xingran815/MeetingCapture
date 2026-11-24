#!/usr/bin/env bash
# bench.sh <bench folder> <model folder> <auto|one|both> <label> <tune|test>…
# Scores the built CLI on the sets build.py made. One line of JSON per set.
set -euo pipefail
BENCH=$1 MODEL=$2 MODE=$3 LABEL=$4
shift 4
HERE=$(cd "$(dirname "$0")" && pwd)
CLI=${CLI:-"$HERE/../../.build/release/MeetingCaptureCLI"}
export MEETINGCAPTURE_E2E=1 MEETINGCAPTURE_HOME="$BENCH/home"
OUT="$BENCH/out/$LABEL"
mkdir -p "$OUT" "$MEETINGCAPTURE_HOME"
for split in "$@"; do
  for set in muscat_de muscat_tr fleurs_inter fleurs_tight; do
    case $set in
      muscat_de) both=en,de ;;
      muscat_tr) both=en,tr ;;
      *) both=de,tr ;;
    esac
    languages=()
    case $MODE in
      one) languages=(--language "${both%%,*}") ;;
      both) languages=(--language "$both") ;;
    esac
    name=${set}_$split
    cp "$BENCH/sets/$name.wav" "$OUT/$name.wav"
    start=$SECONDS
    "$CLI" --transcribe-only "$OUT/$name.wav" --model "$(basename "$MODEL")" --model-folder "$MODEL" \
      ${languages[@]+"${languages[@]}"} --no-aec >"$OUT/$name.log" 2>&1
    rm "$OUT/$name.wav"
    echo "$LABEL $name $((SECONDS - start))s $(python3 -I "$HERE/score.py" "$BENCH/sets/$name.ref.txt" "$OUT/$name.txt")"
  done
done
