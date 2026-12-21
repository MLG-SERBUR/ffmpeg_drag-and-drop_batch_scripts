# GPU encoding quality at a fixed size cap

Recommended encoding options for compressing gaming clips to a 20MB cap (Discord) as fast as possible with minimal loss in quality and reasonable compatibilty (H265).

## Fastest, best quality per second:

```
-hwaccel cuda -c:v hevc_nvenc -preset p7 -tune hq -multipass disabled -rc-lookahead 27 -spatial-aq 0 -temporal-aq 0 -bf 4 -b_ref_mode each -g 100000 -no-scenecut 1 -pix_fmt yuv420p -profile:v main -rc cbr -b:v <bitrate> -maxrate <bitrate> -bufsize <2x bitrate> -tag:v hvc1
```

This is now the `dumcord/Dumcord.cmd` default, native fps. Add `-filter:v fps=60 -fps_mode cfr` for a 60fps cap: at the same bitrate the capped encode scores much higher per frame, but dropped frames are not penalized by VMAF and cadence loss is real.

Findings:

- AQ hurts: spatial AQ -0.71 VMAF, temporal AQ -0.05, against no-AQ at the same speed.
- `b_ref_mode each` and long/max GOP each add quality at no speed cost, and they stack. Max GOP (`-g 100000 -no-scenecut 1`) beat long GOP. Long GOP cost is seeking lag.
- Hardware decode (`-hwaccel cuda`) is nearly same speed, byte-identical output. Zero-copy (`-hwaccel_output_format cuda`) was the same again. The older CUVID decoders (`hevc_cuvid`) use the same NVDEC hardware and only add decode-time crop/resize/deinterlace. Turing cannot AV1-decode; that falls back to CPU.
- NVENC overshoots the cap by about 0.5-2.5% before audio; x265 single pass undershoots about 5%.
- A timestamp-select fps cap quantizes to a divisor of the source rate on VFR (80fps sections became 40fps). Use `fps=60` CFR for a cap.
  - Timestamp select was `-filter:v select='isnan(prev_selected_t)+gte(t-prev_selected_t,0.0165)' -fps_mode passthrough`: keep a frame only if at least 16.5ms passed since the last kept frame, preserving VFR timing and never duplicating. On a clean 120fps source that keeps every other frame, exactly 60fps. On VFR sections running at 80fps (12.5ms spacing), one frame is too soon (12.5ms < 16.5ms) and the next is kept at 25ms, so the cap becomes 40fps. The kept rate is always a divisor of the local source rate, never 60 unless the source divides evenly
  - `fps=60` instead resamples onto a 60fps CFR grid, duplicating or dropping as needed.
- Driver floor is set by the ffmpeg build's nv-codec-headers, not ffmpeg itself: the system build needed driver 610+, so NVENC rows use `ffmpeg8` (BtbN n8.1, SDK 13.0) on driver 591.86.

Tested 2026-12-20 on i3-12100F + RTX 2060 6GB (Turing NVENC, driver 591.86), single pass, 20MB cap, video only in the tables below.

1. 39.1s Marvel Rivals clip: Nvidia Shadowplay, 1080p120, H.264, 75.1Mbps, 10ms max frame gap. Calculated bitrate target 4,077k.
2. 15.16s clip from Medal: Marvel Rivals, 15.16s, 1080p120, HEVC 25Mbps. Calculated bitrate target 10,669k.

---

## 39 second clip, native fps:

| preset | time (s) | size (bytes) | VMAF | XPSNR Y/U/V |
|---|---|---|---|---|
| nvenc_each_longgop_native_hwdec_zerocopy | 32.2 | 19997140 | 59.17983 | 23.5685/30.3420/30.7032 |
| nvenc_each_longgop_native_hwdec | 32.5 | 19997140 | 59.17983 | 23.5685/30.3420/30.7032 |
| nvenc_each_longgop_native | 32.6 | 19997140 | 59.17983 | 23.5685/30.3420/30.7032 |
| nvenc_each_maxgop_native | 32.7 | 20028788 | 60.04568 | 23.6670/30.3788/30.7476 |
| av1_preset8_native | 53.2 | 20189871 | 66.98218 | 24.6438/31.1928/31.3756 |
| nvenc_p7_uhq_native | 79.9 | 20032319 | 57.902096 | 23.6398/30.3849/30.7499 |

## 39 second clip, 60fps cap:

| preset | time (s) | size (bytes) | VMAF | XPSNR Y/U/V |
|---|---|---|---|---|
| nvenc_each_maxgop_60cap | 23 | 20215078 | 69.03581 | 25.1424/31.7543/32.0385 |
| nvenc_each_longgop_60cap | 24.9 | 20201881 | 68.490204 | 25.0712/31.7482/32.0297 |
| x265_ultrafast_60cap | 45.2 | 20701993 | 66.319626 | 24.7830/31.7963/32.0984 |
| x265_superfast_60cap | 53.9 | 20667489 | 69.21631 | 25.0464/31.8201/32.1438 |

Hardware decode rows are the each+longgop native encode with `-hwaccel cuda` (download) and `-hwaccel cuda -hwaccel_output_format cuda` (zero-copy); CPU decode is the plain each+longgop native row. Same size, VMAF and XPSNR.

## 15 second clip, native fps:

| preset | time (s) | size (bytes) | VMAF | SSIMULACRA2 | CVVDP (JOD) |
|---|---|---|---|---|---|
| nvenc_p7_hq_noaq_native | 12.9 | 20176308 | 88.52313 | - | - |
| nvenc_p7_hq_native | 15 | 20302347 | 87.083916 | - | - |
| x265_ultrafast_native | 18.5 | 19204615 | 85.74214 | - | - |
| av1_preset8_native | 20.4 | 20876527 | 91.22691 | 42.17 | 9.9199 |
| nvenc_p7_uhq_clean_native | 27.3 | 20428287 | 88.42728 | - | - |
| nvenc_p7_uhq_native | 31.3 | 20448727 | 88.72698 | - | - |
| x265_medium_native | 51.9 | 19055425 | 89.13371 | 35.41 | 9.9183 |

## 15 second clip, 60fps cap:

| preset | time (s) | size (bytes) | VMAF | SSIMULACRA2 | CVVDP (JOD) |
|---|---|---|---|---|---|
| nvenc_p7_hq_noaq_60cap | 7.4 | 20501760 | 92.97942 | - | - |
| nvenc_p7_hq_each_60cap | 7.4 | 20506424 | 93.25291 | - | - |
| nvenc_p7_hq_longgop_60cap | 7.4 | 20576145 | 93.17528 | - | - |
| nvenc_each_longgop_60cap | 7.4 | 20587930 | 93.393715 | 42.49 | 9.8932 |
| nvenc_p7_hq_bf5_60cap | 7.5 | 20461848 | 92.85796 | - | - |
| nvenc_p7_hq_temporal_60cap | 7.6 | 20492177 | 92.93157 | - | - |
| nvenc_p7_hq_spatial8_60cap | 8.4 | 20506707 | 92.272644 | - | - |
| nvenc_p7_hq_noaq_mp_60cap | 8.6 | 20511336 | 93.00349 | - | - |
| nvenc_p7_hq_60cap | 8.7 | 20528726 | 91.93584 | - | - |
| nvenc_p7_uhq_clean_60cap | 14.5 | 20485390 | 92.91193 | - | - |
| nvenc_p7_uhq_60cap | 16.4 | 20462691 | 93.05907 | - | - |
| x265_ultrafast_60cap | 16.9 | 19142673 | 89.95308 | - | - |
| x265_superfast_60cap | 20.8 | 19089107 | 91.59215 | 35.01 | 9.8907 |

SSIMULACRA2: 5 sampled frames averaged. CVVDP: 540p downscale, 3s segment. CVVDP near-ties all four; the perceptual metric sees far less difference than VMAF/SSIMULACRA2.
