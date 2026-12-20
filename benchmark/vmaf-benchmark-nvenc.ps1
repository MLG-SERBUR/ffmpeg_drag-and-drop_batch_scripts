# vmaf-benchmark-nvenc.ps1 - NVENC vs current Dumcord setup, small test.
# Compares at the 20MB cap, single pass, 60fps cap and native fps:
#   x265_ultrafast_60cap  current Dumcord.cmd default (baseline)
#   nvenc_p7_hq_60cap     hevc_nvenc best-quality flags, tune hq
#   nvenc_p7_uhq_60cap    same with tune uhq, if ffmpeg/driver support it
# Results: vmaf-benchmark-out/results-nvenc.tsv (separate file).
# Resumable: completed rows are skipped. Delete the tsv to rerun.
#
# Usage: .\benchmark\vmaf-benchmark-nvenc.ps1 <input-video> [segment-seconds]
#   segment defaults to the full input.
# Uses bundled benchmark/bin/ffmpeg+ffprobe if present, else PATH.
# VMAF via ab-av1 if present, else ffmpeg libvmaf filter if built in,
# else VMAF column is left blank with a warning.
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [double]$SegmentSeconds = 0,
    [string]$OutDir = ".\vmaf-benchmark-out",
    [string]$NvencFfmpeg = "ffmpeg"
)
# Native tools (ffmpeg/ab-av1) log to stderr; on Windows PowerShell 5.1
# ErrorActionPreference Stop turns that into a terminating error.
# Use Continue and check $LASTEXITCODE explicitly instead.
$ErrorActionPreference = "Continue"

$binDir = Join-Path $PSScriptRoot "bin"
if (Test-Path (Join-Path $binDir "ffmpeg.exe")) { $env:PATH = "$binDir;$env:PATH" }

New-Item -ItemType Directory -Force -Path (Join-Path $OutDir "work") | Out-Null
$results = Join-Path $OutDir "results-nvenc.tsv"
if (-not (Test-Path $results)) {
    "test`tpreset`ttotal_s`tout_bytes`tvmaf" | Set-Content $results
}

$haveAbAv1 = [bool](Get-Command ab-av1 -ErrorAction SilentlyContinue)
$haveLibVmaf = [bool]((ffmpeg -hide_banner -filters 2>$null) -match " libvmaf ")
if (-not $haveAbAv1 -and -not $haveLibVmaf) {
    Write-Warning "No ab-av1 and ffmpeg has no libvmaf filter; VMAF will be blank."
}
$nvencHelp = (ffmpeg -hide_banner -h encoder=hevc_nvenc 2>$null) -join "`n"
$haveUhq = $nvencHelp -match "uhq"
if (-not $haveUhq) { Write-Warning "ffmpeg hevc_nvenc has no tune uhq; skipping uhq row." }

$duration = [double](ffprobe -v error -show_entries format=duration -of csv=p=0 $InputFile)
if ($SegmentSeconds -gt 0) { $duration = $SegmentSeconds }
# Dumcord formula: ((target_bytes * 8) / duration) - audio_bitrate
$bitrate = [math]::Floor((20400000 * 8 / $duration) - 96000)
Write-Host "input=$InputFile duration=${duration}s bitrate cap20=$bitrate"
$nvidiaSmi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
if ($nvidiaSmi) { nvidia-smi --query-gpu=name,driver_version --format=csv,noheader }

# 60fps-cap reference (lossless), shared with the bash benchmarks.
# Threshold 0.0165, NOT 0.0166667: float compare against PTS timebase
# otherwise keeps every 3rd frame of a 120fps source.
$refNative = Join-Path $OutDir "ref_native.mp4"
$ref60 = Join-Path $OutDir "ref_60cap.mkv"
$refMeta = Join-Path $OutDir "ref_meta.txt"
$inputItem = Get-Item $InputFile
$metaNow = "$($inputItem.FullName)|$($inputItem.Length)|$SegmentSeconds"
if ((Test-Path $refMeta) -and ((Get-Content $refMeta -Raw).Trim() -ne $metaNow)) {
    Write-Host "input changed; recreating references"
    Remove-Item $refNative, $ref60 -ErrorAction SilentlyContinue
}
$metaNow | Set-Content $refMeta
if (-not (Test-Path $refNative)) {
    $segArgs = @()
    if ($SegmentSeconds -gt 0) { $segArgs = @("-t", "$SegmentSeconds") }
    ffmpeg -hide_banner -loglevel error -y -i $InputFile @segArgs `
        -map 0:v:0 -an -c:v copy $refNative
    if ($LASTEXITCODE -ne 0) { throw "reference creation failed" }
}
if (-not (Test-Path $ref60)) {
    ffmpeg -hide_banner -loglevel error -y -i $refNative -map 0:v:0 -an `
        -vf "select='isnan(prev_selected_t)+gte(t-prev_selected_t,0.0165)'" `
        -fps_mode passthrough -c:v libx264 -crf 0 -preset veryfast $ref60
    if ($LASTEXITCODE -ne 0) { throw "60cap reference creation failed" }
}

function Get-Vmaf([string]$Ref, [string]$Distorted) {
    if ($haveAbAv1) {
        return (ab-av1 vmaf --reference $Ref --distorted $Distorted `
            --vmaf-fps 0 --vmaf-scale none 2>$null | Select-Object -Last 1) -as [string]
    }
    if ($haveLibVmaf) {
        $out = ffmpeg -hide_banner -i $Distorted -i $Ref -lavfi `
            "[0:v]setpts=PTS-STARTPTS[dis];[1:v]setpts=PTS-STARTPTS[ref];[dis][ref]libvmaf=shortest=true:ts_sync_mode=nearest" `
            -f null - 2>&1
        if ($out -match "VMAF score: ([0-9.]+)") { return $Matches[1] }
    }
    return ""
}

function Invoke-Test([string]$Label, [string[]]$EncoderArgs, [string]$Ref = $ref60) {
    if (Select-String -Path $results -Pattern "^nvenc`t$Label`t" -Quiet) {
        Write-Host "skip $Label"; return
    }
    $dir = Join-Path $OutDir "work\nvenc_$Label"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $outFile = Join-Path $dir "out.mp4"
    Write-Host "=== $Label bitrate=$bitrate ==="
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    # NVENC rate control budgets by container framerate; 60cap reference
    # carries 120fps timestamps, halving output size without -r 60 hint
    # (x265 equivalent: fps=60 in x265-params).
    $extraArgs = @(); $fpsMode = "passthrough"
    if ($Label -like "nvenc*60cap*") {
        # -r 60 contradicts passthrough; cfr verified to keep the exact
        # 909-frame sequence of the 60cap reference.
        $extraArgs = @("-r", "60"); $fpsMode = "cfr"
    }
    # CPU rows use system ffmpeg; only NVENC needs the older build
    # whose NVENC API matches the installed driver.
    $exe = if ($Label -like "nvenc*") { $NvencFfmpeg } else { "ffmpeg" }
    & $exe -hide_banner -loglevel error -y -i $Ref -map 0:v:0 -an `
        @EncoderArgs -b:v $bitrate @extraArgs -fps_mode $fpsMode $outFile
    $sw.Stop()
    if ($LASTEXITCODE -ne 0) { Write-Host "FAIL $Label"; return }
    $total = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    $bytes = (Get-Item $outFile).Length
    $vmaf = Get-Vmaf $Ref $outFile
    if (-not ($vmaf -match "^[0-9.]+$")) {
        Write-Host "FAIL $Label (no VMAF score)"; return
    }
    "nvenc`t$Label`t$total`t$bytes`t$vmaf" | Add-Content $results
    Write-Host "$Label total=${total}s vmaf=$vmaf bytes=$bytes"
}

# Current Dumcord.cmd default.
Invoke-Test "x265_ultrafast_60cap" @(
    "-c:v", "libx265", "-preset", "ultrafast", "-tag:v", "hvc1",
    "-x265-params", "open-gop=1:fps=60")

# NVENC best quality: p7 + multipass fullres + lookahead + AQ + B-ref.
# -maxrate/-bufsize constrain VBR to the fixed-size target.
$nvencCommon = @(
    "-c:v", "hevc_nvenc", "-preset", "p7",
    "-multipass", "fullres", "-rc-lookahead", "32",
    "-spatial-aq", "1", "-temporal-aq", "1", "-aq-strength", "10",
    "-bf", "4", "-b_ref_mode", "middle",
    "-rc", "vbr", "-maxrate", "$bitrate", "-bufsize", "$($bitrate * 2)",
    "-tag:v", "hvc1")
Invoke-Test "nvenc_p7_hq_60cap" ($nvencCommon + @("-tune", "hq"))
if ($haveUhq) {
    # uhq auto-enables lookahead/temporal filtering; flags kept for parity.
    Invoke-Test "nvenc_p7_uhq_60cap" ($nvencCommon + @("-tune", "uhq"))
}

# Native fps variants.
Invoke-Test "x265_ultrafast_native" @(
    "-c:v", "libx265", "-preset", "ultrafast", "-tag:v", "hvc1",
    "-x265-params", "open-gop=1") $refNative
Invoke-Test "nvenc_p7_hq_native" ($nvencCommon + @("-tune", "hq")) $refNative
if ($haveUhq) {
    Invoke-Test "nvenc_p7_uhq_native" ($nvencCommon + @("-tune", "uhq")) $refNative
}


# --- Ablations from external research (2026-12-20) ---
# AQ-off baseline: multipass disabled, lookahead 27 (31-bf clamp),
# bf 4 middle, 2s GOP, CBR. Variants isolate one flag each.
function New-NoAqArgs([int]$Gop, [string[]]$Extra = @()) {
    return @("-c:v", "hevc_nvenc", "-preset", "p7", "-tune", "hq",
        "-multipass", "disabled", "-rc-lookahead", "27",
        "-spatial-aq", "0", "-temporal-aq", "0",
        "-bf", "4", "-b_ref_mode", "middle", "-g", "$Gop",
        "-pix_fmt", "yuv420p", "-profile:v", "main",
        "-rc", "cbr", "-maxrate", "$bitrate",
        "-bufsize", "$($bitrate * 2)", "-tag:v", "hvc1") + $Extra
}
Invoke-Test "nvenc_p7_hq_noaq_60cap" (New-NoAqArgs 120)
Invoke-Test "nvenc_p7_hq_noaq_mp_60cap" (New-NoAqArgs 120 @("-multipass", "fullres"))
Invoke-Test "nvenc_p7_hq_spatial8_60cap" (New-NoAqArgs 120 @("-spatial-aq", "1", "-aq-strength", "8"))
Invoke-Test "nvenc_p7_hq_temporal_60cap" (New-NoAqArgs 120 @("-temporal-aq", "1"))
Invoke-Test "nvenc_p7_hq_bf5_60cap" (New-NoAqArgs 120 @("-bf", "5", "-rc-lookahead", "26"))
Invoke-Test "nvenc_p7_hq_each_60cap" (New-NoAqArgs 120 @("-b_ref_mode", "each"))
Invoke-Test "nvenc_p7_hq_longgop_60cap" (New-NoAqArgs 600)
Invoke-Test "nvenc_p7_hq_noaq_native" (New-NoAqArgs 240) $refNative
if ($haveUhq) {
    # Clean UHQ: no inherited AQ/manual lookahead; uhq sets its own
    # structure. extra_sei 0 avoids a driver EOF crash with SEI input.
    $uhqClean = @("-c:v", "hevc_nvenc", "-preset", "p7", "-tune", "uhq",
        "-bf", "5", "-b_ref_mode", "middle", "-extra_sei", "0",
        "-pix_fmt", "yuv420p", "-profile:v", "main",
        "-rc", "cbr", "-maxrate", "$bitrate",
        "-bufsize", "$($bitrate * 2)", "-tag:v", "hvc1")
    Invoke-Test "nvenc_p7_uhq_clean_60cap" ($uhqClean + @("-g", "120"))
    Invoke-Test "nvenc_p7_uhq_clean_native" ($uhqClean + @("-g", "240")) $refNative
}

Write-Host ""
Write-Host "=== results ($results) ==="
Get-Content $results
