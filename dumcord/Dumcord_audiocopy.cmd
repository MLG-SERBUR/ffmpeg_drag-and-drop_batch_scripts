@echo off
cd /d "%~dp0"

set "AUDIO_ENCODER=copy -map 0:a:0?"
set "AUDIO_BITRATE=128000"
set "OUTPUT_SUFFIX=_audiocopy"

REM --- CALL MASTER SCRIPT ---
call "Dumcord.cmd" %*
