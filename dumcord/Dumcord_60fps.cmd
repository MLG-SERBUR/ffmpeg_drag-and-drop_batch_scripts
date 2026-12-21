@echo off
cd /d "%~dp0"

REM higher per-frame quality at the same bitrate.

set "VIDEO_FILTERS=-filter:v fps=60"

REM Set plain CFR.
REM Never combine -fps_mode cfr with
REM -copytb 1 -enc_time_base demux
REM timestamps collapse and frames duplicate massively.
set "VIDEO_TIMING_OPTIONS=-fps_mode cfr"

call "Dumcord.cmd" %*
