#!/usr/bin/env bash
# vmaf-benchmark-singlepass.sh - speed-focused follow-up to vmaf-benchmark.sh.
# Question: at Dumcord's fixed 20MB cap, is 2-pass worth its time, and which
# fast configuration wins? Only candidate presets, no full sweep.
# Separate results file; existing 2-pass results in results.tsv untouched.
#
# Tests (all at 20MB-cap bitrate from Dumcord formula):
#   cap20_1pass        x265 ultrafast/superfast/medium, single-pass
#   cap60_cap20_1pass  same presets, 60fps-cap, single-pass
#   av1_cap20_2pass    SVT-AV1 preset 7 and 8, two-pass
#   av1_cap20_1pass    SVT-AV1 preset 7 and 8, single-pass
# Compare against 2-pass rows in results.tsv (cap20, cap60_cap20, av1_cap20).
# out_bytes matters here: single-pass ABR can overshoot the cap.
#
# Usage: ./vmaf-benchmark-singlepass.sh <input-video> [segment-seconds] [start-seconds]
#   segment defaults to the full input.
# Env overrides: TESTS, PRESETS, AV1_PRESETS, OUTDIR
# Uses bundled benchmark/bin/ffmpeg+ffprobe if present, else PATH.
# VMAF via ab-av1 if present, else ffmpeg libvmaf filter if built in,
# else VMAF column is left blank with a warning.
# Resumable: completed rows in $OUTDIR/results-singlepass.tsv are skipped.
set -u

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
[ -x "$SCRIPT_DIR/bin/ffmpeg" ] && PATH="$SCRIPT_DIR/bin:$PATH"

INPUT=${1:?usage: vmaf-benchmark-singlepass.sh <input-video> [segment-seconds] [start-seconds]}
SEG=${2:-}
START=${3:-0}
SEG_ARGS=()
[ -n "$SEG" ] && SEG_ARGS=(-t "$SEG")
OUTDIR=${OUTDIR:-./vmaf-benchmark-out}
PRESETS=${PRESETS:-"ultrafast superfast medium"}
AV1_PRESETS=${AV1_PRESETS:-"7 8"}
TESTS=${TESTS:-"cap20_1pass cap60_cap20_1pass av1_2pass av1_1pass"}
mkdir -p "$OUTDIR/work"
RESULTS="$OUTDIR/results-singlepass.tsv"
[ -f "$RESULTS" ] || printf 'test\tpreset\ttotal_s\tout_bytes\tvmaf\n' > "$RESULTS"

command -v ffmpeg >/dev/null || { echo "ffmpeg not found"; exit 1; }
command -v ffprobe >/dev/null || { echo "ffprobe not found"; exit 1; }
HAVE_ABAV1=0; command -v ab-av1 >/dev/null && HAVE_ABAV1=1
HAVE_LIBVMAF=0
ffmpeg -hide_banner -filters 2>/dev/null | grep -q ' libvmaf ' && HAVE_LIBVMAF=1
if [ "$HAVE_ABAV1" = 0 ] && [ "$HAVE_LIBVMAF" = 0 ]; then
  echo "WARNING: no ab-av1 and ffmpeg has no libvmaf filter; VMAF will be blank."
fi

DURATION=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$INPUT")
FPS=$(ffprobe -v error -select_streams v:0 -show_entries stream=avg_frame_rate -of csv=p=0 "$INPUT")
B_CAP20=$(awk -v dur="$DURATION" 'BEGIN{printf "%d", (20400000*8/dur)-96000}')
SEG_LABEL=${SEG:-full}
[ -n "$SEG" ] && SEG_LABEL="${SEG}s"
echo "input=$INPUT duration=${DURATION}s fps=$FPS segment=${SEG_LABEL}@${START}s"
echo "bitrate cap20=${B_CAP20}"

# References shared with vmaf-benchmark.sh output dir when present.
# 60cap threshold 0.0165, NOT 0.0166667 (float compare vs PTS timebase).
REF="$OUTDIR/ref_native.mp4"
REF60="$OUTDIR/ref_60cap.mkv"
[ -f "$REF" ] || ffmpeg -hide_banner -loglevel error -y -ss "$START" -i "$INPUT" \
  "${SEG_ARGS[@]}" -map 0:v:0 -an -c:v copy "$REF"
[ -f "$REF60" ] || ffmpeg -hide_banner -loglevel error -y -i "$REF" \
  -map 0:v:0 -an \
  -vf "select='isnan(prev_selected_t)+gte(t-prev_selected_t,0.0165)'" \
  -fps_mode passthrough -c:v libx264 -crf 0 -preset veryfast "$REF60"

vmaf_score() { # ref distorted
  if [ "$HAVE_ABAV1" = 1 ]; then
    ab-av1 vmaf --reference "$1" --distorted "$2" \
      --vmaf-fps 0 --vmaf-scale none 2>/dev/null | tail -1
  elif [ "$HAVE_LIBVMAF" = 1 ]; then
    ffmpeg -hide_banner -i "$2" -i "$1" -lavfi \
      "[0:v]setpts=PTS-STARTPTS[dis];[1:v]setpts=PTS-STARTPTS[ref];[dis][ref]libvmaf=shortest=true:ts_sync_mode=nearest" \
      -f null - 2>&1 | grep -oE 'VMAF score: [0-9.]+' | grep -oE '[0-9.]+$'
  fi
}

# run <test> <preset-label> <ref> <passes 1|2> <encoder-args...>
run() {
  local test=$1 label=$2 ref=$3 passes=$4; shift 4
  if grep -qP "^${test}\t${label}\t" "$RESULTS"; then echo "skip $test/$label"; return; fi
  local dir="$OUTDIR/work/${test}_${label}"; mkdir -p "$dir"
  echo "=== $test $label passes=$passes bitrate=$B_CAP20 $(date +%T) ==="
  local t0 t1
  t0=$(date +%s.%N)
  if [ "$passes" = 2 ]; then
    ffmpeg -hide_banner -loglevel error -y -i "$ref" -map 0:v:0 -an \
        "$@" -b:v "$B_CAP20" -pass 1 -passlogfile "$dir/pass" -f null /dev/null \
    && ffmpeg -hide_banner -loglevel error -y -i "$ref" -map 0:v:0 -an \
        "$@" -b:v "$B_CAP20" -pass 2 -passlogfile "$dir/pass" "$dir/out.mp4" \
    || { echo "FAIL $test/$label"; return; }
  else
    ffmpeg -hide_banner -loglevel error -y -i "$ref" -map 0:v:0 -an \
        "$@" -b:v "$B_CAP20" "$dir/out.mp4" \
    || { echo "FAIL $test/$label"; return; }
  fi
  t1=$(date +%s.%N)
  local total bytes vmaf
  total=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.1f", b-a}')
  bytes=$(stat -c%s "$dir/out.mp4" 2>/dev/null || stat -f%z "$dir/out.mp4")
  vmaf=$(vmaf_score "$ref" "$dir/out.mp4")
  printf '%s\t%s\t%s\t%s\t%s\n' "$test" "$label" "$total" "$bytes" "$vmaf" >> "$RESULTS"
  echo "$test/$label total=${total}s vmaf=${vmaf:-n/a} bytes=$bytes"
}

x265_1pass() { # test ref fps_hint
  local test=$1 ref=$2 fps_hint=${3:-}
  local extra=()
  [ -n "$fps_hint" ] && extra=(-fps_mode passthrough)
  local p
  for p in $PRESETS; do
    run "$test" "$p" "$ref" 1 \
      -c:v libx265 -preset "$p" -tag:v hvc1 \
      -x265-params "open-gop=1${fps_hint:+:fps=$fps_hint}" "${extra[@]}"
  done
}

for test in $TESTS; do
  case "$test" in
    cap20_1pass)       x265_1pass cap20_1pass       "$REF" ;;
    cap60_cap20_1pass) x265_1pass cap60_cap20_1pass "$REF60" 60 ;;
    av1_2pass)
      for p in $AV1_PRESETS; do
        run av1_cap20_2pass "av1preset$p" "$REF" 2 -c:v libsvtav1 -preset "$p"
      done
      ;;
    av1_1pass)
      for p in $AV1_PRESETS; do
        run av1_cap20_1pass "av1preset$p" "$REF" 1 -c:v libsvtav1 -preset "$p"
      done
      ;;
    *) echo "unknown test: $test" ;;
  esac
done

echo
echo "=== results ($RESULTS) ==="
column -t -s "$(printf '\t')" "$RESULTS" 2>/dev/null || cat "$RESULTS"
