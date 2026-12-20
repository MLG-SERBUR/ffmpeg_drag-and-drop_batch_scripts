@echo off
cd /d "%~dp0"

REM AV1 preset 8, 1 pass, native fps: fps quality while fast.
REM 1-pass AV1 can overshoot the size cap; adjust overhead if needed.
set "VIDEO_ENCODER=libsvtav1 -preset 8"
set "AUDIO_ENCODER=libopus -map 0:a:0?"
set "AUDIO_BITRATE=64000"
set "OUTPUT_EXT=.webm"
set "FPS_FILTER=none"

call "Dumcord.cmd" %*
