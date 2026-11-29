# VisoSwap

[![Open in Kaggle](https://kaggle.com/static/images/open-in-kaggle.svg)](https://kaggle.com/kernels/welcome?src=https://github.com/kaiser62/visoswap/blob/master/visoswap_kaggle.ipynb)

A self-contained video face-swap application: you load a video, pick a source
face, and the swapped result plays back in real time while frames are generated
asynchronously behind the playhead. Playback never blocks on generation — if a
generated frame is missing at its timestamp, the original video frame is shown,
so the video does not pause, wait, or stutter. It is the working `visomaster_live`
project cut free of its dependency on a local VisoMaster install: the inference
code is vendored into `visoswap/`, the Qt UI is dropped entirely, and every
setting is explicit and stored rather than inherited from whatever a GUI last
wrote to disk. Built for a single technical user running it on their own GPU
machine.

## Run on Free Kaggle GPU

You can run VisoSwap directly on Kaggle with a free NVIDIA GPU (T4 x2 or P100):

1. Click **[![Open in Kaggle](https://kaggle.com/static/images/open-in-kaggle.svg)](https://kaggle.com/kernels/welcome?src=https://github.com/kaiser62/visoswap/blob/master/visoswap_kaggle.ipynb)** to import [visoswap_kaggle.ipynb](visoswap_kaggle.ipynb) into Kaggle (or upload `visoswap_kaggle.ipynb` as a new notebook).
2. Set notebook **Settings**:
   - **Accelerator**: `GPU T4 x2` or `GPU P100`
   - **Internet**: `Internet on`
3. Click **Run All**.
4. The last cell prints a public Cloudflare tunnel link (e.g. `https://xxxx.trycloudflare.com`). Open it in your desktop browser or mobile Safari/Chrome to access the full VisoSwap Studio Web UI with live streaming and theater mode!

### Access key (optional shared secret)

Set `VISOSWAP_API_KEY` to require a key on the API, WebSockets and `/url=` shortcuts (empty = auth off;
`/api/health` and the static UI stay open; `/api/health` reports `auth: "required"|"off"`). Clients send header
`X-VisoSwap-Key`, or the web UI logs in once and keeps an HttpOnly cookie.

- **Kaggle**: add a Kaggle Secret named `VISOSWAP_API_KEY` and attach it to the notebook; the notebook exports it
  before starting the backend (never printed).
- **Colab**: no notebook lives in this repo. The Colab launcher/agent script must pass `VISOSWAP_API_KEY` through
  to the `uvicorn backend.main:app` process environment (e.g. `os.environ['VISOSWAP_API_KEY'] = userdata.get('VISOSWAP_API_KEY')`).

### API-only mode (no web UI)

`VISOSWAP_WEBUI=off` turns the browser surface off entirely: no `/` page, no `/mobile`, no `/docs` or
`/openapi.json`, no `/url=` shortcut. Only the API is served, and it requires the key — the backend refuses to
boot if it is off with no `VISOSWAP_API_KEY`, because an API-only backend with no key is an open GPU. `/api/health`
reports `webui: "on"|"off"` alongside `auth`.

`/api/auth/session` stays available on purpose: media elements (`AVPlayer`, `<img>`) authenticate with its cookie
and cannot send a header. Documented answer pair: `/docs` is **401** without the key (the auth middleware runs
before routing) and **404** with it (the route is not registered).

From the launchers: `--no-webui`, or the "Web UI: API only" option in the dashboard and the iOS Launcher tab.
Both force the access key on with it.

**One-click launchers** (Kaggle and Colab, with provisioning, plus an optional local web UI to run
them from your phone): `tools/launchers/kaggle-launch.sh`, `tools/launchers/colab-launch.sh`.
See [docs/launchers.md](docs/launchers.md).

## Status

Early. Phase 1 of the roadmap — vendoring the engine and stripping Qt — is in
progress. See `.planning/ROADMAP.md`.

## Layout

```
visoswap/                   vendored engine, GPLv3
  processors/               from VisoMaster's app/processors, Qt stripped
tests/                      including the Qt-reachability gate
```

## The Qt-reachability gate

`visoswap/` must import with no Qt binding reachable. That is enforced, not
asserted: `tests/_qt_guard_probe.py` installs a `sys.meta_path` finder that
refuses all seven Qt binding roots — `PySide6`, `PySide2`, `PyQt5`, `PyQt6`,
`qtpy`, `shiboken6`, `shiboken2` — and then imports the vendored modules.
Blocking `PySide6` alone is not enough; the transitive chain out of VisoMaster's
worker code reaches Qt through `qtpy` independently.

```
python -m pytest tests/ -q
```

The probe runs as a subprocess on an interpreter carrying the engine's runtime
dependencies. That interpreter defaults to
`D:/Visomaster/dependencies/Python/python.exe` and is overridable with
`VISOSWAP_ENGINE_PYTHON`. That interpreter has PySide6 installed, deliberately:
proving vendored code cannot reach Qt where Qt *is* installed is a stronger
result than proving it where Qt is simply absent.

The probe distinguishes its failure modes by exit code — `0` clean, `1` Qt was
reached, `2` an engine dependency is missing, `3` any other import error — so a
missing dependency can never be mistaken for a Qt-cleanliness pass. No test in
the gate has a skip path.

## Licensing

**VisoSwap is licensed under the GNU General Public License, version 3 or later.**
The full text is in [LICENSE](LICENSE).

GPLv3 is forced, not chosen. VisoSwap vendors inference code from
[VisoMaster](https://github.com/visomaster/VisoMaster), which is GPLv3, so the
obligation attached the moment the first file landed. Every vendored file under
`visoswap/` carries an attribution header naming VisoMaster as its origin, and
`tests/test_vendor_headers.py` fails the build if one loses it.

Attribution and the provenance of the vendored copy are recorded in
[NOTICE](NOTICE). Read it before redistributing.

### Model weights are non-commercial

The insightface model weights this project depends on — including
`genderage.onnx`, which the face selection relies on — are licensed for
**non-commercial research use only**. This is a separate obligation from the GPL
and is not covered by it. It blocks nothing about running, modifying, or
redistributing this source; it blocks any commercial deployment.
