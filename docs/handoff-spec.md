# VisoSwap: handoff spec for continuing with another coding agent

Written 2026-11-24 so work can continue with Antigravity, DeepSeek or any other agent once Claude usage runs out.
It is agent-neutral: everything needed is here or in the repo files it points to. Read it fully before changing anything.

## 0. Ground rules (apply to every agent)

- **Secrets**: never print, log, commit or paste tokens. Files that hold secrets: `~/.visoswap/kaggle.env`,
  `~/.visoswap/colab.env`, `~/.visoswap/api_key`, `~/.visoswap/webui_token`, any `cf_token` file, `~/.kaggle/*`,
  `~/.cloudflared/*`. Read them only inside scripts that need them, never echo them.
- **Do not touch the Cloudflare tunnels** `c8f8ca95-fd75-4479-8222-f3c55eb95d5a` (hostname `swap.basic.int.eu.org`,
  Kaggle) and `2957ba12-c134-48a7-8ea6-2bed17b7acb7` (`clswap.basic.int.eu.org`, Colab). Never delete or edit them or
  their DNS. Connectors are started with `cloudflared tunnel --no-autoupdate --protocol http2 run --token-file F --url http://127.0.0.1:8000`.
  `--protocol http2` is mandatory on Colab (quic capped the uplink at ~100 KB/s).
- **Live systems cost real quota** (Kaggle GPU hours, Colab compute units). Both backends are currently DOWN. Do not
  start them unless the task needs it, and stop them when done (section 6).
- **Git**: origin `master` receives only non-Apple changes. The `mac-silicon` branch (Apple Silicon CoreML + SwiftUI
  clients) is never pushed. Commit locally; push only when the owner says so. Commit messages end with a
  co-author line only if the agent policy requires it.
- Owner's style preference: terse replies, technical substance intact (see `AGENTS.md`).
- Verify before trusting any worker/agent claim: re-run the test or read the cited file:line.

## 1. What the product is

VisoSwap: face-swap studio. A FastAPI backend (`backend/`) runs the VisoMaster-derived engine (`visoswap/`) and serves
a React web UI (`frontend/`, built output `frontend/dist` is committed and served as-is). GPU work runs remotely on
free GPU notebooks (Kaggle, Colab) exposed through Cloudflare named tunnels; clients (web, native Mac SwiftUI app,
planned iOS app) talk to the backend over HTTPS.

Generation modes: stream mode generates frames ahead of the playhead in coarse-to-fine passes; the player overlays the
swapped frames on the video. Frames are immutable JPEGs at `/api/projects/{id}/frame/{key}`.

## 2. Repository map and branches

Main checkout `/Users/arthoroy/Desktop/Dev/visoswap` (branch `mac-silicon`), plus git worktrees:

| Path | Branch | Purpose |
|---|---|---|
| `/Users/arthoroy/Desktop/Dev/visoswap` | `mac-silicon` | Apple Silicon CoreML backend, `swift/` Mac client, `ios/` iOS app, `docs/` plans. Never pushed. |
| `/Users/arthoroy/Desktop/Dev/visoswap-master-fixes` | `perf/scheduler-detect-fixes` | Tracks origin master plus local-only merges (launchers + fixes). Push with `git push origin HEAD:master` only when told. |
| `/Users/arthoroy/Desktop/Dev/visoswap-launchers` | `feat/launchers` | Older launchers worktree, already merged into the master-fixes branch. Can be ignored. |
| `.claude/worktrees/agent-*` | `feat/api-key`, `feat/ios-app`, others | Agent worktrees, merged already or in progress. |

State at handoff: master (origin) has process workers, auto worker policy, detection interpolation, GPU release fix,
shared-secret API-key auth, 16-parallel frame prefetch, http2 tunnel in the Kaggle notebook. Local-only (not pushed):
the launchers (`tools/launchers/`) and their live-test fixes, and the dashboard work in progress.

## 3. Backend facts that matter

- Run locally: `MODELS_DIR=<models> uvicorn backend.main:app --host 127.0.0.1 --port 8000`. Health: `GET /api/health`
  returns `{"status":"ok", ..., "concurrency":N, "auth":"required"|"off", "webui":"on"|"off"}`.
- **Auth**: env `VISOSWAP_API_KEY` (printable ASCII, no space `;` `,` `"` `\`; empty = off). Header `X-VisoSwap-Key` or
  cookie `visoswap_key` (login `POST /api/auth/session`). Open: `/api/health`, login, static web shell. Spec in
  `docs/ios-app-plan.md` section 2.1. Known gaps: `/docs` and `/openapi.json` open (key-gated, not closed), no login
  rate limit, a Kaggle kernel without the secret attached runs with auth OFF on a public URL.
- **API-only** (`VISOSWAP_WEBUI=off`): `/`, `/mobile`, `/docs`, `/redoc`, `/openapi.json` and `/url=` are gone
  (404 for a keyed caller, 401 for a keyless one because the middleware answers before routing), the static mount is
  skipped, and a keyless boot is refused at settings construction. `/api/auth/session` stays: media elements need its
  cookie. The mode is in `/api/health` so the dashboard, the iOS probe and both launchers can read it.
- **Workers** (`backend/services/hardware.py`): process mode (one engine process per worker, GPU pinned by index) iff
  an NVIDIA GPU exists and CPUs >= 4; workers = max(2, min(cpus, 3*gpus)); thread mode otherwise (Mac default 4).
  Env overrides: `VISOSWAP_PROCESS_WORKERS=1|0|auto`, `GENERATION_CONCURRENCY`, `VISOSWAP_GPU_COUNT`.
- **cuDNN**: `cudnn_conv_algo_search` HEURISTIC for all models, DEFAULT for ArcFace models only (the others make
  ArcFace Conv_19 fail inside the app; root cause unknown, costs ~5-10 ms/frame).
- Engine memory is released in `EngineFrameGenerator.close()`; keep that behavior or the second project OOMs.
- Detection interpolation (`visoswap/processors/workers/frame_worker.py`): single-face landmark interpolation between
  nearby real detections; low hit rate in stream mode.
- Tests: `MODELS_DIR=/Users/arthoroy/Desktop/Dev/visoswap/model_assets_owned MODELS_SUBSET=default python -m pytest tests/ -q`
  (venv: `/Users/arthoroy/Desktop/Dev/visoswap/.venv/bin/python`). Without `MODELS_DIR` many tests error on model
  verification. Baseline: 55 environment failures (GPU engine, model bootstrap) exist on master too.
  Frontend: `cd frontend && npx tsc --noEmit && npx vitest run` (162 pass, one test is occasionally flaky), build with
  `npm run build` and commit `frontend/dist`.

## 4. Measured performance (use as baselines)

- Kaggle T4 x2, 4 CPUs, process workers: ~21 fps generation steady (target 24 = playback speed).
- Colab L4, 12 CPUs, 3 workers: ~42 fps generation steady. Colab T4 (2 CPUs, threads): ~7-8 fps.
- Frame delivery through tunnels (frames/s needed >= 24): sequential fetch is only 1-8 fps; parallel is required:
  Kaggle 31/72 fps at 4/16 parallel, Colab (http2) 11/33-76 fps at 4/16. Players must prefetch ~4 s ahead with ~16
  parallel loads (`frontend/src/lib/prefetch.ts`, and the iOS `FrameFetcher`).
- Cloudflare free plan: upload cap ~100 MB; a request with Python's default User-Agent gets 403 (error 1010), so set
  a normal User-Agent in health checks.

## 5. Platform operations

**Kaggle** (`arthoroy/visoswap-studio`, notebook `visoswap_kaggle.ipynb`): CLI is
`/Users/arthoroy/Desktop/Dev/visoswap/.venv/bin/kaggle`. Auth expires (`kaggle auth login --force`, or the launcher
`--login`). Max 2 GPU kernels; QUEUED forever = delete and re-push. Dataset `arthoroy/visoswap-models` seeds models.
Notebook runtime cap = `MAX_RUNTIME_MIN` (launcher `--max-minutes`). Quota reset date is shown by `kaggle quota`.
A deleted kernel answers "Cannot access kernel" (not an auth error). Setup takes ~5 min after RUNNING.

**Colab** (CLI `~/.local/bin/colab`): `colab new -s l4 --gpu L4`, `colab exec -s l4 -f file.py --timeout 0`, `upload`,
`download`, `ls`, `status`, `usage`, `stop -s l4`. GPU capacity is often "Service Unavailable": retry with backoff.
`colab exec` often drops the connection: run long jobs detached on the VM and poll. VMs are reclaimed after ~15-25 min
idle (a keepalive ping every ~8 min helps, untested as a cure). L4 burns ~1.94 units/hr; balance ~235 at handoff.
Deploy details and scripts (no secrets): `~/.visoswap/colab_backend.md`, `~/.visoswap/l4/`. Facts: `onnxruntime-gpu`
>= 1.27 works on CUDA 13; models are downloaded as a detached job; cloudflared reads `--token-file /content/cf_token`.

**Launchers** (`tools/launchers/`, docs in `docs/launchers.md`): `kaggle-launch.sh` and `colab-launch.sh` with
`--check` (read-only login/state report), `--setup`, `--login`, `--status`, `--restart`, `--down --yes`, `--dry-run`,
`--json`; Colab extras `--gpu`, `--concurrency`, `--profile`, `--api-key-file`, `--no-api-key`. They own login,
tunnel/DNS provisioning and backend start. Live-tested once; five bugs fixed that run. Web UI: `webui/run.sh`
(`start` Docker, `native`, `fake`); token in `~/.visoswap/webui_token`.

## 6. How to stop everything (cost control)

```bash
cd /Users/arthoroy/Desktop/Dev/visoswap-master-fixes
tools/launchers/kaggle-launch.sh --down --yes
tools/launchers/colab-launch.sh --down --yes
pkill -f visoswap/l4/keepalive.sh
```

## 7. State and what is left (updated 2026-11-25)

Done and pushed to origin master (a11b1f1): launchers, dashboard (Docker on kaiser, desktop `/` and phone `/mobile`),
access-key gate, `/docs` protection (`36fbba3`), login throttle (`37fdb66`), silent-engine-failure surfacing
(`7b4dae4`), `VISOSWAP_REQUIRE_API_KEY` (`a11b1f1`). The gate was booted for real on Colab L4 and Kaggle and held
(health open + `auth: required`, everything else 401 unkeyed / 200 keyed, login cookie, 429 limiter on Colab). Both
backends are down. A leaked test key was scrubbed from history before the push. Details: `.dsh_scratch/specs/10-*.md`.

1. **iOS app** (branch `feat/ios-app-p2` in `.claude/worktrees/agent-a9d85e86f70f45ae6`, HEAD `04e19dc`, local only, not
   merged into `mac-silicon` yet): 5 tabs (Queue folded into Studio), Launcher tab talking to the dashboard
   (`http://192.168.1.140:8765`, bearer token in Keychain), 63 hosted tests pass, `swift test` 70 (last run before the
   final changes). Real dashboard read-only GETs decoded fine through `DashboardClient`; the app itself was only run
   against the fake dashboard. Dark mode: all color sets have dark variants. IPA: `~/Desktop/Dev/visoswap-artifacts/VisoSwap-p2.ipa`.
   Not verified: overlay/prefetch with real frames, finished recording, Save to Photos, Studio with queue cards,
   VoiceOver announcement, anything needing a real phone (LiveContainer, Keychain, Vision, HDR, tunnel caps).
   Gaps: Photos-denied path, "Save to Photos" label wrap at large text, swiftui-pro cleanups, placeholder icon.
2. **Dashboard stale status**: after a backend was deleted externally the dashboard still showed Kaggle `running`
   and Colab `error`. Investigate cache/probe (`Cache` in `tools/launchers/webui/dashboard.py`).
3. **Live frame-generation run** on a real backend: confirms engine bind-failure message, keyed playback with cookie,
   web UI key prompt in a visible browser pane, playback smoothness.
4. **Merge** `mac-silicon` with master (expect `backend/config.py` conflicts) and merge `feat/ios-app-p2`. Never push `mac-silicon`.
5. **Performance**: Kaggle 21 fps vs 24 target; ArcFace cuDNN root cause; consider Colab L4 as the main backend.
6. **Colab stability**: VM reclaim after idle; keepalive or auto-redeploy in the dashboard.
7. **Smaller**: show Kaggle `log_url` beside the empty log pane; Kaggle Secret instead of a notebook literal (no CLI);
   optional access-key rotation.

## 8. Definition of done for any task

Tests for new behavior pass with the commands in section 3; no secrets in diffs (`git diff | grep -i token` sanity
check); docs updated; live systems stopped; a short note of what is verified vs not.
