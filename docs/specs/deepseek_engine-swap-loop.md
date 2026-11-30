# The engine swap loop

What one frame actually costs, in code order, with the measurements we have. Scope is
`Engine.swap()` and the `FrameWorker.process_frame()` it drives; the recorder, the
backend worker fan-out and the tunnel are neighbours, not subjects.

## Two public surfaces

`visoswap/engine.py` exposes `swap()` (line 412). It is the single-frame entry point the
backend, the recorder and the tests all call.

It deliberately does **not** go through `FrameWorker.run()`. Plan 01-04 deleted the
display path out of `run()`, which left the processed frame sitting on the worker
instance with no exit route; `swap()` *is* that exit route, and its docstring says so.
That makes it the seam between Phase 1 (engine) and Phase 2 (backend).

## Per-frame sequence in `swap()`

```
1. guard          no target faces -> RuntimeError
2. embed source   _source_embedding_store(source_path)         [memoised]
3. assign         per face card: card.assign([store], merge_method)
                  context.parameters[face_id] = project settings + overrides
4. read frame     self._read_frame(frame_number)               [VideoReader, sequential]
5. downscale      _processing_frame(frame_bgr, target_width)   [never upscales]
6. BGR -> RGB     np.ascontiguousarray(frame_bgr[..., ::-1])
7. build worker   FrameWorker(frame_rgb, context, n, is_single_frame=True)
8. process        worker.process_frame()                       [the real pipeline]
9. upscale back   cv2.resize(..., INTER_LANCZOS4) if target_width used
10. return        np.ascontiguousarray(swapped)
```

Steps 7-8 carry the cost. Steps 5 and 9 are the frame-boundary resize: everything in
between runs on fewer pixels, then the result is restored to native dimensions so the
recorder and the overlay never observe a different geometry. The rule matches
`backend/workers/generation_worker._processing_width` so the two paths cannot disagree
about what one project row means.

## Inside `process_frame()` — `processors/workers/frame_worker.py:210`

The `StageProfiler` marks give the order and, when profiling, the time:

| stage | line | what happens |
|---|---|---|
| *(pre)* | 210-248 | numpy -> torch, HWC->CHW, upload to VRAM; pad frames smaller than 512 up to 512 |
| **upload** | 249 | frame resident on GPU |
| **detect** | 280 | `run_detect()` — RetinaFace at a fixed 512x512; optional rotation sweep `[0,90,180,270]` |
| **recognize** | 297 | `run_recognize_direct()` — ArcFace at 112x112, only when identity matching is on |
| **swap** | 328 | `swap_core()` per matched face -> `(img, original_face, swap_mask)` |
| **post** | 346 | paste-back, colour transfer, face editor, restorer |
| **download** | 349 | GPU -> host copy |

`swap_core()` carries three finer marks: `sw_prep` (734), `sw_model` (763), `sw_masks`
(899).

**`swap_core()` runs even when the "Swap Faces" toggle is off.** The code comments say
why: it also returns the original face and the mask the rest of the pipeline needs. The
cost is therefore unconditional, which matters when profiling a restorer-only or
editor-only run — part of what you measure is swap work you did not ask for.

## Fixed shapes — no dynamic-shape tax

Every model runs one fixed input, so ONNX Runtime never rebuilds its cuDNN plan mid-clip:

| model | shape | file |
|---|---|---|
| RetinaFace detector | `(512, 512)` | `models_processor.py:441` |
| Inswapper128 | `(1,3,128,128)` | `face_swappers.py:205` |
| GFPGAN v1.4 | `(1,3,512,512)` | `face_restorers.py:150` |
| ArcFace | 112x112 | `run_recognize_direct` |

`target_width` shrinks the *frame*, not these tensors: detection still resizes its crop
to 512. The plan-rebuild-per-new-shape cost that dominates other ONNX pipelines
(seconds per new resolution) does not apply here.

## The memo that bought 53%

`_source_embedding_store()` (line 643) keys a dict on
`(realpath, st_mtime_ns, st_size)` and stats the file on **every** call.

The stat riding in the key is deliberate: a user replaces a face image in place, and a
path-only key would serve a stale identity forever. A stat failure propagates rather than
degrading to a path-only key — refusing to cache is always safe, caching a renamed file's
identity is not.

Without the memo the loop re-ran the full four-model detect+recognize sequence on the
source image per frame: roughly five wasted inferences for an embedding that cannot
change within a clip. Measured at 1080p with two faces on an idle GPU:

| configuration | ms/frame | fps | vs playback |
|---|---|---|---|
| `swap` re-embed (pre-memo) | 147.65 | 6.77 | 0.28x |
| **embed-once (post-memo)** | **96.85** | **10.33** | 0.43x |
| embed-once, 8 threads | 95.35 | 10.49 | 0.44x |
| playback requires | <=41.7 | 23.98 | 1.00x |

Threads buy almost nothing (10.33 -> 10.49): the loop is GPU-bound and serial. The
parallelism in production comes from **process** workers (3 on Colab L4, 4 on Kaggle),
which is why 3 x ~10 fps reads as ~42 fps on L4.

## Measured per-stage breakdown (Colab L4, real clip)

`VISOSWAP_PROFILE=1`, `--pipeline --frames 150`, 720x1280 @ 23.976 fps, one face,
restorer off. L4, CUDA 13.0, ORT 1.32.0. Warm values (frame 150):

| stage | ms/frame | share |
|---|---|---|
| `sw_model` (Inswapper inference) | 14.8 | 49% |
| `detect` (RetinaFace) | 4.9 | 16% |
| `recognize` (ArcFace) | 4.4 | 15% |
| `swap` (masks/paste overhead) | 2.4 | 8% |
| `sw_prep` | 1.5 | 5% |
| `upload` | 1.1 | 4% |
| `sw_masks` | 0.7 | 2% |
| `download` | 0.6 | 2% |
| `post` (restorer/editor) | 0.0 | 0% |
| **total** | **30.3** | |

Sustained: **22.68 gen fps**, 44.08 ms/frame mean, p50 39.76, headroom 0.946x vs
playback. Generation is ~7% short of realtime at this resolution.

Three readings:

1. **The swapper is half the frame.** `sw_model` at 14.8 ms dominates. Everything
   else is overhead you cannot remove without removing the swap itself.
2. **Cold-start inflation is ~40%.** Frame 50 read 38.3 ms total vs 30.3 at frame
   150, almost all of it `sw_model` (23.9 -> 14.8 ms). cuDNN plan building settles
   within the first ~100 frames. Benchmark windows shorter than that will
   understate steady-state throughput.
3. **`detect` + `recognize` are 31% and pure per-frame overhead.** The source
   embedding is memoised, but the *target* frame still runs full detection and
   recognition every frame. That matches the docstring's `DetectionInterpolator`
   counter, which reported `nobracket` on every frame — the interpolator never
   hit.

`post=0.0` in these runs means the face restorer was **off**; the settings fixture
ships `FaceRestorerEnableToggle: false`. GFPGAN cost is therefore *not* measured
here, and it is the model that failed on Kaggle. Toggling it on via a modified
fixture did not take effect in these runs (`VISOSWAP_SETTINGS_FIXTURE` was set, but
the stage stayed at 0.0 ms) — treat GFPGAN's share as unmeasured, not as zero.

## Profiling it

`StageProfiler` is built in and opt-in:

```bash
VISOSWAP_PROFILE=1 ...
```

It logs mean ms per stage every 50 frames. It synchronises CUDA at every mark so GPU work
is attributed to the stage that queued it — that also slows the pipeline, so leave it
**off** for real throughput benchmarks. Use it to find where time goes, then measure
without it.

The launchers already expose the flag: `--profile` / `--no-profile`
(`VISOSWAP_PROFILE` is in `vs_common.ENV_KEYS`), and the dashboard has a profiling
toggle.

## Assumptions worth knowing

- `swap()` marks the worker `is_single_frame=True` and copies `context.parameters` per
  call. There is no batching surface here; scaling is workers, not batch size.
- Frame reading is sequential through one `VideoReader` guarded by `_reader_lock`
  (`_release()` closes it). Random access is not supported, which is why
  `_detect_candidates()` probes `first` plus a spread across the clip rather than
  seeking freely.
- Only the largest source face is used when a source image contains several
  (`_source_embedding_store` sorts by crop area and takes index 0).

## Measure on an idle GPU

`docs/benchmark-baseline.md` records the same command producing 2.41 fps and then
9.36 fps on a re-run. Contention distorted results by 1.4-3.9x. Every number above is
from a clean-GPU run; single-run figures without an idle check are noise.
