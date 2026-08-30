# Clipping Pipeline

Turns a long-form talking-head video (podcast, interview, stream) into short,
vertical (9:16), captioned clips for Shorts/Reels/TikTok — the "clip farming"
workflow, built to eventually run hands-off: drop in a video, get back
ready-to-upload clips with titles and tags.

Plus a separate, unrelated side tool for scraping public web pages with an LLM
(see [Web scraper](#web-scraper-scrapegraphai) below) — kept in this repo
because it was built in the same session, not because it's part of the video
pipeline.

## Status: core pipeline wrapped in one script — read this before continuing

**Working end-to-end today:** `clip-pipeline/run.ps1` — one command, from a
YouTube URL or a local video (+ transcript), to exported vertical clips with
burned-in captions. Wraps: download/transcript → clip selection (heuristic,
not AI-scored) → cut → face-tracked crop reframe (or center-crop with
`-FastCrop`) → burned-in captions → export. Produced 5 real clips from a test
episode this way (manually, before the script existed); the script itself is
validated on the argument-building, path-resolution, and error-handling
paths, and correctly reaches real podcli processing and correctly detects a
zero-clip export as a failure — but hasn't yet been run start-to-finish
against a fresh full episode (the original test episode's source video was
cleaned up after that run, only its transcript survived). Run it once against
a real episode before trusting it unattended.

**Not working / not built yet:**
- AI-based clip scoring (Claude CLI subprocess stalls — root-caused, not
  fixed, see below)
- Title/description/tag generation (blocked by the same Claude stall)
- YouTube upload automation (not started)

### Face-tracked crop — works, just slow (not actually a hang)

Re-investigated and corrected: `--crop speaker` is **not** hung — it was
directly reproduced end-to-end and completes, producing a correct
face-tracked vertical clip. It's just slow: ~6-7 minutes per clip on this
machine, and the dominant cost is podcli's Remotion/headless-Chromium caption
rendering step, not the face-tracking itself (which finishes in ~30s). This
affects *every* render, center-crop included — face-tracked crop just makes
it more noticeable because people watch clip 1/5 and give up before the
(long but bounded) timeouts fire. `run.ps1` now defaults to `--crop speaker`;
pass `-FastCrop` when speed matters more than tracking quality. Full
investigation, what was ruled out, and next steps for speeding up Remotion
are in **[`clip-pipeline/face-crop-fix.md`](clip-pipeline/face-crop-fix.md)**.

### The Claude CLI stall — root cause found

Confirmed by direct reproduction: `claude.cmd --print -p -` genuinely answers
correctly and fast (sub-second) even under podcli's exact subprocess call,
but the parent `subprocess.run`/`Wait-Job` call never returns — it hangs past
its own timeout. The `claude` process and any child fully exit (verified via
process listing) before the pipe read unblocks, so this is a Windows
pipe-handle-inheritance issue (something in the CLI's spawn chain holds the
stdout handle open transiently), not a shell/quoting bug — changing
`shell=True` vs a plain argv list made no difference.

There's no cheap fix for this from the podcli side. The reliable path is
switching podcli to call the Anthropic API directly (`PODCLI_AI_PROVIDER`
already supports `"api"` mode) instead of shelling out to the CLI — this
needs an `ANTHROPIC_API_KEY` (paid, usage-based) which isn't set up on this
machine. Until then, `run.ps1` deliberately forces heuristic scoring, which
works reliably and is what already produced real clips.

Full details, exact error messages, and the fixes/workarounds found for each
issue are in **[`clip-pipeline/run-podcli.md`](clip-pipeline/run-podcli.md)**.
Read that before touching the podcli setup — it'll save you re-discovering
several hours of debugging.

## Why this stack

- **[podcli](https://podcli.com)** does the actual video work: transcribe,
  score/select highlight moments, cut, reframe to vertical, burn in captions,
  export. Chosen over alternatives (ClipsAI, openshorts) because it runs
  entirely local/CPU (no GPU or Docker required) and has first-class Claude
  Code integration for the "smart" parts (clip scoring, titles) — a real
  differentiator over heuristic-only clippers, when that integration works.
- **yt-dlp** for downloading source video / pulling transcripts.
- Whisper transcription is **avoided** where possible — see the AVX-512 crash
  in the docs below. Prefer pulling YouTube's own auto-captions instead.

## Quick start

1. Install podcli — see [`clip-pipeline/run-podcli.md`](clip-pipeline/run-podcli.md#install)
2. Install yt-dlp: `pip install yt-dlp`
3. Run the one-command pipeline:
   ```powershell
   # From a YouTube URL — downloads video + auto-captions automatically
   .\clip-pipeline\run.ps1 -Source "https://www.youtube.com/watch?v=XXXXXXXXXXX"

   # From a local video — you must supply a matching transcript (local
   # Whisper transcription crashes on this machine, see run-podcli.md bug #1)
   .\clip-pipeline\run.ps1 -Source "C:\videos\episode.mp4" -Transcript "C:\videos\episode.en.vtt"

   # Faster, lower-quality crop (center-crop instead of face-tracked)
   .\clip-pipeline\run.ps1 -Source "https://www.youtube.com/watch?v=XXXXXXXXXXX" -FastCrop
   ```
   Clips land in `D:\content\podcli-clips\<slug>\` by default (`-OutputDir`
   to override), `-Top N` to control how many clips (default 5). Default crop
   is face-tracked (`--crop speaker`), which is slow — budget ~6-7 min/clip,
   see face-crop-fix.md — use `-FastCrop` for near-instant center-crop.

   `run.ps1` handles the env vars and workarounds from
   [`clip-pipeline/run-podcli.md`](clip-pipeline/run-podcli.md#working-command-what-actually-produced-clips)
   for you — see that file if you want to run podcli manually instead.

## Repo layout

```
clipping-pipeline/
  README.md                    ← you are here
  requirements.txt              ← Python deps for the scraper side
  clip-pipeline/
    run.ps1                     ← one-command pipeline: URL/video in, clips out
    run-podcli.md               ← podcli setup, every bug hit, and fixes
    face-crop-fix.md            ← face-tracked crop: why it's slow, not hung
  scrapegraph-example.py        ← standalone web scraper (see below)
```

Generated output (rendered clips, downloaded video, transcripts, logs) is
**not** committed — see `.gitignore`. Re-run the pipeline to regenerate it.

## Web scraper (ScrapeGraphAI)

A separate utility, not part of the video pipeline: scrapes a **public**
webpage using a plain-English prompt and an LLM, returns structured JSON.

```bash
pip install -r requirements.txt
```

Needs an LLM backend — either:
- **OpenRouter** (recommended, more reliable): set `OPENROUTER_API_KEY` in
  your environment before running. Never commit the key.
- **Local Ollama** (free, no key, weaker): `ollama pull llama3.2:3b`, no env
  var needed. Note: smaller local models (tested: `gemma3:1b`, `llama3.2:3b`)
  are unreliable at strictly following "output JSON only" instructions — they
  tend to write prose instead, which breaks the parser. OpenRouter models are
  meaningfully more reliable for this.

```bash
python scrapegraph-example.py
```

Edit the `source` URL and `prompt` in the script for your own use case.

**Scope limit — by design, not a TODO:** this only works on public,
non-login-walled pages. It does not and will not scrape LinkedIn, Instagram,
X, or Reddit — those require their official APIs for legitimate access.

## Next steps (suggested order)

1. **Get an `ANTHROPIC_API_KEY` and switch podcli to API mode** — unblocks AI
   clip scoring *and* title/description generation in one move, since the
   CLI-subprocess path is a Windows pipe bug with no cheap fix (see above).
2. **Speed up the Remotion caption-render stage** — the real bottleneck
   behind "face-tracked crop is slow" (it's slow for center-crop too, just
   less noticed). See `clip-pipeline/face-crop-fix.md` for concrete next
   steps (time Remotion in isolation, check headless-Chromium performance,
   consider lowering its internal render timeout).
3. **Run `run.ps1` against one full fresh episode** to confirm the
   one-command path works start to finish, not just its argument/error
   handling (validated so far, but not a full real render).
4. **Wire up YouTube upload** — podcli's backend already has the Google API
   libraries installed; needs OAuth credentials set up and a test upload run.
