# GPU encoding quality at a fixed size cap

Recommended encoding options for compressing gaming clips to a 20MB cap (Discord) as fast as possible with minimal loss in quality and reasonable compatibility (H265).

## Fastest, best quality per second:

```
-hwaccel cuda -hwaccel_output_format cuda -c:v hevc_nvenc -preset p7 -tune hq -multipass disabled -rc-lookahead 27 -spatial-aq 0 -temporal-aq 0 -bf 4 -b_ref_mode each -g 100000 -no-scenecut 1 -profile:v main -rc vbr -b:v <bitrate> -maxrate <bitrate> -bufsize <4x bitrate> -tag:v hvc1
```

- `-hwaccel cuda -hwaccel_output_format cuda`: GPU decode, frames stay on GPU (zero-copy). CPU filters cannot take CUDA frames; drop the output format for those.
- `-preset p7`: slowest/best NVENC preset (default p4).
- `-tune hq`: (default) high-quality tuning.
- `-multipass disabled`: (default) no per-frame second pass.
- `-rc-lookahead 27`: frames examined ahead for rate control (default 0).
- `-spatial-aq 0 -temporal-aq 0`: (default) adaptive quantization off.
- `-bf 4`: up to 4 consecutive B-frames (default: preset decides).
- `-b_ref_mode each`: every B-frame usable as reference (default: preset decides).
- `-g 100000 -no-scenecut 1`: effectively one GOP, no scene-cut keyframes.
- `-profile:v main`: HEVC Main profile (default: input decides).
- `-rc vbr`: (default) variable bitrate.
- `-b:v <bitrate>`: average target, soft goal (default: 2M).
- `-maxrate <bitrate> -bufsize <4x bitrate>`: VBV clamps, refill rate = target, buffer capacity 4s of target.
- `-tag:v hvc1`: iOS playback tag.

Findings:

- AQ hurts: spatial AQ -0.71 VMAF, temporal AQ -0.05, against no-AQ at the same speed.
- `b_ref_mode each` and long/max GOP each add quality at no speed cost, and they stack. Max GOP (`-g 100000 -no-scenecut 1`) beat long GOP. Long GOP cost is seeking lag.
- Hardware decode (`-hwaccel cuda -hwaccel_output_format cuda`) is nearly same speed, byte-identical output. Zero-copy (`-hwaccel_output_format cuda`) was the same again. The older CUVID decoders (`hevc_cuvid`) use the same NVDEC hardware and only add decode-time crop/resize/deinterlace. Turing cannot AV1-decode; that falls back to CPU.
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

## Accounting for Overhead

Rate-control variants on the each+maxgop baseline with only the 39 second clip. Target bitrate is a soft goal; maxrate (decoder-buffer refill rate) and bufsize (buffer capacity, initial fullness allows bursts above maxrate) are the hard clamps. Looser clamps overshoot with no quality improvement.

- VBR max1 buf4 fits (-1.17% native, -0.18% 60cap vs cap, before audio) with best fitting VMAF.
- VBR max2 overshoots +8.25%/+5.38%; scaled down to fit it roughly ties max1 buf4. Multipass adds ~0.2-0.4 VMAF, same overshoot, slower.
- Infinite buf (buf64) max1 overshoots +16% with worse VMAF than buf4. Bufsize is load-bearing.

### Fits cap, sorted by VMAF:

| preset | time (s) | size (bytes) | VMAF | XPSNR Y |
|---|---|---|---|---|
| nvenc_vbr_max10_buf4_60cap | 22.8 | 20363431 | 69.16044 | - |
| nvenc_vbr_max10_buf2_60cap | 22.8 | 20215078 | 69.03581 | - |
| nvenc_vbr_max10_buf1_60cap | 22.8 | 20049958 | 68.98175 | - |
| nvenc_vbr_max2_multipass_fit_60cap | 22.9 | 20041110 | 68.806915 | 25.0935 |
| nvenc_vbr_max2_buf4_fit_60cap | 22.7 | 20072865 | 68.75971 | 25.0764 |
| nvenc_vbr_max15_buf2_fit_60cap | 22.8 | 20064045 | 68.69411 | 25.0748 |
| nvenc_vbr_max10_buf4_fit_60cap | 22.8 | 19184256 | 67.919975 | 25.0160 |
| nvenc_vbr_max2_s90_60cap | 22.8 | 19261006 | 67.76093 | - |
| nvenc_cbr_buf2_fit_60cap | 22.7 | 19003648 | 67.73804 | 25.0020 |
| nvenc_vbr_max10_buf4_native | 32.7 | 20161864 | 60.178722 | - |
| nvenc_vbr_max2_multipass_fit_native | 38.5 | 20289057 | 60.161102 | 23.6588 |
| nvenc_vbr_max10_buf2_native | 32.6 | 20028788 | 60.04568 | - |
| nvenc_vbr_max2_buf4_fit_native | 32.6 | 20291666 | 59.823097 | 23.6146 |
| nvenc_vbr_max15_buf2_fit_native | 32.5 | 20266677 | 59.81698 | 23.6174 |
| nvenc_vbr_max10_buf1_native | 32.7 | 19829453 | 59.79525 | - |
| nvenc_vbr_max2_s90_la32_native | 32.7 | 19895909 | 59.291836 | - |
| nvenc_vbr_max10_buf4_fit_native | 32.5 | 18592059 | 58.033676 | 23.4383 |
| nvenc_cbr_buf2_fit_native | 32.5 | 18441975 | 58.006977 | 23.4281 |

Lookahead 32 tested 2026-12-21 (native, max1 buf4): not clamped to 27, VMAF 60.177 vs 27's 60.179, XPSNR-Y 23.674 vs 23.678, +2,430 bytes. Keep 27.

### Overshoots cap, sorted by VMAF:

| preset | time (s) | size (bytes) | VMAF | XPSNR Y |
|---|---|---|---|---|
| nvenc_vbr_max2_multipass_60cap | 23.1 | 21483789 | 70.46065 | - |
| nvenc_vbr_max2_60cap | 22.9 | 21497025 | 70.27479 | - |
| nvenc_vbr_maxunset_buf1_60cap | 22.8 | 21497025 | 70.27479 | - |
| nvenc_vbr_max2_buf64_60cap | 22.7 | 21497026 | 70.27479 | 25.2542 |
| nvenc_vbr_max15_buf1_60cap | 22.9 | 21484048 | 70.24626 | - |
| nvenc_vbr_max15_buf2_60cap | 22.8 | 21484048 | 70.24626 | - |
| nvenc_vbr_max15_buf4_60cap | 22.8 | 21484048 | 70.24626 | - |
| nvenc_vbr_maxunset_buf2_60cap | 23 | 21489739 | 70.17833 | - |
| nvenc_vbr_maxunset_buf4_60cap | 22.8 | 21489740 | 70.17833 | - |
| nvenc_vbr_max4_buf64_60cap | 22.7 | 21492585 | 70.16609 | 25.2487 |
| nvenc_vbr_max1_buf64_60cap | 22.7 | 23922387 | 68.03344 | 24.9543 |
| nvenc_vbr_max2_multipass_native | 38.5 | 22102006 | 62.58917 | - |
| nvenc_vbr_max15_buf2_native | 32.7 | 22090251 | 62.222214 | - |
| nvenc_vbr_max15_buf4_native | 32.6 | 22090251 | 62.222214 | - |
| nvenc_vbr_max15_buf1_native | 32.7 | 22086514 | 62.1965 | - |
| nvenc_vbr_max2_native | 32.4 | 22083084 | 62.1578 | - |
| nvenc_vbr_maxunset_buf1_native | 32.5 | 22083084 | 62.1578 | - |
| nvenc_vbr_max2_buf64_native | 32.6 | 22083085 | 62.1578 | 23.8791 |
| nvenc_vbr_maxunset_buf2_native | 32.5 | 22059355 | 62.099113 | - |
| nvenc_vbr_maxunset_buf4_native | 32.5 | 22059356 | 62.099113 | - |
| nvenc_vbr_max4_buf64_native | 32.7 | 22069038 | 61.939964 | 23.8643 |
| nvenc_vbr_max1_buf64_native | 32.7 | 23686745 | 58.502472 | 23.3083 |
