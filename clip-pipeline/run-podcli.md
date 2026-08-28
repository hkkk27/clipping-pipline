# podcli — clip generation engine

We use [podcli](https://podcli.com) for the actual video pipeline: transcribe →
select highlight moments → cut → reframe to 9:16 → burn in captions → export.
It's not vendored in this repo (it's a system-level install), but here's exactly
how it was set up and every gotcha hit along the way, so you don't have to
rediscover them.

## Install

```powershell
irm https://podcli.com/install.ps1 | iex
```

Installs to `%LOCALAPPDATA%\podcli`. Add `%LOCALAPPDATA%\podcli\bin` to PATH.

## Setup

```powershell
podcli setup --model base
```

This provisions: the Whisper model, a bundled Python 3.12 runtime, ffmpeg
(falls back to system PATH ffmpeg if the bundled download 404s — that's fine),
whisper-cli, Node, the Studio web UI, and Remotion (used for captions/thumbnails).

**Known issue:** on a slow/flaky connection, `podcli setup` can partially fail
(e.g. numpy/opencv fail to install into the bundled Python). If `podcli doctor`
shows the backend not resolving, find podcli's actual bundled Python directly:

```powershell
podcli doctor   # shows the "python:" path, e.g. ...\podcli\runtime\python\python.exe
```

Then install missing deps into *that exact interpreter* (not your system Python):

```powershell
& "C:\Users\<you>\AppData\Local\podcli\runtime\python\python.exe" -m pip install -r "C:\Users\<you>\AppData\Local\podcli\runtime\backend\requirements-runtime.txt"
```

## Known bugs hit during setup (and fixes)

### 1. `whisper-cli.exe` crashes with "Illegal instruction" (native transcription)

**Cause:** the bundled `whisper.cpp` binary is compiled expecting AVX-512.
Intel 12th/13th-gen "hybrid" CPUs (P-cores + E-cores) disable AVX-512 at the
firmware level even if some cores technically support it, because the P/E
cores aren't consistent — so any AVX-512 instruction segfaults.

**Fix:** don't use `--engine whispercpp`. Either:
- Use `--engine whisper-py` (needs `openai-whisper` + `torch` installed into
  podcli's bundled Python — works but is slow on CPU, ~1 hour+ for
  a 50-minute episode), or
- **Better:** skip local transcription entirely and pass a pre-fetched
  transcript with `-t`/`--transcript`. If the source is a YouTube video, pull
  its auto-captions instead of transcribing locally:

  ```bash
  yt-dlp --write-auto-sub --sub-lang en --skip-download --sub-format vtt \
      -o "episode.%(ext)s" "https://www.youtube.com/watch?v=VIDEO_ID"
  ```

  Then: `podcli process <video> -t episode.en.vtt ...`

### 2. Claude CLI scoring fails with `WinError 193: %1 is not a valid Win32 application`

**Cause:** on Windows, `claude` resolves via npm to two files — an extensionless
Unix-style shim and `claude.cmd`. podcli's `shutil.which("claude")`-based
auto-discovery can pick the extensionless shim, which Windows can't execute
directly.

**Fix:** force the correct path via env var:

```powershell
$env:PODCLI_CLAUDE_PATH = "C:\Users\<you>\AppData\Roaming\npm\claude.cmd"
```

**Status: not fully resolved.** Even with the path fixed, the Claude-based
clip-scoring step (`[3/4] Selecting moments with Claude`) stalled for over an
hour with no crash and no result, across 3 timeline buckets + a global pass.
Root cause not diagnosed — could be the `claude` subprocess itself waiting on
something that never arrives when spawned as a grandchild process. **Falling
back to heuristic scoring works reliably** — see below. If you want to debug
the Claude path further, check `services/claude_suggest.py` and
`services/ai_cli.py` in podcli's backend, and try running a single `claude
--print -p -` call manually in the exact same shell/env to see if it hangs
standalone.

To skip Claude scoring and go straight to heuristics without waiting:

```powershell
$env:PODCLI_AI_PROVIDER = "api"   # forces "api" mode; with no ANTHROPIC_API_KEY
                                    # set, this fails the chain instantly and
                                    # falls through to heuristic scoring —
                                    # no hang, no wasted time.
```

### 3. Interactive clip-review picker crashes: `NoConsoleScreenBufferError`

**Cause:** after clip selection, podcli tries to show an interactive
questionary picker (`_review_clips` in `cli.py`). It checks
`sys.stdin.isatty()` to decide whether to skip this — but under Git Bash's
pty, or when output is redirected to a file even in real PowerShell,
`isatty()` can still read `True`, so it tries to launch the picker anyway,
which then crashes because there's no real Windows console attached.

**Fix:** run via PowerShell (not Git Bash) and pipe stdin from an actual file
so `isatty()` correctly reads `False`:

```powershell
Get-Content path\to\empty.txt | podcli process <video> ...
```

Redirecting *output* alone (`*> log.txt`) is not enough — it still detaches
the console and crashes differently ("No Windows console found"). You need
piped *input*.

### 4. Face-tracked crop (`--crop speaker`) hangs during rendering

**Symptom:** rendering clip 1/5 spins forever — no `ffmpeg.exe` process ever
spawns, CPU usage on the worker process drops to ~zero. Not diagnosed further
(likely something in the OpenCV DNN face-detection step, possibly related to
warnings like `Targets are not supported by the new graph engine`).

**Fix (workaround, not a real fix):** use `--crop center --no-speakers`
instead of `--crop speaker`. Loses face-tracking (the crop won't follow who's
talking), but renders reliably. **This is the biggest open item** — revisit
face-tracked crop once there's time to actually debug the OpenCV DNN path.

## Working command (what actually produced clips)

```powershell
$env:PATH += ";$env:LOCALAPPDATA\podcli\bin"
$env:PODCLI_CLAUDE_PATH = "C:\Users\<you>\AppData\Roaming\npm\claude.cmd"
$env:PODCLI_AI_PROVIDER = "api"    # skip the Claude stall, use heuristics

Get-Content path\to\empty.txt | podcli process "<source video path>" `
    -t "<transcript.vtt>" `
    --crop center `
    --format vertical `
    --top 5 `
    --no-speakers `
    --output "<output dir>"
```

Produces N clips (`--top`), each as a plain `.mp4` and a
`_with_thumb...outro_scaled.mp4` branded variant, plus a `thumbnails/`
subfolder.

## What's NOT done yet

- **Claude-based clip scoring** — currently using heuristics (audio energy +
  laughter/reaction detection) only. Should be meaningfully better than
  heuristics if the stall (see bug #2) gets fixed.
- **Face-tracked reframe** — currently center-crop only (bug #4).
- **Titles / descriptions / tags generation** — podcli has commands for this
  (`generate-titles`, `generate-descriptions`) but they also depend on the
  Claude CLI integration, which is the same stalled path as clip scoring.
- **YouTube upload automation** — podcli's backend has
  `google-api-python-client` + `google-auth-oauthlib` installed (it has a
  `youtube` command built in), but no OAuth/channel has been configured and
  no upload has been tested yet.
- **End-to-end orchestration** — right now every stage is run manually. The
  goal ("drop in a video, everything else happens automatically") needs a
  wrapper script chaining: download → fetch transcript → process → (once
  scoring/titles work) generate metadata → upload.
