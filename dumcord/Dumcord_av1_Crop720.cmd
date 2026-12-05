@echo off
cd /d "%~dp0"

set "VIDEO_ENCODER=libsvtav1 -preset 4"
set "AUDIO_ENCODER=libopus -map 0:a:0?"
set "AUDIO_BITRATE=64000"
set "OUTPUT_EXT=.webm"
set "VIDEO_FILTERS=-filter:v "crop=in_w:in_w:0:in_h*0.15625""
set "OUTPUT_SUFFIX=_crop720_dumcord"

call "Dumcord.cmd" %*
