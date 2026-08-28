# Clipping Pipeline

Turns a long-form talking-head video (podcast, interview, stream) into short,
vertical (9:16), captioned clips for Shorts/Reels/TikTok — the "clip farming"
workflow, built to eventually run hands-off: drop in a video, get back
ready-to-upload clips with titles and tags.

Plus a separate, unrelated side tool for scraping public web pages with an LLM
(see [Web scraper](#web-scraper-scrapegraphai) below) — kept in this repo
because it was built in the same session, not because it's part of the video
pipeline.

## Status: partially working — read this before continuing

**Working end-to-end today:** download/transcript → clip selection (heuristic,
not AI-scored) → cut → center-crop reframe → burned-in captions → export.
Produced 5 real clips from a test episode this way.

**Not working / not built yet:**
- AI-based clip scoring (Claude integration stalls — see docs below)
- Face-tracked reframe (hangs — falls back to center crop)
- Title/description/tag generation (blocked by the same Claude stall)
- YouTube upload automation (not started)
- One-command orchestration (every stage currently run manually)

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
2. Get a transcript for your source video (prefer YouTube auto-captions over
   local transcription — see the docs for why):
   ```bash
   pip install yt-dlp
   yt-dlp --write-auto-sub --sub-lang en --skip-download --sub-format vtt \
       -o "episode.%(ext)s" "<youtube-url>"
   ```
3. Run the pipeline (see the exact working command, with all env vars and
   workarounds, in [`clip-pipeline/run-podcli.md`](clip-pipeline/run-podcli.md#working-command-what-actually-produced-clips))

## Repo layout

```
clipping-pipeline/
  README.md                    ← you are here
  requirements.txt              ← Python deps for the scraper side
  clip-pipeline/
    run-podcli.md               ← podcli setup, every bug hit, and fixes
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

1. **Fix or route around the Claude CLI stall** (`clip-pipeline/run-podcli.md`
   bug #2) — this single fix unblocks AI clip scoring *and* title/description
   generation, the two biggest quality upgrades available.
2. **Debug the face-tracked crop hang** (bug #4) — center-crop works but can
   crop speakers out of frame.
3. **Wire up YouTube upload** — podcli's backend already has the Google API
   libraries installed; needs OAuth credentials set up and a test upload run.
4. **Wrap it all in one script/command** — `video in → clips + titles +
   uploaded, no manual steps`.
