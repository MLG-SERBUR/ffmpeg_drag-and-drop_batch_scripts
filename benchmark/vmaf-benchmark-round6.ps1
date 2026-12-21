# vmaf-benchmark-round6.ps1 - overhead VBR vs multipass VBR, round3 clip.
# Rows: NVENC VBR (maxrate 2x target) vs round3 CBR baseline,
# Bitrate formula unchanged from round3 (audio 96000 subtracted)
# for comparability, even though Dumcord now uses 64000.
# Future benchmarks: always full clip, never segments.
# Results: vmaf-benchmark-out/results-round6.tsv (separate file).
# Resumable: completed rows are skipped. Delete the tsv to rerun.
#
# Usage: .\benchmark\vmaf-benchmark-round6.ps1 <input-video> [segment-seconds]
#   segment defaults to the full input.
# Uses bundled benchmark/bin/ffmpeg+ffprobe if present, else PATH.
# VMAF via ab-av1 if present, else ffmpeg libvmaf filter if built in,
# else VMAF column is left blank with a warning.
param(
    [Parameter(Mandatory = $true)][string]$InputFile,
    [double]$SegmentSeconds = 0,
    [string]$OutDir = ".\vmaf-benchmark-out"
)
# Native tools (ffmpeg/ab-av1) log to stderr; on Windows PowerShell 5.1
# ErrorActionPreference Stop turns that into a terminating error.
# Use Continue and check $LASTEXITCODE explicitly instead.
$ErrorActionPreference = "Continue"

$binDir = Join-Path $PSScriptRoot "bin"
if (Test-Path (Join-Path $binDir "ffmpeg.exe")) { $env:PATH = "$binDir;$env:PATH" }

New-Item -ItemType Directory -Force -Path (Join-Path $OutDir "work") | Out-Null
$results = Join-Path $OutDir "results-round6.tsv"
if (-not (Test-Path $results)) {
    "test`tpreset`ttotal_s`tout_bytes`tvmaf`txpsnr_y" | Set-Content $results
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
        -vf "fps=60" -fps_mode cfr -c:v libx264 -crf 0 -preset veryfast $ref60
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

function Get-Xpsnr([string]$Ref, [string]$Distorted) {
    $out = ffmpeg -hide_banner -i $Distorted -i $Ref -lavfi `
        "[0:v]setpts=PTS-STARTPTS[dis];[1:v]setpts=PTS-STARTPTS[ref];[dis][ref]xpsnr" `
        -f null - 2>&1
    if (($out -join "`n") -match "XPSNR\s+y:\s+([0-9.]+)") { return $Matches[1] }
    return ""
}

function Invoke-Test([string]$Label, [string[]]$EncoderArgs, [string]$Ref = $ref60, [double]$BitrateScale = 1.0) {
    if (Select-String -Path $results -Pattern "^round6`t$Label`t" -Quiet) {
        Write-Host "skip $Label"; return
    }
    $dir = Join-Path $OutDir "work\round6_$Label"
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $outFile = Join-Path $dir "out.mp4"
    $rowBitrate = [math]::Floor($bitrate * $BitrateScale)
    Write-Host "=== $Label bitrate=$rowBitrate (scale $BitrateScale) ==="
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
    # CPU rows use system ffmpeg; NVENC rows use ffmpeg8, the older
    # build whose NVENC API matches the installed driver.
    $exe = if ($Label -like "nvenc*") { "ffmpeg8" } else { "ffmpeg" }
    & $exe -hide_banner -loglevel error -y -i $Ref -map 0:v:0 -an `
        @EncoderArgs -b:v $rowBitrate @extraArgs -fps_mode $fpsMode $outFile
    $sw.Stop()
    if ($LASTEXITCODE -ne 0) { Write-Host "FAIL $Label"; return }
    $total = [math]::Round($sw.Elapsed.TotalSeconds, 1)
    $bytes = (Get-Item $outFile).Length
    $vmaf = Get-Vmaf $Ref $outFile
    if (-not ($vmaf -match "^[0-9.]+$")) {
        Write-Host "FAIL $Label (no VMAF score)"; return
    }
    $xpsnr = Get-Xpsnr $Ref $outFile
    "round6`t$Label`t$total`t$bytes`t$vmaf`t$xpsnr" | Add-Content $results
    Write-Host "$Label total=${total}s vmaf=$vmaf xpsnr_y=$xpsnr bytes=$bytes"
}


# Rate-control rows. Baseline for comparison: round3
# nvenc_each_maxgop_native (CBR, maxrate=target, bufsize=2x)
# 32.7s / 20028788 bytes / VMAF 60.04568; 60cap 23.0s /
# 20215078 / 69.03581. Same clip and bitrate target required.

# --- native fps ---

# --- 60fps cap ---

# VBR maxrate unset/1.5x/1x crossed with bufsize 1x/2x/4x target.
Invoke-Test "nvenc_vbr_maxunset_buf1_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-bufsize","$($bitrate * 1)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_maxunset_buf1_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-bufsize","$($bitrate * 1)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_maxunset_buf2_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-bufsize","$($bitrate * 2)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_maxunset_buf2_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-bufsize","$($bitrate * 2)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_maxunset_buf4_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-bufsize","$($bitrate * 4)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_maxunset_buf4_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-bufsize","$($bitrate * 4)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_max15_buf1_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$([math]::Floor($bitrate * 1.5))","-bufsize","$($bitrate * 1)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_max15_buf1_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$([math]::Floor($bitrate * 1.5))","-bufsize","$($bitrate * 1)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_max15_buf2_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$([math]::Floor($bitrate * 1.5))","-bufsize","$($bitrate * 2)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_max15_buf2_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$([math]::Floor($bitrate * 1.5))","-bufsize","$($bitrate * 2)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_max15_buf4_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$([math]::Floor($bitrate * 1.5))","-bufsize","$($bitrate * 4)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_max15_buf4_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$([math]::Floor($bitrate * 1.5))","-bufsize","$($bitrate * 4)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_max10_buf1_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$bitrate","-bufsize","$($bitrate * 1)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_max10_buf1_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$bitrate","-bufsize","$($bitrate * 1)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_max10_buf2_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$bitrate","-bufsize","$($bitrate * 2)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_max10_buf2_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$bitrate","-bufsize","$($bitrate * 2)","-tag:v","hvc1")
Invoke-Test "nvenc_vbr_max10_buf4_native" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$bitrate","-bufsize","$($bitrate * 4)","-tag:v","hvc1") $refNative
Invoke-Test "nvenc_vbr_max10_buf4_60cap" @("-c:v","hevc_nvenc","-preset","p7","-tune","hq","-multipass","disabled","-rc-lookahead","27","-spatial-aq","0","-temporal-aq","0","-bf","4","-b_ref_mode","each","-g","100000","-no-scenecut","1","-pix_fmt","yuv420p","-profile:v","main","-rc","vbr","-maxrate","$bitrate","-bufsize","$($bitrate * 4)","-tag:v","hvc1")

Write-Host ""
Write-Host "=== results ($results) ==="
Get-Content $results
