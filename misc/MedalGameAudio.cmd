@echo off
REM Single-pass encoding with Medal game audio (second audio stream only)

cd /d "%~dp0"

set "AUDIO_ENCODER=libopus -b:a 96k -vbr on -map 0:v -map 0:a:1"
set "OUTPUT_SUFFIX=_gameAudio"

call "..\delivery.cmd" %*