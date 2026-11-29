# Task: launcher option to disable the Web UI (API-only backend)

Status: plan **verified against a real launched backend and the iOS simulator** (2026-11-30).
A throwaway probe branch was used to prove the design; nothing is committed on `mac-silicon`.
Waiting for the go-ahead to implement it for real, in phases.

Claims below are labelled per `docs/specs/deepseek_agent-conventions-spec.md` §3: **MEASURED** = a
command was run or a file read in this session, **INFERRED** = read from the code, not executed.

You are a coding agent on my Mac, repo `/Users/arthoroy/Desktop/Dev/visoswap`.

## 0. Rules for this work

- Prefix every commit made for this task with `[DSH]` (same convention as `1d4071b [DSH] fix(ios): …`; 25 commits already use it).
- Conventional-commit scope after the prefix: `backend`, `launchers`, `webui`, `ios`, `docs`.
- Work in phases. **Stop after each phase and wait for me.**
- Do not change the auth model beyond what section 2 states. Do not invent placeholder values.
- No `.env`, no credentials, no secrets in any committed file.
- Each phase ends with the tests named in its own section run and green, and the commit(s) listed.
- Do not touch files outside the phase's file list without asking first.

## 1. Goal

An option in the **launcher** (iOS Launcher tab, and the launcher dashboard it drives) to start a
backend with the Web UI **disabled**: no page, no `/mobile`, no docs, no `/url=` shortcut. Only the
API, reachable **only** with the access key.

**MEASURED** behaviour of the verified probe (`VISOSWAP_WEBUI=off`, `VISOSWAP_API_KEY` set), over the
LAN from the simulator's network:

| Surface | Web UI on | Web UI off — no key | Web UI off — with key |
|---|---|---|---|
| `/` | 200 | **404** `{"detail":"web UI disabled"}` | **404** same |
| `/mobile`, `/mobile/`, `/mobile/x` | 200 | **404** same | **404** same |
| `/docs`, `/redoc`, `/openapi.json` | key-gated | **401** | **404** `{"detail":"Not Found"}` |
| `/url=<link>` | key-gated redirect | **401** | **404** |
| `/api/projects` | key-gated | **401** | **200** |
| `/api/health` | open | **200**, `auth:"required"`, `webui:"off"` | same |
| `POST /api/auth/session` | open | **200** + `visoswap_key` cookie | same |

Two rows are worth reading twice (**MEASURED**), because they are what an implementation must not get
wrong:

- **`/docs` answers 401 before it can answer 404.** `AuthMiddleware` (pure ASGI, runs before routing)
  gates `PROTECTED_DOCS`; unregistering the routes only changes the answer for a caller who already
  holds the key. So "not registered" is *not* the same as "invisible". Both are correct — a keyless
  caller learns nothing, a keyed caller finds no schema — but the tests must assert the pair, not a
  blanket 404.
- **`/` answers 404 while `/api/health` answers 200 without a key.** That is the intended split: the
  health endpoint is the only unauthenticated thing left, and it is what the dashboard, the iOS probe
  and both launchers read to learn the mode.

Hard interlock: `webui=off` with no `VISOSWAP_API_KEY` means an unauthenticated API on a public
tunnel. That combination must **refuse to boot** (and refuse to launch), the same shape as the
existing `VISOSWAP_REQUIRE_API_KEY` refusal in `backend/config.py:255`. **MEASURED:** settings
construction raises `VISOSWAP_WEBUI=off but VISOSWAP_API_KEY is empty`.

## 2. Backend

Everything in this section is a change to be made; the line numbers and current behaviour are
**MEASURED** against `mac-silicon` @ `bfa3db2`, the changes themselves are **INFERRED** until phase 1.

### 2.1 `backend/config.py`
- New field: `webui_enabled: bool = Field(default=True, validation_alias=AliasChoices("VISOSWAP_WEBUI"))`.
  Pydantic's lax bool accepts `on/off/1/0/true/false` — **MEASURED** for all five spellings.
- Extend `_require_api_key_when_asked` (`config.py:255`):
  `if not self.webui_enabled and not self.api_key: raise ValueError(...)` naming `VISOSWAP_WEBUI` and
  `VISOSWAP_API_KEY`, in the same voice as the existing refusal.

### 2.2 `backend/main.py`
- `create_app()`: `docs_url=None, redoc_url=None, openapi_url=None` when `not settings.webui_enabled`.
- One helper, `_refuse_without_webui()`, raising `HTTPException(404, "web UI disabled")`, called from
  `/url=` (`main.py:186`), `/` (`main.py:203`) and the `/mobile` handlers (`main.py:254`). A helper
  rather than skipped routes: the answer stays stable, the routes stay greppable, and the redirect
  target of `/url=` (`/?project=…`) is gone too.
- Static mount (`main.py:265`): `if FRONTEND_DIST.is_dir() and settings.webui_enabled`.
- `/api/health`: add `"webui": "on" if settings.webui_enabled else "off"`. Keep `auth` exactly as is.
- Startup log line: add `webui=on|off`.

### 2.3 `backend/auth.py`
- No behavioural change. **MEASURED:** with the routes unregistered, a keyless `/docs` is 401 from the
  middleware and a keyed one is 404 from the router. Do **not** special-case `PROTECTED_DOCS` for
  API-only mode — that would be a second rule to keep right, and 401-then-404 is the better answer.

### 2.4 Tests — `tests/test_webui_disabled.py` (new, 14 tests, all passing in the probe)
- `/`, `/mobile`, `/mobile/`, `/mobile/anything` → 404 + the JSON detail.
- `/docs`, `/redoc`, `/openapi.json` with the key → 404 (not registered).
- `/url=` with the key → 404 and `/api/projects` still returns `[]` (no project row created).
- `/api/projects` without a key → 401; with `X-VisoSwap-Key` → 200.
- `/api/health` → `webui:"off"`, `auth:"required"`; default → `webui:"on"`.
- `POST /api/auth/session` still sets `visoswap_key` (the cookie path media loads depend on).
- Boot refusal for `webui=off` + no key, and the five boolean spellings.
- **MEASURED** in the probe: 14/14 pass.
- Fixtures must mirror `tests/test_auth.py:19-33` (`MODELS_VERIFY_MODE=fast`, `DATABASE_URL`,
  `DATA_DIR`, `OUTPUT_DIR`, `get_settings.cache_clear()`, `db._conn = None`). There is no
  `VISOSWAP_MODEL_BOOTSTRAP` knob; the first draft invented one and every test errored at setup.

### 2.5 Phase 1 commit
`[DSH] feat(backend): VISOSWAP_WEBUI=off serves the API only`

## 3. Launcher chain

`tools/launchers/webui/argspec.py` is the single allowlist all three front doors go through (native
CLI, dashboard in a browser, host bridge). The option is added **once**, there.

### 3.1 `tools/launchers/webui/argspec.py`
- `START_OPTIONS` += `"webui"`, values `keep|on|off` (mirrors `api_key`).
- `_start_options`:
  - `off` → `[("--no-webui", None)]`, and **force the key on**: `webui=off` + `api_key=off` is a
    `ValueError`; with `api_key` absent/keep, emit `--api-key-file`.
  - `on` → `[("--webui", None)]`.
- `build_flags`: the forced key file must exist, reusing the existing "no API key file at …" error.

**MEASURED** in the probe: `{"webui":"off"}` → `['--no-webui', '--api-key-file', '<home>/api_key']`;
`{"webui":"off","api_key":"off"}` → `ValueError: webui off needs the access key: set api_key to on`;
missing key file → `ValueError: no API key file at …`.

### 3.2 `tools/launchers/vs_common.py`
- `common_args`: `--webui/--no-webui` via `BooleanOptionalAction`, default `None` = keep.
- `ENV_KEYS` += `VISOSWAP_WEBUI`, so `kaggle.env` / `colab.env` persist it.

### 3.3 `tools/launchers/kaggle_launch.py`
- `inject_notebook(..., webui: Optional[bool])`: rewrite the notebook knob `WEBUI_ENABLED = '1'` → `'0'`.
- `launch`: `knobs` includes `args.webui is not None` (a changed knob needs the kernel push/restart).
- `check_auth` (or a sibling `check_webui`): confirm `/api/health` reports `webui` as requested, with
  the same "the kernel may have cached an old bundle: relaunch with --restart" next action.
- Refuse `--no-webui` without a key at argument validation, not after a kernel push.

### 3.4 `visoswap_kaggle.ipynb` (cell 6 only)
- `WEBUI_ENABLED = '1'` next to `GENERATION_CONCURRENCY`, then
  `os.environ['VISOSWAP_WEBUI'] = 'on' if WEBUI_ENABLED == '1' else 'off'`.
- Print `Web UI: ON|OFF (API only)`; skip the "Access your Web UI at …" banner and the `/mobile`
  line when off; print the API base URL and "send X-VisoSwap-Key" instead.

### 3.5 `tools/launchers/colab_launch.py`
- New `apply_webui(args, cfg)` beside `apply_api_key`; a change forces a restart through the existing
  `key_change` path (`colab_launch.py:478`).
- `check_auth` also asserts health `webui`.

### 3.6 `tools/launchers/vs_remote.py`
- `KEYS` += `VISOSWAP_WEBUI`, so it persists in `/content/visoswap_launch.json` and survives restarts.
- `START`: set `env["VISOSWAP_WEBUI"]` from CFG; print a `VS_WEBUI off|on` marker next to `VS_AUTH`.
- `PROBE`: add `VISOSWAP_WEBUI` to the env whitelist so `status.settings` reports it.

### 3.7 `tools/launchers/webui/dashboard.py`
- `HEALTH_KEYS` += `"webui"`.
- `compose_target`: `webui = (health or {}).get("webui") or status.get("webui")`, export it, and set
  `mobile_url` to `None` when `webui == "off"`.
  **MEASURED gotcha:** the first attempt read only `health`, so fake mode — which has no backend to
  proxy and reports the mode itself — showed `webui=None` and kept offering the `/mobile` link. The
  health block is the source of truth only when it exists; the fallback is what makes fake mode and a
  health-less kernel behave. Also, the local must be computed before the `out = {…}` dict literal.

### 3.8 `tools/launchers/webui/app.py`
- `RESULT_FIELDS` += `"webui"` (the result whitelist drops unknown keys otherwise).

### 3.9 `tools/launchers/webui/fake_launcher.py`
- Start/restart: report `webui` and omit `mobile_url` when `--no-webui` is passed.
- `--status`: report `webui` from the recorded `flags`, otherwise the card has nothing to show.
  **MEASURED:** without this the card's row stayed empty and `/mobile` stayed offered.

### 3.10 `tools/launchers/webui/static/app.js` + `mobile.js`
- Options form: `f.webui = select([["", "keep as is"], ["on", "web UI on"], ["off", "API only — no web UI"]])`,
  included in `fill()`/`read()` like `api_key`; note that API-only needs the key.
- Card meta: a "Web UI" row; hide the `mobile_url` link when off.

### 3.11 Tests
- `tests/launchers/test_dashboard.py`: `argspec.build_flags("kaggle","start",{"webui":"off"}, home)`
  contains `--no-webui` **and** `--api-key-file`; `{"webui":"on"}` is exactly `["--webui"]`; the
  `off`+`api_key:off` pair and a bad value raise; a missing key file raises. **MEASURED:** two such
  tests written in the probe pass.
- `tests/launchers/test_launchers.py`: kaggle `inject_notebook(..., webui=False)` flips the knob in the
  **copy** and never in the repo notebook; colab `vs_remote.START` rendered with `webui="off"` carries
  the marker and still compiles; `compose_target` carries `webui` and drops `mobile_url`.

### 3.12 Phase 2 commits
`[DSH] feat(launchers): --webui/--no-webui across both launchers`
`[DSH] feat(webui): access-key-only launcher option in the dashboard`

## 4. iOS app

### 4.1 `swift/Sources/VisoSwapCore/DashboardClient.swift`
- `DashboardStartOptions.webui: String?` ("keep"/"on"/"off"); `payload(target:)` sends it only for
  those values, **and rewrites `api_key` to `"on"` when `webui == "off"`** so the client cannot build
  the pair the dashboard refuses. **MEASURED** by test `apiOnlyForcesTheAccessKeyOn`.
- `DashboardHealth.webui` and `DashboardTarget.webui` + coding key.

### 4.2 `swift/Sources/VisoSwapCore/Health.swift`
- `webui: String?`; `var webUIEnabled: Bool { webui != "off" }` — nil counts as on, so an older
  backend decodes unchanged.

### 4.3 `ios/VisoSwapiOS/Views/LauncherOptionsSheet.swift`
- `@State webui = "keep"` + `Picker("Web UI", …)`: Keep current / On / API only.
- API-only shows an inline note; the start/restart call passes `apiKey: "on"` when API-only.
  **MEASURED** on screen (OCR of the simulator): the note reads "API-only mode needs the access key, so it is turned on: without
  a key the API would be open to anyone with the URL."
- Footer: the page and `/mobile` stop opening, "Use as backend" is unaffected, Kaggle needs Restart.

### 4.4 `ios/VisoSwapiOS/Views/LauncherCard.swift`
- A `("Web UI", …)` row showing `off (API only)`, and hide any mobile link when off.
  **MEASURED build gotcha:** `(h?.webui ?? info.webui).flatMap { … }` inline in the rows array made the Swift
  type-checker give up ("unable to type-check this expression in reasonable time"). Bind
  `let webUI = h?.webui ?? info.webui` and a `let webUIrow = (webUI == "off") ? "off (API only)" : ""`
  above the literal instead.

### 4.5 `ios/VisoSwapiOS/Model/BackendProbe.swift`
- `describe(_:)`: append "API only" when `h.webui == "off"`.

### 4.6 Debug-only simulator hook (`ios/VisoSwapiOS/Model/LauncherModel.swift`)
- `#if DEBUG` read `VISOSWAP_DASHBOARD_TOKEN` / `VISOSWAP_DASHBOARD_URL` from the environment into the
  session token / endpoint. Without it a scripted simulator run cannot reach a real dashboard: typing
  a 43-char token into the SecureField over the sim pipe never landed, and `simctl` cannot seed a
  Keychain item (only root certs). Release builds have no such path. This is test plumbing, not
  product surface — it may be dropped when the feature lands if you prefer.

### 4.7 Tests
- `DashboardClientTests`: payload carries `webui`; the `off`+`api_key:off` pair becomes `on`; a bad
  value is dropped (extend the existing `invalidOptionValuesAreDropped…`).
- `DashboardFixtures.dashboard`: the captured fake-mode JSON now has `webui` on both the target and its
  health block, and `dashboardDecodesCardsAndSendsBearer` asserts it.
  **MEASURED gotcha:** a `#` comment inside a `#expect(…)` macro is a compile error here.

### 4.8 Phase 3 commits
`[DSH] feat(ios): launcher option for an API-only backend`

## 5. Docs — Phase 4
- `docs/launchers.md`: flags table, dashboard options, threat model (API-only removes the browser
  surface; `/api/auth/session` still trades the key for a cookie so media elements work).
- `README.md`: the access-key section gains the API-only note, including the Kaggle Secret
  (`VISOSWAP_WEBUI=off`) path.
- `docs/handoff-spec.md`: the auth paragraph.

Commit: `[DSH] docs(launchers): API-only mode`

## 6. Verification (what was actually run, on this Mac)

### 6.1 Backend, real launch
```
DATA_DIR=<repo>/data MODELS_DIR=<repo>/model_assets_owned MODELS_SUBSET=default \
  VISOMASTER_PROVIDER=CoreML GENERATION_CONCURRENCY=2 \
  VISOSWAP_WEBUI=off VISOSWAP_API_KEY=<key> \
  .venv/bin/python -m uvicorn backend.main:app --host 0.0.0.0 --port 8011
```
Result: the table in section 1, **MEASURED** over the LAN IP (`192.168.1.232:8011`), not loopback, because
the simulator has to reach it. Health: `{"auth":"required","webui":"off"}`.

### 6.2 Simulator, real backend
```
xcrun simctl install <udid> <app>
xcrun simctl launch <udid> com.visoswap.ios
```
**MEASURED.** App built from `ios/` with `xcodegen generate` + `xcodebuild -sdk iphonesimulator`
(iPhone 14 Pro, iOS 27.2). With the key saved, the studio loaded the real project
(`walk-60685`), fetched frames and faces, and played video (`200`/`206` range responses) — against an
API-only backend. Every request the app made went to `/api/*`; it never asked for `/` or `/mobile`.

### 6.3 Launcher dashboard, fake mode, from the iPhone
```
VISOSWAP_HOME=$HOME/.visoswap WEBUI_HOST=0.0.0.0 LAUNCHER_FAKE=1 .venv/bin/python tools/launchers/webui/app.py
```
iPhone Launcher tab → Restart → Web UI → **API only** → Restart. The recorded fake job flags were
```
["--restart","--concurrency","auto","--no-profile",
 "--api-key-file","/Users/arthoroy/.visoswap/api_key","--no-webui"]
```
and the card then showed `Access key: required` / `Web UI: off (API only)`. **MEASURED** end to end
from the app UI, including the forced key.

### 6.4 Suites
```
python -m pytest tests/test_webui_disabled.py tests/test_auth.py -q   # 14 new + 44 existing, all pass
python -m pytest tests/launchers -q                                  # 162 + 2 new, all pass
cd swift && swift test                                               # 71 tests, all pass
cd ios && xcodegen generate && xcodebuild test -scheme VisoSwapiOS \
  -destination 'platform=iOS Simulator,id=<udid>'                     # see 6.5
```

### 6.5 What the iOS suite does on this machine (**MEASURED**)
`xcodebuild test` builds the test bundle, launches the app, and reports **"Executed 0 tests"**. That is
pre-existing: the untouched `mac-silicon` checkout does exactly the same. So the iOS unit tests
(`ios/VisoSwapiOSTests`, Swift Testing) do **not** currently run here, and no claim of them passing is
made. The app was instead verified end to end in the simulator per 6.2/6.3. Do not present 6.5 as a
green gate until someone works out why the XCTest host executes nothing — that is its own task.

## 7. Traps found while verifying (all **MEASURED**; all of these cost time, none are obvious)

1. **`/docs` is 401, not 404, without the key.** Middleware runs before routing. Assert both states.
2. **`DATA_DIR` leaks.** `~/.mcp-memory-keeper` was picked up as the data dir by the first launch, and
   a worktree launch with no `DATA_DIR`/`DATABASE_URL` started against a CWD-relative DB and served
   **zero projects** — the app then looked broken when the launcher was fine. Pin both, and
   `MODELS_DIR` too: a worktree has no `model_assets_owned/`, and the lifespan gate refuses to boot
   with `models incomplete` (7 entries missing). A symlink to the main repo's models is enough.
4. **Port 8000 is taken** by an unrelated local service that also answers 403 for LAN IPs from its
   own IP allowlist. Use 8010/8011 and check `lsof -nP -iTCP:<port> -sTCP:LISTEN` before blaming the
   code.
5. **`simctl` cannot set env vars inline.** They must be prefixed `SIMCTL_CHILD_`, and the app must be
   terminated first (`simctl terminate`), otherwise the running process keeps the old environment.
   Verified after the fix: `ps -Eww` shows the variables on the app process.
6. **`simctl keychain` only adds certificates** — no generic passwords — so a dashboard token cannot be
   seeded, only typed. Typing into a `SecureField` through the simulator pipe did not land
   (the hardware-keyboard flag needs a simulator restart); the `#if DEBUG` env hook in 4.6 exists
   precisely to avoid that dead end.
7. **`defaults write` inside the simulator works**, but only after `simctl terminate`; and
   `plutil -replace` on the app's plist failed with "Key path not found" for a key written with a dot.
   `plistlib` or `defaults` both work.
8. **The dashboard does not log HTTP access lines**, so "no requests in the log" proves nothing.
   Confirm connectivity from the UI state instead.
9. **Fake mode is the only way to exercise the dashboard without GPU spend**, but it must be taught the
   new flag in three places (`start`, `--status`, and the result field), or the card lies.

## 8. Decisions (defaults chosen; overrule any of them)

- **D1** — `POST /api/auth/session` stays enabled when the UI is off. The iOS client authenticates
  `AVPlayer`/`<img>` loads with the `visoswap_key` cookie (`swift/Sources/VisoSwapCore/APIClient.swift:71`),
  so removing it would break playback on an API-only backend. It is not a page and it still requires
  the key. Verified: it returns the cookie in API-only mode, and video played.
- **D2** — disabled surfaces answer **404** when the caller holds the key (the routes do not exist in
  that mode) and **401** without one (the middleware answers first). Both are intended; see trap 1.
- **D3** — `webui=off` without a key refuses to boot and refuses to launch. No warning-only path.
- **D4** — one allowlist (`argspec`) for CLI, browser dashboard and host bridge. No second path.
- **D5** — the iPhone forces the access key on when API-only is picked, in the view *and* in the core
  payload builder, so the refused pair cannot be built by any caller.

## 9. Risks

- Kaggle bakes the knob into the private kernel: applying it to a live kernel needs `--restart` and
  costs GPU time.
- Colab persists `VISOSWAP_WEBUI` in its state file, so a later launch with no flag keeps API-only.
  Documented, intended.
- `frontend/dist` is simply unused when the UI is off; no frontend build change.
- Frame/video auth paths are untouched, so iOS playback and "Use as backend" keep working.

## 10. Order

1. Backend (§2) — tests, then commit.
2. Launchers + notebook + dashboard (§3) — tests, then commits.
3. iOS (§4) — tests, then commit.
4. Docs (§5), then the real launch + simulator pass in §6.1–6.3.

Stop after each numbered step and wait for me.
