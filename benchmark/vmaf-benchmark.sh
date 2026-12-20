#!/usr/bin/env bash
# vmaf-benchmark.sh - x265 preset / framerate-cap / AV1 benchmark at Dumcord
# fixed-size operating points. Companion: vmaf-benchmark-handoff.md
#
# Usage: ./vmaf-benchmark.sh <input-video> [segment-seconds] [start-seconds]
#   segment defaults to the full input.
# Env overrides:
#   PRESETS="superfast faster medium"  x265 presets for native-fps tests
#   TESTS="cap20 cap10 fixed2624 cap60_2624 cap60_cap20 av1"
#   SKIP_X264=1  SKIP_AV1=1  AV1_PRESET=4  OUTDIR=./vmaf-benchmark-out
# Uses bundled benchmark/bin/ffmpeg+ffprobe if present, else PATH.
# VMAF via ab-av1 if present, else ffmpeg libvmaf filter if built in,
# else VMAF column is left blank with a warning.
# Resumable: completed rows in $OUTDIR/results.tsv are skipped.
set -u

# Prefer bundled ffmpeg/ffprobe in benchmark/bin/ over system PATH.
SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
[ -x "$SCRIPT_DIR/bin/ffmpeg" ] && PATH="$SCRIPT_DIR/bin:$PATH"

INPUT=${1:?usage: vmaf-benchmark.sh <input-video> [segment-seconds] [start-seconds]}
SEG=${2:-}
START=${3:-0}
SEG_ARGS=()
[ -n "$SEG" ] && SEG_ARGS=(-t "$SEG")
OUTDIR=${OUTDIR:-./vmaf-benchmark-out}
PRESETS=${PRESETS:-"ultrafast superfast veryfast faster fast medium"}
PRESETS_60=${PRESETS_60:-"superfast faster fast medium"}
TESTS=${TESTS:-"cap20 cap10 fixed2624 cap60_2624 cap60_cap20 av1"}
AV1_PRESET=${AV1_PRESET:-4}
mkdir -p "$OUTDIR/work"
RESULTS="$OUTDIR/results.tsv"
[ -f "$RESULTS" ] || printf 'test\tpreset\ttotal_s\tout_bytes\tvmaf\n' > "$RESULTS"

command -v ffmpeg >/dev/null || { echo "ffmpeg not found"; exit 1; }
command -v ffprobe >/dev/null || { echo "ffprobe not found"; exit 1; }
HAVE_ABAV1=0; command -v ab-av1 >/dev/null && HAVE_ABAV1=1
HAVE_LIBVMAF=0
ffmpeg -hide_banner -filters 2>/dev/null | grep -q ' libvmaf ' && HAVE_LIBVMAF=1
if [ "$HAVE_ABAV1" = 0 ] && [ "$HAVE_LIBVMAF" = 0 ]; then
  echo "WARNING: no ab-av1 and ffmpeg has no libvmaf filter; VMAF will be blank."
  echo "ab-av1 delegates VMAF to ffmpeg libvmaf, so both are needed together"
  echo "unless your ffmpeg build already includes libvmaf (e.g. BtbN builds)."
fi

DURATION=$(ffprobe -v error -show_entries format=duration -of csv=p=0 "$INPUT")
FPS=$(ffprobe -v error -select_streams v:0 -show_entries stream=avg_frame_rate -of csv=p=0 "$INPUT")
# Dumcord formula: ((target_bytes * 8) / duration) - audio_bitrate
bitrate_for_cap() { awk -v cap="$1" -v dur="$DURATION" 'BEGIN{printf "%d", (cap*8/dur)-96000}'; }
B_CAP20=$(bitrate_for_cap 20400000)
B_CAP10=$(bitrate_for_cap 10200000)
B_FIXED=2624000
SEG_LABEL=${SEG:-full}
[ -n "$SEG" ] && SEG_LABEL="${SEG}s"
echo "input=$INPUT duration=${DURATION}s fps=$FPS segment=${SEG_LABEL}@${START}s"
echo "bitrates: cap20=${B_CAP20} cap10=${B_CAP10} fixed=${B_FIXED}"

# References: native-fps segment (stream copy, no generation loss) and
# 60fps-cap segment (timestamp select, PTS preserved, lossless).
# Threshold 0.0165, NOT 0.0166667: float compare against PTS timebase
# otherwise keeps every 3rd frame of a 120fps source.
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

# run <test> <preset-label> <ref> <bitrate> <encoder-args...>
# Encoder args are used for both passes; -pass/-passlogfile appended here.
# All encodes require 2-pass; AV1 fails if its 2-pass stats fail.
run() {
  local test=$1 label=$2 ref=$3 bitrate=$4; shift 4
  if grep -qP "^${test}\t${label}\t" "$RESULTS"; then echo "skip $test/$label"; return; fi
  local dir="$OUTDIR/work/${test}_${label}"; mkdir -p "$dir"
  echo "=== $test $label bitrate=$bitrate $(date +%T) ==="
  local t0 t1
  t0=$(date +%s.%N)
  if ! ffmpeg -hide_banner -loglevel error -y -i "$ref" -map 0:v:0 -an \
        "$@" -b:v "$bitrate" -pass 1 -passlogfile "$dir/pass" -f null /dev/null \
     || ! ffmpeg -hide_banner -loglevel error -y -i "$ref" -map 0:v:0 -an \
        "$@" -b:v "$bitrate" -pass 2 -passlogfile "$dir/pass" "$dir/out.mp4"; then
    echo "FAIL $test/$label"; return
  fi
  t1=$(date +%s.%N)
  local total bytes vmaf
  total=$(awk -v a="$t0" -v b="$t1" 'BEGIN{printf "%.1f", b-a}')
  bytes=$(stat -c%s "$dir/out.mp4" 2>/dev/null || stat -f%z "$dir/out.mp4")
  vmaf=$(vmaf_score "$ref" "$dir/out.mp4")
  printf '%s\t%s\t%s\t%s\t%s\n' "$test" "$label" "$total" "$bytes" "$vmaf" >> "$RESULTS"
  echo "$test/$label total=${total}s vmaf=${vmaf:-n/a} bytes=$bytes"
}

x265_test() { # test ref bitrate presets fps_hint
  local test=$1 ref=$2 bitrate=$3 presets=$4 fps_hint=${5:-}
  local extra=()
  [ -n "$fps_hint" ] && extra=(-fps_mode passthrough)
  local p
  for p in $presets; do
    run "$test" "$p" "$ref" "$bitrate" \
      -c:v libx265 -preset "$p" -tag:v hvc1 \
      -x265-params "open-gop=1${fps_hint:+:fps=$fps_hint}" "${extra[@]}"
  done
  if [ "${SKIP_X264:-0}" != 1 ]; then
    run "$test" "x264veryslow" "$ref" "$bitrate" \
      -c:v libx264 -preset veryslow \
      -x264-params "open-gop=1${fps_hint:+:fps=$fps_hint}" "${extra[@]}"
  fi
}

for test in $TESTS; do
  case "$test" in
    cap20)       x265_test cap20       "$REF"   "$B_CAP20" "$PRESETS" ;;
    cap10)       x265_test cap10       "$REF"   "$B_CAP10" "superfast faster medium" ;;
    fixed2624)   x265_test fixed2624   "$REF"   "$B_FIXED" "$PRESETS_60" ;;
    cap60_2624)  x265_test cap60_2624  "$REF60" "$B_FIXED" "$PRESETS_60" 60 ;;
    cap60_cap20) x265_test cap60_cap20 "$REF60" "$B_CAP20" "faster medium" 60 ;;
    av1)
      if [ "${SKIP_AV1:-0}" != 1 ]; then
        run av1_cap20  "av1preset$AV1_PRESET" "$REF" "$B_CAP20" \
          -c:v libsvtav1 -preset "$AV1_PRESET"
        run av1_2624   "av1preset$AV1_PRESET" "$REF" "$B_FIXED" \
          -c:v libsvtav1 -preset "$AV1_PRESET"
      fi
      ;;
    *) echo "unknown test: $test" ;;
  esac
done

echo
echo "=== results ($RESULTS) ==="
column -t -s "$(printf '\t')" "$RESULTS" 2>/dev/null || cat "$RESULTS"
