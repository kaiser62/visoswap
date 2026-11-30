# One-click GPU launchers (Kaggle, Colab) and the optional web UI

Two separate launchers start the VisoSwap backend on a free cloud GPU and print a stable URL
(web UI, `/mobile`). Python 3.9+ and the standard library only.

| | Kaggle | Colab |
|---|---|---|
| Command | `tools/launchers/kaggle-launch.sh` | `tools/launchers/colab-launch.sh` |
| Double-click (macOS) | `kaggle-launch.command` | `colab-launch.command` |
| Needs | `kaggle` CLI, logged in | `colab` CLI (`uv tool install google-colab-cli`), logged in |
| Default hostname | `swap.basic.int.eu.org` (tunnel `visoswap`) | `clswap.basic.int.eu.org` (tunnel `visoswap-colab`) |
| Config | `~/.visoswap/kaggle.env` | `~/.visoswap/colab.env` |
| URL saved to | `~/.visoswap/kaggle_url` (+ legacy `backend_url`) | `~/.visoswap/colab_url` |

`tools/kaggle_up.py` still works (thin wrapper around `kaggle_launch.py`, old flags kept).

## Flags (both)

`--setup` first-run walk-through / provision only - `--check` report logins, changes nothing - `--login` - `--store-cf-token` (reads stdin) - `--status` - `--restart` - `--down` (asks first; `--yes` skips) - `--dry-run`
(mutating commands are printed, never run; read-only queries still run) - `--json` (JSON lines, last line
is the result; used by the web UI) - `--tunnel auto|named|quick` - `--concurrency N|auto` - `--profile/--no-profile` -
`--no-clipboard`. Kaggle: `--max-minutes N`, `--accelerator t4x2|p100|<raw>`, `--models-dir`.
Colab: `--ref <branch|tag|sha>`, `--gpu L4|T4|...` (new sessions only; **default L4**), `--session NAME` (default: the GPU name, e.g. `l4`), `--max-wait SECONDS`,
`--logs [start|uvicorn|tunnel|deps|both]`, `--refresh-token`. `--api-key-file PATH` / `--no-api-key`: require (or drop) the shared access key
(`VISOSWAP_API_KEY`). The file must be mode 600; it is uploaded to `/content/api_key` (600) and read by the start
script straight into the uvicorn environment, never into argv, logs or the state file. Setting or removing it restarts
uvicorn, and the launcher then confirms `/api/health` reports `auth` as expected. `VISOSWAP_API_KEY_FILE` in
`colab.env` keeps it on every launch.
Env overrides: `VISOSWAP_HOME` (default `~/.visoswap`), `KAGGLE_BIN`, `COLAB_BIN`, `CLOUDFLARED_BIN`.

## Preflight, login and token: one click means the launcher owns it

Every launch runs the same preflight that `--check` reports and `--setup` walks through (idempotent; each step
checks before it acts). `--check` is read-only by construction (the command runner refuses any mutating call; no
lock, no files written) and exits non-zero if something blocking is wrong.

| Service | Checked | If it fails |
|---|---|---|
| Kaggle CLI | installed | prints `pip install kaggle` |
| Kaggle login | `kaggle kernels list --mine` probe; credentials rejected = *invalid* | in a terminal the launcher runs `kaggle auth login --force` and re-checks; otherwise it stops and prints that exact command |
| Kaggle quota | `kaggle quota` (shown as information) | "unknown": never blocks. The CLI exposes no free-GPU-slot count (limit: 2 GPU kernels) |
| Colab CLI | installed | prints `uv tool install google-colab-cli` |
| Colab login | stored Google login exists (macOS Keychain entry existence only, never its content), then `colab usage` | in a terminal the launcher runs `colab usage`: open the printed URL, sign in, paste the code; otherwise it prints that command |
| Colab units | `colab usage` balance, informational | informational; before creating a session the launcher logs the balance and rate. 0 units: an L4 request fails fast naming `--gpu T4` (free tier, availability not guaranteed) instead of retrying for 30 minutes |
| Cloudflare | token + hostname stored in `~/.visoswap/<target>.env`, or (Colab) token already on the VM | order: stored token (never re-prompted, never overwritten) -> `CF_API_TOKEN` -> `cloudflared tunnel login` cert -> hidden prompt for a pasted tunnel token, stored mode 600 and never echoed -> quick tunnel |

A timeout or network error is reported as `unknown` and **never** starts a login. Prompts only happen on a real
terminal and never with `--json`, `--dry-run` or `--check` (so the web UI never hangs on a prompt). The web UI can
also pipe a pasted tunnel token to `--store-cf-token` (stdin); it refuses when one is already stored.
`--login` runs the login flow: Kaggle works from a non-interactive host (it opens the host's browser); Colab needs a
terminal because the CLI asks for a pasted code and keeps the result in the Keychain.

**Login relay (web UI).** `--login --relay` makes the login drivable from a browser: the launcher prints a JSON
`prompt` event and reads exactly one line from stdin. Kaggle asks for the API token (kaggle.com > Settings > API >
Create New Token): it is validated with the CLI in an isolated HOME and env `KAGGLE_API_TOKEN` (so an existing OAuth
login cannot make a bad token look fine), then written to `~/.kaggle/access_token` (dir 700, file 600; `credentials.json`
is never touched). Colab runs `colab usage` with piped stdio, shows the Google sign-in link (only an `https://accounts.google.com`
URL is ever rendered as a link) and feeds the pasted code to the CLI. If `usage` already works nothing is asked. A driver
that cannot answer (plain `--json`, stdin at EOF) gets an immediate failure, not a hang. Pasted values are registered
with the redactor the moment they arrive and never appear in logs, results or error bodies.
**Colab in Docker**: the CLI keeps its login in the OS keyring, which a container lacks. The dashboard offers two routes
(see "Logins" below): the host bridge (the Mac runs the launcher, Keychain intact) or importing a `token.json`.

`--cf-api-token-stdin` creates the tunnel and DNS from a Cloudflare API token read from stdin (Account: Cloudflare Tunnel
Edit, Zone: DNS Edit). The API token lives in memory for that run; only the resulting tunnel token and hostname are
stored. The UI shows this form (and the tunnel-token form) only while no Cloudflare setup exists.

**Prompt only when needed.** A launch with valid logins and a stored tunnel asks nothing, even on a terminal. The
Cloudflare question is asked only by `--setup`; a launch without any Cloudflare setup uses a quick tunnel and says so.
When a launch stops on a missing login, its JSON result carries the failing `checks`; the web UI shows them with a Log in
button and, after the login succeeds, re-posts the blocked action by itself.

**Compute units.** An L4 session burns Colab compute units for as long as it exists (the rate is whatever `colab usage`
reports; it is logged on creation). T4 is cheaper (`--gpu T4`). The launcher never stops a session by itself; `--down` does.

`--restart` keeps your tuning. Precedence for `GENERATION_CONCURRENCY`, `VISOSWAP_PROFILE` and the other whitelisted
settings: flags (`--concurrency N|auto`, `--profile/--no-profile`) > `colab.env` (`GENERATION_CONCURRENCY`,
`VISOSWAP_PROFILE`) > the environment of the running uvicorn (read from `/proc` before it is killed; only whitelisted
keys, and only they are printed) > `/content/visoswap_launch.json` from the last launch > defaults (profile off,
no worker env var at all so the backend's own auto policy applies, concurrency auto). A restart never adds `VISOSWAP_PROCESS_WORKERS` if the old process
had none. The same logic runs when a launch restarts because the code changed.

**Extra model files.** `--extra-models NAMES` (or `VISOSWAP_EXTRA_MODELS` in `colab.env` / `kaggle.env`, so
dashboard and phone launches get it without UI work) adds model files to the `default` subset without changing it:
`--extra-models GFPGANv1.4,FaceLandmark5` is the 256-plus-restorer setup. Precedence is the same as the knobs
above; `--extra-models none` clears a configured value and removes it from the saved state. The flag counts as a
knob: on Colab it alone makes a healthy backend restart, and on a running Kaggle kernel you must add `--restart`.
A value in the env file alone forces neither. On Colab, and a restart that carries a value runs the model download
step first — a restart on its own downloads nothing, and the startup check would otherwise refuse the files it
has just been told to require. Without the variable, behaviour is unchanged (`DEFAULT_SWAP_MODELS` is untouched;
a new `MODELS_SUBSET` value would have been wrong, because anything except `default` means *all* models).
Extra download per fresh host: `GFPGANv1.4` 340,256,690 bytes (~340 MB); `FaceLandmark5` (`res50.onnx`, needed
only by the restorer alignment `Reference`) 109,887,314 bytes (~110 MB). Colab and Kaggle set
`MODELS_VERIFY_MODE=fast`, so the startup check is presence and non-zero size, not a hash; the downloader hashes
what it fetches, and files already present are not hashed again.

## First-time setup

1. Cloudflare (once, per target). Pick one:
   - API token: put `CF_API_TOKEN=...` (Account: Cloudflare Tunnel Edit; Zone: DNS Edit, Zone Read) in the
     env file. The launcher creates a remote-managed tunnel with ingress `hostname -> http://localhost:8000`.
   - or `cloudflared tunnel login` (writes `~/.cloudflared/cert.pem`); the launcher creates/finds the tunnel,
     routes DNS and fetches the token.
   - or nothing: a `trycloudflare.com` quick tunnel is used (URL changes every launch; Kaggle has no log API, so
     you copy the URL from the kernel log page).
   Set `VISOSWAP_HOSTNAME` (and optionally `CF_ZONE`, `CF_TUNNEL_NAME`) to use your own domain. If token and
   hostname are already in the env file this step does nothing. Existing tunnels are never modified or deleted
   and DNS is never overwritten.
2. Kaggle: `pip install kaggle`, then `kaggle-launch.sh --login`. Colab: install the CLI, then `colab-launch.sh --login`
   (Google login, stored in the OS keychain). Both are also offered automatically on the first launch from a terminal.
3. `kaggle-launch.sh --setup` / `colab-launch.sh --setup` (or just launch; setup runs automatically).

## What each step does

Kaggle: CLI + auth probe -> kernel slug (`<user>/visoswap-studio`) -> Cloudflare -> model dataset
`<user>/visoswap-models` (if missing and `model_assets_owned/` exists locally, offers to create it; otherwise the
notebook downloads models itself, about 30 s) -> kernel status -> build a private bundle of
`visoswap_kaggle.ipynb` with the token injected (temp dir, deleted afterwards) -> push -> wait for RUNNING
(delete + re-push every 5 min while queued) -> wait for `/api/health` to answer `"status":"ok"` (about 5 min) -> save URL.
A kernel that is already running and healthy is reused; unknown status or expired auth aborts without touching it.

Colab: CLI + login -> reuse the session (`l4`, or the only existing one, whatever its GPU is: a mismatch is logged; **never creates a second one**) or request
a GPU with retries every 30 s up to `--max-wait` (re-checking `colab sessions` around every attempt) -> probe the VM
-> Cloudflare (a token already at `/content/cf_token` on the VM is reused) -> pip install only what is missing
(torch untouched; `onnxruntime-gpu` chosen by torch's CUDA major), plus `ffmpeg` and `aria2` via the host's apt
-> git fetch/checkout the ref -> model bootstrap
-> upload token as a 600 file -> start uvicorn and cloudflared detached -> verify health through the public URL.
`--restart` restarts the two processes in the same session. `--down` is the only code path that runs `colab stop`.

## Troubleshooting

| Symptom | Cause / fix |
|---|---|
| Model download slow (<<1 MB/s, hours of ETA) | `aria2c` is missing on the host, so bootstrap fell back to one `requests` stream. Both hops install it: the Colab `deps` step runs `apt-get update && apt-get install aria2` alongside ffmpeg, the Kaggle notebook's system cell adds the same package, and the downloader itself installs it on demand (`apt-get update` first: a fresh VM has empty package lists, so a bare install silently finds nothing). Check with `aria2c --version`; `VISOSWAP_DL_CONNECTIONS` (default 16) sets the connection count |
| `Kaggle CLI is not authenticated` | credentials expired: `tools/launchers/kaggle-launch.sh --login` |
| `kernel status ... was denied` | Kaggle's message for a kernel that does not exist; the launcher cross-checks `kernels list` and refuses to guess if they disagree |
| Colab: `no Google login stored` / login expired | run `tools/launchers/colab-launch.sh --login` in a terminal (it runs `colab usage`; paste the code; the launcher does this itself when run from a terminal); from the dashboard use Logins (relay code, token file, or the host bridge) |
| `--check` says `unknown` | CLI timed out or no network; nothing was changed and no login was started: retry |
| Kernel QUEUED forever | launcher deletes and re-pushes every 5 min; otherwise Kaggle has no free GPU |
| Push fails / GPU session limit | max 2 GPU kernels per account; run `--down` on old ones, check phone verification |
| Kernel disappears after 90 min | `MAX_RUNTIME_MIN` guard; use `--max-minutes N` (0 = never) with `--restart` |
| Browser shows Cloudflare 1033 / 502 | tunnel or uvicorn still starting (about 5 min); health only counts when the body has `"status":"ok"` |
| `--concurrency/--profile` refused on a running kernel | they only apply to a new kernel: add `--restart` |
| Colab: no GPU after N minutes (`Service Unavailable`) | capacity is scarce; retry later, raise `--max-wait`, or switch `--gpu T4`/`L4`. `Backend rejected accelerator ... quota or entitlement` fails at once (not retried): use `--gpu T4` |
| Colab `no session has a GPU` | it was created as CPU: `--down` then launch |
| Colab "N sessions exist and none is named" | set `COLAB_SESSION` in `colab.env`; no second session is ever created |
| Colab remote step failed | steps are idempotent: re-run; `--logs both` for uvicorn/tunnel logs |
| `DNS record ... already points elsewhere` | the launcher never overwrites DNS; fix by hand or change `VISOSWAP_HOSTNAME` |
| Another launcher run in progress | per-target lock (`~/.visoswap/<target>.lock`), shared with the web UI |
| Colab `[?] <endpoint>` session, `Session '?' not found` | that session was started on **another machine**, so this machine has no local record of it and cannot `exec`/`stop` it. Start and stop a session from the same machine: use the machine that started it, or end it in Colab in the browser (Runtime > Manage sessions), then launch again. The launcher never adopts it, never asks for a second GPU because of it, and `--status` only probes the public URL (`orphan: true`) |
| `could not list Colab sessions` | `colab sessions` failed (crash, network, timeout): the list is **unknown**, not empty. The launcher retries 3 times, 5 s apart, and then stops; while the list is unknown it never requests a GPU and never claims there is none. Check the network and `colab sessions` in a terminal |
| `the stop was not confirmed` | `colab stop` exits 0 even when it did nothing. The launcher re-lists up to 3 times, 5 s apart, and only reports a stop when the session's endpoint **and** name are gone. If it says this, the GPU may still be billing: check Colab > Runtime > Manage sessions |
| `remote step 'start' failed: no completion marker` | the step ran out of time or crashed. The launcher then prints `/content/start.log` from the VM (also `--logs start`): the last line is how far it got. No such file means the script never ran. The `cloudflared` download is limited to 3 tries of 105 s at most. The GPU keeps running: Stop it if you do not retry |
| `tunnel did not connect` | the cloudflared process ran but never registered. The launcher restarts cloudflared once, then prints the last 5 tunnel log lines with token-like runs redacted. `--logs tunnel` for more; the token itself is never printed |

### Launch history

Every real (not `--dry-run`) `launch` and `restart` appends one JSON line to `<VISOSWAP_HOME>/launch_history.jsonl`
(mode 600, newest 200 lines kept), so the success rate can be measured:

```json
{"at": "2026-01-31T09:12:44Z", "action": "launch", "gpu": "L4", "ok": false, "s": 214.3, "step": "session", "cat": "assign"}
```

`cat` is one fixed word — `list`, `orphan`, `assign`, `probe`, `deps`, `repo`, `models`, `start`, `public_url`,
`cancelled`, `other` — and only appears on a failure. The file never holds an error message, a URL, a session id, an
endpoint or a key. `step` is a fixed word too (`preflight`, `session`, `probe`, `tunnel`, `deps`, `repo`, `models`,
`upload`, `start`, `public_url`; the action name if the run never reached one). The dashboard's **Cancel** kills the
launcher with SIGKILL, so a run cancelled there writes **no line**; `cancelled` means Ctrl-C. A write error (read-only home, full disk) is swallowed: it can never change a launch result.

## Web UI (optional)

`tools/launchers/webui/`: FastAPI + a single mobile-friendly page. Shows both targets (state, health, URL, copy),
buttons Launch / Restart / Provision / Stop, a login-status panel per service (Kaggle, Colab, Cloudflare) and a live log.
The panel shows each check; a failing login shows the exact command to run in a terminal, with a **Log in** button for
Kaggle (paste the API token into a hidden field) and Colab (open the Google link, paste the code) when the UI runs natively,
and hidden-input forms for a Cloudflare tunnel token (stored mode 600, never shown again, refused if one exists) or a
Cloudflare API token (creates the tunnel and DNS; not stored). After a login the blocked action continues automatically. It shells out to the same launchers (`--json`).

```
tools/launchers/webui/run.sh start      # Docker, http://127.0.0.1:8765  (stop: run.sh stop)
tools/launchers/webui/run.sh native     # without Docker (use this for Colab on macOS, see below)
tools/launchers/webui/run.sh fake       # fake launchers, no credentials (UI development)
make -C tools/launchers webui-up        # same as start
```
The access token is created on first start (`~/.visoswap/webui_token`, mode 600) and printed once; paste it into
the page (kept in the browser's localStorage; "Sign out" forgets it).

Phone access:
- LAN: `WEBUI_BIND=0.0.0.0 tools/launchers/webui/run.sh start` (native: `WEBUI_HOST=0.0.0.0`), open
  `http://<mac-lan-ip>:8765/`, enter the token. Plain HTTP: only on a network you trust.
- Away from home: put it behind a Cloudflare tunnel with **Cloudflare Access** (SSO) in front, keeping the bind
  on 127.0.0.1. Not set up by this repo.

## Dashboard

The page is a dashboard for both backends. Cards show state (down, starting, queued, running, unreachable, healthy, error;
always with a text label), URL, health detail (concurrency, process mode, access key on/off), GPU, uptime, and for Kaggle
time left of `--max-minutes`.

A card never says "running" unless the backend itself answered `/api/health`. The platform's own view is necessary but not
sufficient: `kaggle kernels status` reports what Kaggle last recorded, so a deleted kernel kept showing a green running
card with a URL while the public host answered 530, and a Colab session whose runtime had stopped failed the probe and
turned the whole card red as "error". Those are now `unreachable` (platform says running, nothing answers) and `down` (no
session, or a probe that could not reach it), respectively. `unreachable` still holds a GPU and still bills, so it warns
and offers Stop rather than Start; it is only excluded from being called healthy. A stopped Colab runtime reports
`SESSION_ONLY` with a compute-units warning instead of an error. Uptime and time left are estimates: Kaggle uses `lastRunTime` from `kernels list` (fallback: the time
the launcher recorded), Colab uses the uvicorn process age; unknown values read "unknown", never a guess. Data is cached
(stale-while-revalidate, single-flight) so polling never hammers the CLIs; the page refreshes every 15 s, every 2.5 s
while an action runs.

- **Start / Restart / Stop**: Stop asks for confirmation. Options (fixed lists only, no free-form flags): Colab GPU L4/T4
  (new session only), concurrency, profiling, access key on/off (uses `~/.visoswap/api_key`); Kaggle concurrency,
  profiling, max minutes. The live job log streams below the cards.
- **Quotas**: Kaggle GPU hours with reset date, Colab compute units with burn rate and hours left. Cached 10 min,
  refresh button, warning when low (`QUOTA_LOW_HOURS`, `QUOTA_LOW_UNITS`).
- **Logs**: launcher job log (kept across restarts), Kaggle kernel log, Colab uvicorn and tunnel logs; tail 10-1000 lines;
  everything redacted. The Kaggle pane also links to the kernel page (`https://www.kaggle.com/code/<owner>/<slug>`) above
  the log, because `kaggle kernels logs` prints nothing without `-f` while a kernel is still starting: the pane can be
  legitimately empty and the live log is only on that page. `/api/logs/...` returns `log_url` (always present, empty when
  there is no page, e.g. the job log) and the shells render it with `textContent`/`h()`, never `innerHTML`. Only an
  `https` URL on a known console host is passed through.
- Endpoints (all bearer-authed except `/healthz`): `GET /api/dashboard`, `/api/quotas`, `/api/checks`,
  `/api/logs/{target}/{source}`, `POST /api/targets/{t}/{start|launch|restart|stop|provision|login}`, secret forms
  `cloudflare-token`, `cloudflare-api-token`, `kaggle-json`, `colab-token`; jobs under `/api/jobs/{id}`.

### Logins (backup methods) and where each works

| Method | Native | Docker | Docker + bridge |
|---|---|---|---|
| Kaggle: paste API token (`access_token`) | yes | yes (stored in the volume `kaggle/`) | yes |
| Kaggle: upload `kaggle.json` (legacy key, validated in an isolated HOME) | yes | yes | yes |
| Colab: Google relay code (open link, paste code) | yes | no (no keyring) | yes (runs on the Mac) |
| Colab: import `~/.config/colab-cli/token.json` (legacy token-file fallback, no keyring needed) | yes | yes (HOME is the volume) | yes |
| Colab: native command shown in the UI | yes | shown only | shown only |
| Cloudflare: tunnel token paste (stored mode 600, never shown) | yes | yes | yes |
| Cloudflare: API token (creates tunnel and DNS, not stored) | yes | yes | yes |

Host bridge (macOS): `run.sh bridge start` (also done by `run.sh start` on macOS; `WEBUI_BRIDGE=0` skips) runs
`bridge.py` on the Mac, authenticated by the same `webui_token`. The container sets `LAUNCHER_BRIDGE_URL=http://host.docker.internal:8766`
and the bridge runs the launcher on the host, so the Keychain-backed Colab login is used and the relay code works.
Tradeoff: a host process listens on the bridge port (`BRIDGE_HOST`, default 0.0.0.0 so Docker can reach it; set it to the
docker0/Desktop gateway address to narrow it) and anyone holding the token can start launcher jobs through it; it only
accepts the same fixed action allowlist. Linux hosts have no Keychain issue: use the token-file import.

Docker layout: one volume `${VISOSWAP_HOME:-~/.visoswap}` at `/data/visoswap` holds env files, `webui_token`, `api_key`,
`kaggle/` (Kaggle config) and `home/` (writable HOME). The repo is mounted read-only; no `~/.kaggle` or colab mounts.

### Not verified

Everything above is covered by tests with fake `kaggle`/`colab` binaries and by driving the UI in fake mode. Not yet
verified: a real `docker compose build/up`, container-to-host bridge reachability, real CLI behaviour for the new flags,
non-root/volume persistence/healthcheck on a Docker host.

### Threat model

The UI can spend GPU quota and its host holds credentials. Controls: bearer token on every `/api` route
(constant-time compare, header only, never in URLs); failed-auth lockout (10 per 5 min per IP) and 6 actions
per minute; one running action per target; fixed target/action allowlist (no arguments from the client); Stop
needs an explicit confirm; loopback bind by default; no endpoint returns env-file or credential contents and all
streamed output passes a redactor (known secret values, JWT/token shapes, `--token X`); CSP, `no-store`; container
runs as non-root, read-only root fs, all capabilities dropped, repo mounted read-only.
Credentials you submit through the UI (Kaggle token, Colab code, Cloudflare tokens) cross the LAN in plain HTTP: use it only on a network you trust, or terminate TLS in front. The server never logs, echoes or stores them beyond the destination file; error bodies are generic. Not covered: TLS (use Cloudflare/Access or a trusted LAN), anyone with the token (full control), a compromised
host. `~/.visoswap` is mounted read-write because launchers save URLs and tokens there; the bridge (if enabled) is an extra host listener, see Logins.

## Tests

`python -m pytest tests/launchers` (no network; fake `kaggle`/`colab` binaries in `tests/launchers/fakes`).
