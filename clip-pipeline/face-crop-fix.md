# `--crop speaker` hang — investigation results (2026-08-30)

## TL;DR

**Not a deadlock.** `--crop speaker` does complete end-to-end on this machine —
verified with a real `podcli process ... --crop speaker` run that produced a
correct 1080x1920 tracked-crop clip. But it is *pathologically slow* in a way
that is functionally indistinguishable from a hang: a single clip took
**395 seconds** (6.5 minutes) end-to-end, with long stretches of near-zero CPU
usage on the visible `python.exe` process, because it's blocked waiting on a
Node/Chromium subprocess (Remotion) that is itself stuck. No `ffmpeg.exe` is
visible during this stall because ffmpeg hasn't been invoked yet at that point
in the pipeline — matching the exact symptom in `run-podcli.md` bug #4.

For a real 5-clip run (`--top 5`) on a 50-minute episode, this can compound to
tens of minutes of apparent-hang time, which is almost certainly what was
originally observed and reported as "spins forever."

## What was ruled out

- **Raw YuNet/OpenCV DNN face detector** — confirmed fine (this was already
  tested in isolation before this investigation: 0.56s detector creation,
  0.27s per detect_faces call).
- **`_track_and_crop` in `video_processor.py`** (the dense-sampling,
  multi-threaded YuNet face-tracking loop, `services/video_processor.py`
  lines ~1127-1450) — reproduced directly by calling it in isolation against
  a real ~24-48s video with fake speaker-labeled words. It completed in
  27-30 seconds. Slow (see below) but not hung.
- **`local_reframe.py`'s dual `-map ... -f null -` ffmpeg invocation** — this
  looked suspicious (two outputs both directed at `-`/stdout in one ffmpeg
  command) but was tested directly with the installed ffmpeg build and works
  correctly; ffmpeg's null muxer handles both outputs fine, no stdout
  contention.
- **`face_analysis.py`'s `analyze_faces`** (full-episode face clustering,
  runs only during internal transcription, not when `-t <vtt>` is passed) —
  single-threaded, bounded to `sample_count <= 300`, no way to hang. Also not
  on the code path used by the documented working command, which always
  passes `-t`.
- **True infinite loop / deadlock** — none found. Every blocking call in the
  chain (`_track_and_crop`, `local_reframe`'s motion-analysis ffmpeg call,
  the main crop ffmpeg call, the Remotion subprocess) has an explicit,
  enforced timeout (`utils/proc.py`'s `run()` always passes `timeout=` into
  `subprocess.run`; `_render_with_remotion` uses
  `subprocess.run(cmd, timeout=600)`).

## Actual root cause

**Compounding, mostly-hidden slowness in two stages, not a hang:**

1. **Face-track sampling in `_track_and_crop`** spins up a
   `ThreadPoolExecutor` sized by `_face_detect_workers()`
   (`services/video_processor.py` line 1028) — on this 12-core machine that's
   up to 12 threads, **each constructing its own
   `cv2.FaceDetectorYN`** instance. OpenCV on this install reports
   `Parallel framework: Concurrency` (Microsoft's ConcRT), and each detector
   construction plus first-inference emits
   `Targets are not supported by the new graph engine for now` — the same
   warning flagged (but not explained) in run-podcli.md. In the reproduced
   run this stage alone took ~30 seconds for a <1-minute clip — construction
   and first-inference overhead is far higher in practice than the ~21ms
   estimate in the code's own comment (`_FACE_FRAMES_PER_WORKER` docstring,
   `services/video_processor.py` line ~1021-1025).

2. **The Remotion caption-render step** (`_render_with_remotion` in
   `services/clip_generator.py`, calling
   `runtime/remotion/render.mjs`) is the dominant cost. `render.mjs` sets
   `DELAY_RENDER_TIMEOUT_MS = 120_000` (2 minutes) and spawns headless
   Chromium renderer workers at `concurrency = min(cpus, 8)` via Remotion's
   `renderMedia`. In the reproduced run, this step silently ran long enough
   to hit its own internal timeout ("Remotion: 💡 Get help for this issue at
   https://remotion.dev/docs/timeout" / "Remotion: falling back to ASS for
   this clip") before podcli's outer 600-second subprocess timeout
   (`clip_generator.py` line ~622: `subprocess.run(cmd, ..., timeout=600)`)
   would have fired. During this entire stretch, the visible `python.exe`
   process shows **0% CPU growth** (confirmed by sampling `Get-Process -Id
   <pid> | Select CPU` twice, 5 seconds apart, during a live run: CPU time
   was frozen at 118.23s both times) because it is blocked inside
   `subprocess.run` waiting on `node.exe`, which is itself waiting on
   Chromium renderer workers. This is exactly the "CPU usage on the worker
   process drops to ~zero, no ffmpeg.exe spawns" symptom from run-podcli.md
   — ffmpeg genuinely hasn't been invoked yet at this point; the pipeline is
   still in the Python→Node→Chromium caption-rendering stage.

Neither stage has a bug that causes literal infinite blocking — both are
timeout-bounded — but together, per clip, the worst case is:
`~30-60s face-track` + `up to 120s per Remotion delayRender + however many
frame batches hit it before renderMedia gives up, bounded at 600s by the
outer timeout` + ASS fallback render + up to 2 QA "autofix" transition passes
(`_auto_fix_transition_jumps`, each up to `90s` scene-cut detection +
`300s` smoothing encode, `services/clip_generator.py` lines 233, 288-296).
For `--top 5` that is a plausible several-tens-of-minutes wait with long
CPU-idle stretches — easily read as "hung" by someone watching clip 1/5 and
giving up before the bounded timeouts actually fire.

## Reproduction

Direct call to `video_processor._track_and_crop()` against a real (non-
synthetic) 24-48s source with faces: completes in 27-30s, no hang.

Full `podcli process <video> -t <vtt> --crop speaker --format vertical --top 1
--no-cache --output <dir>` against a 48s test video (built by looping a real
face-containing clip) + a minimal hand-written `.vtt` transcript (no speaker
labels, matching the auto-caption transcripts used in the documented
workflow): completed successfully in **395.5 seconds**, producing a real
1080x1920 tracked-crop `.mp4`. Process tree during the stall showed
`podcli.exe` → `python.exe` (backend/cli.py, 40 threads, CPU frozen across a
5s sample) → `node.exe` running `remotion/render.mjs` with a `cropped.mp4`
already present in the temp work dir (proving the crop stage had already
finished and the stall was specifically in Remotion).

## Fix status: NOT FIXED

This was not patched. Reasoning:

- There is no single-line or small targeted defect to fix — both slow stages
  are already timeout-guarded by design; the "bug" is that the timeouts are
  long (120s x N Chromium workers, up to 600s outer) relative to how long a
  human will wait, and that nothing surfaces *why* Remotion is slow (likely
  headless Chromium cold-start/render performance on this machine, possibly
  GPU/sandbox related — not confirmed with certainty; would need Remotion's
  own verbose/`--log=verbose` output or a `test-render.mjs` isolated timing
  run to pin down which Chromium worker stage is slow).
- The existing workaround already documented in run-podcli.md
  (`--crop center --no-speakers`) sidesteps `_track_and_crop` entirely but
  NOT the Remotion caption stage — meaning the slow-Remotion problem affects
  every render regardless of crop strategy, and is a separate, likely
  bigger issue than "face-tracked crop hangs." That's worth flagging back:
  bug #4 as filed conflates two different things (face-tracking speed, and
  Remotion caption-render speed); the crop strategy itself is not the slow
  part in what was reproduced here.

## Next steps (for whoever picks this up)

1. Time the Remotion stage in isolation: run
   `node runtime/remotion/render.mjs --video <clip> --words <words.json>
   --style branded --output out.mp4` directly (bypassing podcli's Python
   layer entirely) with `time` and Remotion's own verbose logging, on a
   plain center-cropped clip, to confirm the caption stage — not face
   tracking — is the actual dominant cost even without `--crop speaker`.
2. If confirmed, this is a Remotion/Chromium performance issue on this
   machine, not a `--crop speaker` issue specifically — check GPU
   acceleration flags, antivirus interference with spawned headless Chrome,
   and whether `@remotion/compositor-win32-x64-msvc`'s bundled Chromium
   needs a specific `--disable-gpu` or similar flag for this hardware.
3. Consider lowering `DELAY_RENDER_TIMEOUT_MS` in `render.mjs` (currently
   120s) so a genuinely stuck Chromium worker fails fast into the ASS
   fallback instead of silently eating minutes per clip. This file lives in
   podcli's installed runtime (`runtime/remotion/render.mjs` line 58) and
   would need to be reapplied after any `podcli setup`/update — same caveat
   as any other direct patch to the vendored install.
4. Consider capping `_face_detect_workers()` (`services/video_processor.py`
   line 1028) lower than `min(12, cpu_count)` — e.g. via
   `PODCLI_FACE_WORKERS=4` — as a cheap experiment to see whether fewer,
   more efficient `FaceDetectorYN` threads reduce the ~30s face-track-sampling
   cost seen in reproduction. This is an env var already supported by the
   installed code, no patch needed to try it:
   `$env:PODCLI_FACE_WORKERS = "4"` before running `podcli process`.

## Files read / involved (all under `C:\Users\harsh\AppData\Local\podcli\runtime\backend`)

- `cli.py` — `cmd_process`, transcript loading, face_map plumbing
- `services/clip_generator.py` — `generate_clip`, `_render_with_remotion`
  (Remotion subprocess call + its 600s timeout)
- `services/video_processor.py` — `crop_to_vertical`, `_track_and_crop`,
  `_face_detect_workers`, `_detect_batch`
- `services/local_reframe.py` — `detect_local_speaker_reframe_plan` (split-
  screen mouth-motion planner; ruled out)
- `services/face_analysis.py` — `analyze_faces` (full-episode face
  clustering during transcription; ruled out, not on the `-t` code path)
- `services/face_detector.py` — `create_detector`/`detect_faces` (already
  confirmed fine before this investigation)
- `runtime/remotion/render.mjs` — Remotion caption render entry point,
  `DELAY_RENDER_TIMEOUT_MS`, `renderMedia` concurrency

No files were modified in the installed podcli runtime.
