@echo off
cd /d "%~dp0"

REM Dumcord default with a 60fps CFR cap: higher per-frame quality
REM at the same bitrate, cadence loss on higher-fps sources.
set "FPS_FILTER=-filter:v fps=60"
REM Replace Dumcord's default timing bundle
REM (-copyts -copytb 1 -enc_time_base demux -fps_mode passthrough,
REM preserves source VFR timestamps) with plain CFR, matching the
REM benchmark 60cap rows. Never combine -fps_mode cfr with
REM -copytb 1 -enc_time_base demux: timestamps collapse and
REM frames duplicate massively.
set "VIDEO_TIMING_OPTIONS=-fps_mode cfr"

call "Dumcord.cmd" %*
