@echo off
cd /d "%~dp0"

set "AUDIO_ENCODER=copy -an"
set "OUTPUT_SUFFIX=_av1_noAudio"
set "OUTPUT_EXT=.mp4"

call "%~dp0..\delivery.cmd" %*
