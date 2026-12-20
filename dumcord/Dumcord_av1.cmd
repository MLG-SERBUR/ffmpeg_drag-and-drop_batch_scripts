@echo off
cd /d "%~dp0"

set "VIDEO_ENCODER=libsvtav1 -preset 4"
set "AUDIO_ENCODER=libopus -map 0:a:0?"
set "AUDIO_BITRATE=64000"
set "OUTPUT_EXT=.webm"
set "FPS_FILTER=none"

call "Dumcord.cmd" %*
