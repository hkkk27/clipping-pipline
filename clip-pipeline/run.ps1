<#
.SYNOPSIS
    One-command clipping pipeline: YouTube URL or local video in, captioned
    vertical short clips out. No manual steps.

.DESCRIPTION
    Wraps the proven-working podcli path documented in run-podcli.md:
    download/transcript -> heuristic clip selection -> cut -> face-tracked
    crop reframe -> burned-in captions -> export.

    AI-based clip scoring and title/description generation are skipped by
    design (PODCLI_AI_PROVIDER=api with no key set) — see run-podcli.md
    bug #2. This always uses the reliable heuristic path.

    Defaults to face-tracked crop (--crop speaker), which produces better
    output (the crop follows who's talking) but is slow: ~6-7 minutes per
    clip on this machine, dominated by Remotion's headless-Chromium caption
    render, not the face tracking itself — see face-crop-fix.md. It is NOT
    a hang, just genuinely slow; budget real time for -Top 5 (30-40+ min).
    Use -FastCrop to fall back to instant center-crop when speed matters
    more than tracking quality.

.PARAMETER Source
    A YouTube URL, or a path to a local video file already on disk.

.PARAMETER Transcript
    Path to a .vtt/.srt transcript for a local Source file. Required for
    local files: local Whisper transcription (whisper-cli, AVX-512 build)
    crashes with "Illegal instruction" on this machine's CPU — see
    run-podcli.md bug #1. Not needed for a YouTube Source; auto-captions
    are fetched automatically.

.PARAMETER OutputDir
    Where to write the final clips. Defaults to D:\content\podcli-clips\<slug>.

.PARAMETER Top
    Number of clips to produce. Default 5.

.PARAMETER FastCrop
    Use instant center-crop instead of the default face-tracked crop.
    Trades tracking quality for speed (seconds instead of minutes per clip).

.EXAMPLE
    .\run.ps1 -Source "https://www.youtube.com/watch?v=XXXXXXXXXXX"

.EXAMPLE
    .\run.ps1 -Source "C:\videos\episode.mp4" -Transcript "C:\videos\episode.en.vtt" -Top 3 -FastCrop
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$Source,

    [string]$Transcript,

    [string]$OutputDir,

    [int]$Top = 5,

    [switch]$FastCrop
)

# Deliberately not "Stop": podcli and yt-dlp write benign lines (version
# nags, progress) to stderr, and Stop turns those into terminating
# NativeCommandError even on exit code 0. Every native call below is
# checked via $LASTEXITCODE instead.
$ErrorActionPreference = "Continue"

function Fail($msg) {
    Write-Host "ERROR: $msg" -ForegroundColor Red
    exit 1
}

# --- 0. Preflight ---------------------------------------------------------

$podcli = Get-Command podcli -ErrorAction SilentlyContinue
if (-not $podcli) {
    Fail "podcli not found on PATH. See run-podcli.md#install."
}

$claudeCmd = "$env:APPDATA\npm\claude.cmd"
if (Test-Path $claudeCmd) {
    $env:PODCLI_CLAUDE_PATH = $claudeCmd
}
# Force heuristic scoring — the Claude CLI subprocess path hangs on this
# machine (see run-podcli.md bug #2). This fails the AI chain instantly
# with no ANTHROPIC_API_KEY set, and falls through to heuristics with no
# wasted time.
$env:PODCLI_AI_PROVIDER = "api"

$work = Join-Path $env:TEMP "clip-pipeline-run"
New-Item -ItemType Directory -Force -Path $work | Out-Null
$emptyStdin = Join-Path $work "empty.txt"
if (-not (Test-Path $emptyStdin)) {
    New-Item -ItemType File -Path $emptyStdin | Out-Null
}

# --- 1. Resolve source: URL -> download + captions, or local file ---------

$isUrl = $Source -match '^https?://'

if ($isUrl) {
    $ytdlp = Get-Command yt-dlp -ErrorAction SilentlyContinue
    if (-not $ytdlp) {
        Fail "yt-dlp not found on PATH. Install with: pip install yt-dlp"
    }

    Write-Host "Downloading video + captions..." -ForegroundColor Cyan
    $videoTemplate = Join-Path $work "episode.%(ext)s"

    & yt-dlp -f "bv*[height<=720]+ba/b[height<=720]" `
        --merge-output-format mp4 `
        --write-auto-sub --sub-lang en --sub-format vtt `
        -o $videoTemplate `
        $Source
    if ($LASTEXITCODE -ne 0) { Fail "yt-dlp failed to download source video/captions." }

    $videoPath = Get-ChildItem $work -Filter "episode.mp4" | Select-Object -First 1 -ExpandProperty FullName
    $transcriptPath = Get-ChildItem $work -Filter "episode.en.vtt" | Select-Object -First 1 -ExpandProperty FullName

    if (-not $videoPath) { Fail "Downloaded video not found in $work." }
    if (-not $transcriptPath) {
        Write-Host "No auto-captions available. podcli will transcribe locally instead (slower; whisper-cli crashes on this CPU, see run-podcli.md). Continuing without a transcript file." -ForegroundColor Yellow
    }
} else {
    if (-not (Test-Path $Source)) { Fail "Local source file not found: $Source" }
    $videoPath = (Resolve-Path $Source).Path

    if (-not $Transcript) {
        Fail "Local video needs -Transcript. Local Whisper transcription crashes on this machine (AVX-512 illegal instruction, see run-podcli.md bug #1). Pull captions instead: yt-dlp --write-auto-sub --sub-lang en --skip-download --sub-format vtt -o episode.%(ext)s YOUR_SOURCE_URL"
    }
    if (-not (Test-Path $Transcript)) { Fail "Transcript file not found: $Transcript" }
    $transcriptPath = (Resolve-Path $Transcript).Path
}

# --- 2. Output dir ----------------------------------------------------------

if (-not $OutputDir) {
    $slug = [IO.Path]::GetFileNameWithoutExtension($videoPath) -replace '[^a-zA-Z0-9\-]+', '-'
    $OutputDir = "D:\content\podcli-clips\$slug"
}
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

# --- 3. Run podcli (piped stdin avoids the console-picker crash —
#        see run-podcli.md bug #3) -----------------------------------------

if ($FastCrop) {
    Write-Host "Processing with podcli (heuristic scoring, center-crop, captions)..." -ForegroundColor Cyan
    $cropArgs = @("--crop", "center", "--no-speakers")
} else {
    Write-Host "Processing with podcli (heuristic scoring, face-tracked crop, captions)..." -ForegroundColor Cyan
    Write-Host "Face-tracked crop is slow (~6-7 min/clip, dominated by caption rendering, not a hang - see face-crop-fix.md). Use -FastCrop for instant center-crop instead." -ForegroundColor Yellow
    $cropArgs = @("--crop", "speaker")
}

$podcliArgs = @(
    "process", $videoPath,
    "--format", "vertical",
    "--top", $Top,
    "--output", $OutputDir
) + $cropArgs
if ($transcriptPath) {
    $podcliArgs += @("-t", $transcriptPath)
}

Get-Content $emptyStdin | & podcli @podcliArgs
if ($LASTEXITCODE -ne 0) { Fail "podcli process failed. Check output above." }

$clips = Get-ChildItem $OutputDir -Filter "*.mp4" -ErrorAction SilentlyContinue
if (-not $clips) {
    Fail "podcli exited cleanly but produced no clips. Check output above (a common cause: -Transcript doesn't match Source's timeline, e.g. a full-episode transcript against an already-cut short clip)."
}

Write-Host ""
Write-Host "Done. Clips in: $OutputDir" -ForegroundColor Green
$clips | ForEach-Object { Write-Host "  - $($_.Name)" }
