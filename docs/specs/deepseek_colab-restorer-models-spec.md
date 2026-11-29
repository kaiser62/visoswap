# VisoSwap — Colab restorer models via env file (no code edits)

Status: env change applied locally. Spec only, nothing committed. Waiting for approval.

## 0. Rules for this work

- Every commit made for this work starts with `[DSH] `, then a conventional commit:
  `[DSH] fix(launchers): …`, `[DSH] docs(specs): …`. Scope after the prefix: `launchers`, `backend`,
  `models`, `docs`.
- Every file this work creates carries the `deepseek_` prefix, as `docs/deepseek-*.md` does already.
- Work in phases. **Stop after each phase and wait.**
- Do not edit engine or backend source for this. The whole point is configuration only.
- No `.env`, no `~/.visoswap/*`, no credentials, no tokens in any committed file.
- Kaggle stays exactly as it is. No Kaggle notebook, launcher or dataset change in this work.
- Do not touch `~/Desktop/Dev/visoswap-likeness-remote` or any other worktree beyond reading.

## 1. Goal

A Colab launch must download the face-restorer models, so enabling the restorer in the Web UI works
instead of failing on missing files. No code change: the capability already exists on `master`.

## 2. Why it fails today

| Fact | Value |
|---|---|
| `MODELS_SUBSET` used by the Colab launcher | `default` (`tools/launchers/colab_launch.py:177`) |
| `default` subset contents | `Inswapper128, RetinaFace, Inswapper128ArcFace, SimSwapArcFace, GhostArcFace, CSCSArcFace, CSCSIDArcFace` |
| Restorer weights in the `default` subset | none |
| On-demand download at model load | commented out (`visoswap/processors/models_processor.py:243`) |
| Default restorer settings | type `GFPGAN-v1.4`, alignment `Reference`, so `GFPGANv1.4.onnx` **and** `res50.onnx` |
| `Reference` alignment with no `res50.onnx` | landmark call sits in `try/except`, returns the face untouched (`visoswap/processors/face_restorers.py:35`) |
| Pre-flight gate on `master` | refuses the run with "face restorer is enabled but its model files are missing" (`visoswap/models/restorer_files.py`, `backend/services/engine_backend.py:102`) |

So the restorer is either refused (with the gate) or silently no-ops (without it). Nothing fetches the
files, because the subset never names them.

## 3. The mechanism that already exists

- `VISOSWAP_EXTRA_MODELS` extends the `default` subset with named files
  (`visoswap/models/manifest.py:184`, `bootstrap.py` `subset="default"` path).
- Names are validated against the manifest before anything launches, so a typo fails locally
  (`manifest.validate_extra_names`).
- The launchers read the same key from `~/.visoswap/<target>.env` (`vs_common.ENV_KEYS`), and the flag
  `--extra-models NAMES` overrides the file (`vs_common.extra_models_arg`, `check_config_extra_models`).
- On Colab it reaches the VM as `VISOSWAP_EXTRA_MODELS` in the models step and in the uvicorn env
  (`tools/launchers/vs_remote.py`, `CFG["extra_models"]`).
- `merge_settings` persists it into `/content/visoswap_launch.json`, so a later launch without the
  flag keeps it (`vs_remote.py:227`).

File sizes: `GFPGANv1.4.onnx` 340,256,690 B (~340 MB), `res50.onnx` 109,887,314 B (~110 MB).
Colab uses `MODELS_VERIFY_MODE=fast` (presence and non-zero size, no hash), so the added time is the
download, once.

## 4. Phase 1 — done, local env only

`~/.visoswap/colab.env` gained one line, mode left at `0600`:

```
VISOSWAP_EXTRA_MODELS=GFPGANv1.4,FaceLandmark5
```

Verified without printing secrets: `vs_common.load_config("colab")` returns the key, and
`vs_common.extra_models_arg` validates it to `GFPGANv1.4,FaceLandmark5`.

Nothing in the repository changed. This file is not tracked and must never be committed.

Effect: the next Colab launch downloads both files into `model_assets_owned`, and the gate stops
firing for `GFPGAN-v1.4`.

## 5. Phase 2 — document it (commit, needs approval)

- `docs/launchers.md`: one short section, "Extra model files". The env key, the flag, the fact that the
  flag wins over the file, `none` clears, and that `default` plus `VISOSWAP_EXTRA_MODELS` is the
  supported way to add a restorer rather than `all` (~12 GB).
- `docs/model-bootstrap.md`: state that the `default` subset ships no restorer and no `res50.onnx`, and
  that `Reference` alignment therefore needs an extra model even when the restorer weights are present.
- Commit: `[DSH] docs(launchers): document VISOSWAP_EXTRA_MODELS for restorer files`.

## 6. Phase 3 — tests (commit, needs approval)

Guarded tests in `tests/launchers/` only, no engine import:

1. `load_config("colab")` picks `VISOSWAP_EXTRA_MODELS` out of the env file.
2. `--extra-models a,b` beats the env-file value.
3. A bad name raises `LaunchError`/`ArgumentTypeError` before any remote call.
4. `merge_settings` keeps an inherited `VISOSWAP_EXTRA_MODELS`, and clears it for `none`.
5. The Colab script renders `VISOSWAP_EXTRA_MODELS` into the models step env and into the start step
   env, and omits the key when it is cleared.

Commit: `[DSH] test(launchers): extra models reach the Colab models and start steps`.

## 7. Verification a human runs once (Colab, not in this work)

```
python tools/launchers/colab_launch.py --restart
```

Then confirm in the VM output that the models step reports the two extra files present, enable the
restorer in the Web UI, and check one frame. Cold download is ~450 MB on top of the ~1.3 GB subset.

## 8. Known follow-ups, deliberately out of scope

- **`Reference` alignment.** Even with both files present, `Reference` is the slowest of the three
  alignment options and the one that needs the second landmark model. `Blend` needs only
  `GFPGANv1.4.onnx`. Worth suggesting in the UI help text, not changing here.
- **`cudnn_conv_algo_search`.** `HEURISTIC` is set globally (`visoswap/processors/models_processor.py:128`)
  and relaxed to `DEFAULT` only for models whose name contains `ArcFace` (`:274`). Restorers never get
  the relaxation, and `GFPGANv1.4.onnx` carries the exact Conv from the Kaggle report
  (`/conv_body_down.1/conv2/Conv`, 64→128, k3, p1). This is a code change and is **not** part of this
  spec.
- **Kaggle.** Untouched by explicit instruction.
- **`all` subset.** Works but is ~12 GB and refetches the whole catalog on a cold VM. Not recommended.
