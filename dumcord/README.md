# Dumcord 20MB compression scripts

I have it dump the output here so it doesn't get lost in my source folder.

## Uses libx265 medium by default

I use h265/HEVC with libx265 on medium preset as this is faster and better quality than h264 on veryslow preset. Libx265 on slow preset is signficantly slower.

- libx264 | Preset: veryslow | Time: 153s | VMAF: 43.471596 
- libx265 | Preset: medium | Time: 89s | VMAF: 52.94434 
- libx265 | Preset: slow | Time: 235s | VMAF: 59.50313

## Why not other codecs?

CPU encoding always yields better quality than hardware, even with `hevc_nvenc` 2 pass at `p7` preset. At prior 10MB limit, `nvenc` quality does not look good.

Dumcord on iOS does not appear to support VP9 (webm or otherwise).

AV1 update (2026-12-19): Discord added AV1 support on all platforms in
July 2025, but playback is gated by hardware decode. iPhone 15 Pro/Max
(A17 Pro) and every iPhone 16/17 model decode AV1 in hardware; iPhone 14
and earlier and standard iPhone 15 have no AV1 decoder and iOS ships no
software decoder, so AV1 does not play there at all. ProMotion (120Hz)
iPhones should be able to show 120fps, and 1080p120 is within AV1
hardware decode pixel-rate, but 120fps playback in Discord's iOS player
is unverified. Compatibility ranking: H.264 > HEVC > AV1.

## Images

Crushes dark areas for better compression:
`ffmpeg -i input.JPG -vf "noise=alls=18:allf=t+u,curves=all='0/0 0.2/0 1/1'" -pix_fmt yuv420p output%03d.jpg`