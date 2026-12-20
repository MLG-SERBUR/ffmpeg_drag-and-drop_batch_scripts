# VMAF benchmark handoff (2026-12-18/19)

Question: Dumcord uses libx265 `medium`, 2-pass, fixed 20MB. Is a faster
preset comparable, especially while multitasking? Also: 10MB vs 20MB cap,
120fps vs 60fps cap, and where AV1 fits.

Script: `benchmark/vmaf-benchmark.sh` (bash; Git Bash/WSL/Linux). Re-runs every
test below on a local machine for clean timings.

```bash
./benchmark/vmaf-benchmark.sh <clip> [segment-seconds] [start-seconds=0]
# segment-seconds defaults to the full clip
# env: PRESETS, TESTS, SKIP_X264, SKIP_AV1, AV1_PRESET (default 4), OUTDIR
```

Needs ffmpeg + ffprobe. VMAF needs ab-av1 AND an ffmpeg with libvmaf
(ab-av1 delegates to ffmpeg's libvmaf filter; BtbN builds include it,
distro builds often don't). Without either, VMAF column is blank.
Results append to `vmaf-benchmark-out/results.tsv`, resumable.

## Why re-run locally: timing anomalies

First run was on a throttled shared box (~1.5 cores). Adjacent-preset
times are noisy and sometimes inverted (superfast slower than faster in
the 10MB test: 234s vs 194s; veryfast slower than faster on BBB).
Every pass also decoded a lossless reference, a fixed floor that
compresses preset time ratios. VMAF values are deterministic and
trustworthy; absolute/ratio times are not. Local run fixes both.

## Method

Mirrors `dumcord/Dumcord.cmd`: 2-pass bitrate, `open-gop=1`, hvc1 tag,
no audio. Bitrate from Dumcord formula `((target_bytes*8)/duration)-96000`.
Source: Marvel Rivals Medal clip, 15.16s 1080p120 HEVC 25Mbps, first 8s
(961 frames, exact CFR 120 in this segment; laggy sections would be VFR).
VMAF: `ab-av1 vmaf --vmaf-fps 0 --vmaf-scale none` (HFR model).

Tests: native fps at 20MB-cap bitrate (10669k), 10MB-cap (5286k), and
2624k (= 20MB over a 60s clip, hard bracket); 60fps-cap at 2624k and
10669k; x264 veryslow comparator throughout. Presets ultrafast..medium.

## Results (VMAF; times relative only)

120fps 10669k (20MB): medium 88.98, fast 87.97, superfast 87.83,
faster 87.53, veryfast 87.48, ultrafast 85.95, x264 veryslow 86.96.
Superfast anomaly: beats veryfast/faster, -1.15 vs medium at ~50% time.

120fps 5286k (10MB): medium 79.19, faster 77.12, superfast 76.77,
x264 veryslow 72.11. Doubling cap to 20MB is worth ~+10 VMAF, bigger
than any preset jump. Anomaly gone at this bitrate.

120fps 2624k: medium 63.92, fast 62.17, faster 61.03, superfast 59.77,
x264 veryslow 44.77. Deltas widen at low bitrate; medium earns its time.

60cap 2624k: medium 70.92, fast 68.88, superfast 67.83, faster 67.51,
x264 veryslow 57.25. 60cap 10669k: medium 93.58, faster 91.94.
Halving fps: +7.0 VMAF at 2624k, +4.6 at 10669k (per-frame quality;
smoothness loss is not in the score, see below).
60cap+superfast at 2624k beat 120fps medium on VMAF and time.

x264 veryslow never competitive. Ultrafast not worth it.

## AV1

`dumcord/Dumcord_av1.cmd` already routes libsvtav1 preset 4 through
Dumcord's 2-pass fixed-size machinery (webm, opus 64k); `delivery.cmd`
is single-pass CRF 37 preset 4. SVT-AV1 does support 2-pass bitrate
(`-pass 1/2`) on current ffmpeg/SVT builds - verified with BtbN ffmpeg,
output size on target. Old SVT-AV1 1.7 fails pass 2 ("Invalid stats
file size", 0-byte stats). Script runs AV1 preset 4 (single preset) at
20MB-cap bitrate and 2624k; if 2-pass fails, that row fails without a
single-pass retry. Note Dumcord README: iOS Dumcord does not support AV1,
so AV1 rows are quality reference, not a Dumcord option.

## Gotchas (all hit during the first run)

- 60fps cap, VFR-safe: `select='isnan(prev_selected_t)+gte(t-prev_selected_t,0.0165)'`
  + `-fps_mode passthrough`. Keeps original PTS, drops bursts, never
  duplicates. `fps=60` forces CFR and duplicates in slow sections.
- Select threshold must be 0.0165, not 0.0166667: float comparison
  against PTS timebase (1/10000000 here) kept every 3rd frame (40fps).
- Capped encodes need an fps hint (`-x265-params open-gop=1:fps=60`,
  same for x264) or rate control budgets by container-advertised
  120fps and output undershoots ~half size. `-fps_mode passthrough`
  alone does not fix rate control. This also applies if a 60cap filter
  is ever added to Dumcord.cmd itself.
- Cross-framerate VMAF: with `--vmaf-fps 0`, libvmaf
  `ts_sync_mode=nearest` pairs each distorted frame with the nearest
  reference frame. 60cap outputs scored vs the 120fps reference were
  identical (±0.01) to vs the 60cap reference: dropped frames incur
  no penalty, score is per-frame quality only. ab-av1's default
  `--vmaf-fps` (25) resamples both inputs and destroys temporal
  differences; always pass `--vmaf-fps 0 --vmaf-scale none`.
  (Candidate addition to notes/vmaf.md, not documented there yet.)

## Open

- Local re-run for clean preset time ratios on the 12100F.
- AV1 preset 4 rows (script adds them; not in first run).
- Script change undecided: superfast and/or 60cap Dumcord variant.
