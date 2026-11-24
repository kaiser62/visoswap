# VisoSwap iOS app: implementation plan (rev 3, final)

Status: plan only, nothing built. Rev 2 (2026-11-24) applies the user's answers: iOS floor raised, install via
LiveContainer, shared-secret auth in the MVP, 720p/480p downscale, backend presets, source-face-only.
Sources: branch `mac-silicon` (Swift client) and the `master` worktree `../visoswap-master-fixes` (backend, web).
`backend/` and `frontend/src` are identical in both trees except `backend/config.py`, `services/engine_backend.py`,
`services/generator.py`, `services/process_generator.py` (master only) and `workers/generation_worker.py`; none
change the HTTP surface, so `backend/...`/`frontend/...` refs hold for both, `swift/...` means `mac-silicon`.
UI mockups: `docs/mockups/ios-A-mobile-style.html` (follows `/mobile`) and `docs/mockups/ios-B-native-style.html`
(native iOS). **Decision (rev 3): A, the `/mobile` style.** B is kept as reference only.

---

## 1. Goal and scope

**Goal.** A native iPhone client for the existing FastAPI backend doing what `/mobile` does
(`frontend/src/mobile/*.tsx`), with better upload, playback, save/share, and per-backend auth.

**MVP**
1. Backends: editable entries with presets: Kaggle `https://swap.basic.int.eu.org`, Colab
   `https://clswap.basic.int.eu.org`, Mac local `http://<mac>.local:8000` (manual entry), Windows PC
   `http://192.168.1.109:8000`, plus custom URLs. Health, latency, offline reason, access key per backend.
2. Projects: list, create, delete, rename (per backend).
3. Target video from Photos/Files (or URL) with upload quality **Original (LAN only) / 720p / 480p** and a size
   estimate; foreground upload with progress.
4. Source face: pick photo, crop on device (Vision face rect), JPEG upload to the library, activate. The target face
   in the video stays auto-chosen (`services/faceselect.py:45 choose_target`; `POST /face` always returns
   `target_index: 0`, `backend/api/projects.py:211-263`).
5. Runs: Stream-Live / Interval / Export (full or range), start/stop/force stop.
6. Watch: original video + generated frame overlay, buffer-ahead indicator, counts, throughput.
7. Result: download `/api/projects/{id}/output` (as `/mobile` does, `MobileTakesView.tsx:124-136`) when
   `recording.available` and not running, badge "partial" unless `complete` (a run stopped early stays `.part` and
   exports `*.partial.mp4`: `services/recorder.py:111-127, 545-552`, `config.py:112`); takes list unfiltered;
   Save to Photos / Share.

**Later:** compose queue, retry-failed, preview, engine settings presets, face groups, iPad, Bonjour (blocked under
LiveContainer, 5.2), chunked upload (B2), per-target face picking (B4).

### Playback decision: AVPlayer on the original + generated-frame overlay
- `/mobile` plays `video_src` (= `/api/projects/{id}/video`, `projects.py:275`) in `<video>` and overlays the
  generated frame at or before the playhead, prefetching ahead and reporting the playhead every 500 ms
  (`MobileStudioView.tsx:6-7, 93-109, 147-262, 418-460`). No MSE/HLS exists in the backend.
- The Mac client already ports it: `swift/Sources/VisoSwapMac/PlayerController.swift`.
- `/video` supports Range (`backend/api/playback.py:35-128`). `/output` (`:131`) is a fragmented mp4 that grows
  during a run (`services/recorder.py:1-25`); AVPlayer fixes its length at first request, so use it (or
  `/api/takes/{name}`, `api/gallery.py:90`) only after the run, as a download.

### Backend work in the MVP
- **B3 Shared-secret auth: mandatory** (spec in 2.1).
- B1 (small, with B3): `/api/health` adds `auth: "required"|"off"` and `version`.
- B2 chunked upload: **later**, not MVP (decision 5).

---

## 2. API inventory

JSON is snake_case (Swift `.convertFromSnakeCase`, `swift/Sources/VisoSwapCore/APIClient.swift:20`). Errors are
FastAPI `{"detail": "..."}`; 422 is `{"detail": [{loc,msg,type}]}` (not parsed by `APIClient.detail`, `:56`).
Unknown project: 404 `project not found` (`backend/api/deps.py:27`). After B3 every row below except #1 and #25 needs the key.

| # | Method, path | Request | Response | Ref | Notes |
|---|---|---|---|---|---|
| 1 | GET `/api/health` | – | `{status:"ok", ffmpeg, ytdlp, default_backend, concurrency}` (+ `auth`, `version` after B1) | `backend/main.py:168` | Unauthenticated. Swift calls `/api/backends` instead today (`APIClient.swift:101`). |
| 2 | GET `/api/projects` | – | `[Project]` | `api/projects.py:46` | `_public()` adds `has_video, video_src, video_filename, source_face_id, effective_interval` (`:266`). |
| 3 | POST `/api/projects` | `{name?}` | 201 `Project` | `projects.py:33` | |
| 4 | GET `/api/projects/{id}` | – | `Project` + `counts` | `projects.py:52` | `status`/`error` carry async URL-bind failures (`main.py:118-145`). |
| 5 | PATCH `/api/projects/{id}` | `ProjectUpdate` | `Project` | `projects.py:61`, `api/schemas.py:28` | interval/mode change re-plans queue. |
| 6 | DELETE `/api/projects/{id}` | – | 204 | `projects.py:88` | |
| 7 | POST `/api/projects/{id}/source` | multipart `file` | `Project` | `projects.py:98` | Exts `.mp4 .m4v .mov .mkv .webm ...` (`services/video.py:26-29`); cap 8 GiB (`config.py:121`) -> 413; ffprobe 400. Synchronous. |
| 8 | POST `/api/projects/{id}/url` | `{url}` | `Project` | `projects.py:138` | Synchronous download; private hosts refused (`video.py:41-56`). |
| 9 | GET `/api/projects/{id}/video` | Range | 200/206 | `playback.py:102` | AVPlayer source. |
| 10 | GET/POST `/api/faces` | – / multipart `file` | `[Face]` / 201 `Face` | `api/faces.py:72,42` | Only `.jpg .jpeg .png .webp .bmp` (`services/facestore.py:45`): HEIC must be re-encoded. |
| 11 | GET `/api/faces/{id}/thumbnail`, `/image` | – | image, immutable | `faces.py:93,99` | |
| 12 | DELETE `/api/faces/{id}?force=` | – | 204 / 409 + projects | `faces.py:120` | |
| 13 | POST `/api/projects/{id}/face` | `{face_id}` | `{assignments:[{target_index:0,...}]}` | `projects.py:211` | 409 while running; clears frames. |
| 14 | POST `.../scheduler/start` | `{full_video?, current_time, range_start?, range_duration?, generation_mode?}` | `GenerationStatus` | `api/generation.py:22`, `schemas.py:107` | 400 no video/face/config; 503 no ffmpeg; slow on cold kernel. |
| 15 | POST `.../scheduler/stop?force=` | – | `GenerationStatus` | `generation.py:99` | |
| 16 | POST `.../playback` | `{current_time, seeked}` | `{running, current_time, window_start?, window_end?}` | `generation.py:143` | Throttle 500 ms + on seek. |
| 17 | GET `.../generation/status` | – | `{running, full_video_mode, current_time, counts, average_duration, recording:{available,complete,bytes}}` | `generation.py:168,186` | Poll fallback. |
| 18 | POST `.../generation/retry-failed` | – | `{requeued, ...}` | `generation.py:175` | Later. |
| 19 | GET `.../frames` | `?status&start&end` | `{interval, duration, frames:[{timestamp,status,...,url}]}` | `playback.py:158` | `url` versioned `?v=` (`services/cache.py:110`). |
| 20 | GET `.../frame/{key}?v=` | – | image (webp default), immutable | `playback.py:193` | One GET per overlay frame. |
| 21 | GET `.../output` | Range | mp4, `X-Recording-Complete` | `playback.py:131` | See 1.7. |
| 22 | GET `/api/takes`, GET/DELETE `/api/takes/{name}` | Range | list / mp4 / 204 | `gallery.py:61,90,104` | Global list. |
| 23 | POST/GET `.../preview`; compose endpoints | | | `api/preview.py:38,95`; `api/compose.py:28-82` | Later. |
| 24 | WS `/ws/projects/{id}` | header/cookie key | events | `api/ws.py:25` | Ping every 20 s (`:22`). No SSE exists. |
| 25 | POST `/api/auth/session` (new, B3) | `{key}` | 204 + `Set-Cookie` | new `backend/auth.py` | Web login. |

**Events** (parsed by `SocketEvent.parse`, `swift/Sources/VisoSwapCore/Models.swift:161-199`): `hello`
(`ws.py:43`), `ping`, `scheduler_started/stopped` (`services/scheduler.py:326,425`), `seek_reprioritized` (`:522`),
`queue_updated` (`:769`), `generation_started` (`workers/generation_worker.py:109`), `generation_completed{timestamp,
path,duration}` (`:147-158`), `generation_failed{timestamp,error}` (`:244`). Socket is advisory; refetch `/frames`
on reconnect. The web app bootstraps then relies on WS with no poll loop (`frontend/src/state/MediaContext.tsx:303-330,
388-396`); iOS adds a 3 s status poll only while the WS is down.

**Tunnel down/restart.** Notebooks expose `127.0.0.1:8000` via cloudflared (`visoswap_kaggle.ipynb` Step 6; the Colab
notebook is not in either repo). Stopped kernel -> Cloudflare **HTML** 530/1033 or 502; slow origin -> 524 (timeout
believed ~100 s, unverified). Client rules: non-JSON 5xx/52x with `cf-ray` = "offline (kernel stopped?)"; 404 on a
remembered project after restart = "backend restarted, project gone"; after 524/timeout on #8/#14 re-read state.

### 2.1 B3: shared-secret auth (backend task, spec)
- **Config:** `api_key: str = Field(default="", validation_alias=AliasChoices("VISOSWAP_API_KEY"))` in
  `backend/config.py` (near `:120`). Empty = auth off (LAN dev and existing tests unchanged).
- **Credential:** header `X-VisoSwap-Key: <key>` **or** cookie `visoswap_key=<key>`. Compare with
  `hmac.compare_digest` on UTF-8 bytes. Never accept it as a query param on API calls (lands in Cloudflare logs).
- **Where:** new `backend/auth.py` with a **pure ASGI middleware** (Starlette `BaseHTTPMiddleware` would not see
  WebSocket scopes) registered in `create_app()` (`backend/main.py:148-163`, CORS at `:156`) *before* `CORSMiddleware` so CORS stays
  outermost and preflights pass. HTTP: 401 JSON `{"detail":"missing or invalid access key"}`. WebSocket: reject before
  accept (client sees HTTP 403 on the handshake); defence-in-depth check in `api/ws.py:25` before `accept()`.
- **Protected, by prefix:** `/api/`, `/ws/`, `/url` (the `/url=...` shortcut, `main.py:178`) and `/` when the query
  has `url=` (`main.py:196`). **Everything else is open** (static UI shell and assets, `/mobile*`; no user data),
  plus exemptions inside the prefixes: `GET /api/health` (liveness + `auth` field only; lets the app tell offline from
  wrong key), `POST /api/auth/session`, and `OPTIONS`.
- **Cache headers:** frames and face images are `public, max-age=31536000, immutable` (`playback.py:221`,
  `faces.py:39`); change to `private, max-age=31536000, immutable` so shared caches (Cloudflare) do not keep keyed data.
- **Cross-site GETs:** with a `SameSite=Lax` cookie, a link to `/url=...` from another site still creates a project
  and downloads. Accepted for a personal deployment (no data leaks, only work); mitigation if needed later: make the
  shortcut show a confirm page.
- **Wrong key vs offline (app):** health OK + `GET /api/backends` 401 -> "wrong access key".
- **Web UI / `/mobile`:** `<video>`, `<img>`, `<a download>` and browser WebSocket cannot send headers, so the web
  uses the cookie. `request()` in `frontend/src/lib/api.ts:43` shows a key prompt on 401, posts `/api/auth/session`,
  retries. Cookie: `HttpOnly; SameSite=Lax; Path=/; Max-Age=2592000`; `Secure` only when the request was https,
  detected from `X-Forwarded-Proto` (cloudflared is expected to set it; verify) else `request.url.scheme`, so LAN
  http still works. No `/?key=` shortcut: it would put the key in Cloudflare logs and browser history, the same leak
  as a query param.
- **Native app:** header on every `URLRequest` whose host matches the backend (`APIClient.absolute` passes absolute
  URLs through, so check host before attaching): `send`, multipart, frame fetches, WebSocket. A rejected WS handshake
  is ambiguous (`ws.py:28-36` also closes before accept for an unknown project), so `ProjectSocket` stops
  reconnecting and the model classifies with one `GET /api/projects/{id}`: 401 = wrong key, 404 = project gone.
  AVPlayer cannot take custom headers publicly, so pass the cookie: `AVURLAsset(url:, options:
  [AVURLAssetHTTPCookiesKey: [HTTPCookie]])` (public key) for `/video` and remote result playback.
- **Other clients:** Mac `AppModel` + `APIClient(baseURL:apiKey:)` and `visoswap-smoke` read `VISOSWAP_KEY`.
- **Notebooks:** Kaggle reads a Kaggle Secret `VISOSWAP_API_KEY` into the env before starting the backend; same for
  the Colab notebook (location unknown, user to point to it).
- **Tests:** `tests/` backend: key unset (all current tests pass), key set (401 without, 200 with header, 200 with
  cookie, WS rejected, health exempt, `/url=` protected). Land on `master` and cherry-pick to `mac-silicon`.

---

## 3. Architecture

### Toolchain and OS floor
- This Mac: Xcode 27.2 (27B52), Swift 6.4.2, iOS 27.2 SDK + Simulator runtime, `xcodegen` installed. SDK
  `ValidDeploymentTargets` start at 15.0, `RecommendedDeploymentTarget` 17.0 (`iPhoneOS.sdk/SDKSettings.plist`).
- Phone: iOS 27.0.1 (`IOS_TESTING.md` saying 16.1.2 is stale; `docs/mac-silicon.md` "No Xcode here" also stale).
- **Floor: iOS 18.0.** Lowest of {18, 26} giving everything needed: `@Observable` (17), SwiftData (17, mature in 18),
  `@Entry`, the `Tab` API, zoom transitions, `onScrollGeometryChange`. iOS 26 mainly adds the Liquid Glass design
  and newer SwiftUI APIs the MVP does not need; building with the 27 SDK restyles standard controls on 26+ anyway. Only iOS 27.x is actually testable
  (27.2 Simulator, 27.0.1 phone), so 18-26 run untested; acceptable for a personal app.
- Set the floor in `ios/project.yml` (app target), **not** in `swift/Package.swift`: `.iOS(.v18)` needs tools-version
  6.0, and Core must keep building for the Mac client (`.macOS(.v13)`). The package keeps `.iOS(.v16)` as a minimum.

### Layout and modules
```
swift/                         shared package (tools 5.9, Swift 5 mode; unchanged platforms)
  Sources/VisoSwapCore/        Foundation-only client, models, FrameIndex, socket, + new files below
  Tests/VisoSwapCoreTests/     new (Swift Testing + MockURLProtocol)
ios/
  project.yml                  XcodeGen -> VisoSwapiOS.xcodeproj (generated, gitignored); deployment 18.0
  VisoSwapiOS/ App/ Model/ Views/ Player/ Media/ Support/ Info.plist
  VisoSwapiOSTests/
  scripts/make-ipa.sh          unsigned device build -> IPA for LiveContainer (5.6)
```
- **Core** stays free of Observation (needs macOS 14) and SwiftUI; the Mac app keeps working.
- **iOS app target:** Swift 6 language mode, strict concurrency. `@MainActor @Observable` models; Core types are
  `Sendable` already (`@unchecked` classes stay in Core).
- Models: `BackendStore` (profiles, selection, health), `SessionModel` (APIClient per backend, projects, faces, takes),
  `StudioModel` (per project: FrameIndex, counts, socket, run control; port of `AppModel.swift:109-235`),
  `PlayerController` (port of Mac file), `TransferModel` (foreground upload/download + progress), `MediaImport`
  (PHPicker, Files, `VideoCompressor`, `FaceCropper`), `KeyStore` (Keychain wrapper).
- **Persistence: JSON** (`Application Support/visoswap/state.json`, `Codable`) for backend profiles, selection, recents,
  last playhead. SwiftData is available at iOS 18 but buys nothing for two tiny lists and adds a migration surface;
  revisit if a local take library is added. Secrets: Keychain only (5.5). UI prefs: `@AppStorage`.

### Core gaps to fix (benefit macOS too)
1. `health()` hits `/api/backends` and accepts any 2xx (`APIClient.swift:101-104`): decode `/api/health`, require
   `status=="ok"`; new `Health.swift`.
2. `APIError.kind`: `.offline(cloudflare:)`, `.unauthorized`, `.timeout`, `.http`, `.validation([String])`, `.decoding`
   (Cloudflare HTML detection, 422 list) in new `APIError.swift`.
3. `apiKey` on `APIClient`: header on all requests and the WS `URLRequest` (`ProjectSocket` takes a `URLRequest`).
4. Multipart (`:77-97`) writes a temp file then `upload(for:fromFile:)`: split body writing into `Multipart.swift`
   and add a progress-reporting delegate-based foreground upload.
5. Models missing `Project.error`, `counts`, `lookahead`, `streamBuffer`; `PlaybackReportResponse.windowStart/End`.
6. `ProjectSocket` (`ProjectSocket.swift:34-68`): `onOpen` fires before open, `attempt` mutated outside lock, no
   liveness: add 45 s no-message reconnect and a connected-state callback.
7. Mac `ImageCache` (AppKit) -> Core `FrameFetcher` returning `CGImage`; Mac wrapper keeps its API.
8. No tests (`swift/Tests` missing); `visoswap-smoke` covers FrameIndex + a live run only.

---

## 4. Screens and flows

Two candidate designs (same six screens, same data; numbers illustrative):
- **A `/mobile` style** (`docs/mockups/ios-A-mobile-style.html`): `/mobile` palette and terms (Studio, Faces,
  Controls, Takes, Queue; "Stream-Live", "Target Video Source", "Recorded Size"). `/mobile` is dark-only and has no
  Backends/Settings screens: A's light theme and those two screens are extrapolated.
- **B native** (`docs/mockups/ios-B-native-style.html`): tabs Studio, Faces, Results, Backends; large titles, grouped
  lists, New Project sheet, full-screen dark player, backend detail as pushed settings.

Screens (both options):
1. **Backends**: presets + custom, health dot, latency, offline reason (530/1033 "kernel stopped", 401 "wrong
   key"), add/edit/delete, test. Re-check every 15 s while visible and on foreground.
2. **New project**: video picker (Photos/Files/URL), quality Original (LAN only) / 720p / 480p with estimate,
   source face row (+ add = pick, crop, upload), mode, Start.
3. **Generating**: upload progress, counts, throughput (fps, s/frame), buffer-ahead seconds vs target
   (`stream_buffer`, default 15 s, `scheduler.py:509`), failed + retry, stop/force stop.
4. **Player**: AVPlayer + overlay, scrubber with generated ranges and buffer-ahead marker, +-5 s, frame step, mute,
   mark in/out for Export range, idle timer off while playing.
5. **Result**: recording status, download progress, local preview, Save to Photos (add-only), Share; takes list with
   partial badge; warning that takes die with the kernel.
6. **Settings** (per backend): name, URL, access key (secure field, Show, Keychain), default upload quality,
   processing scale, prefetch count, playback toggles.

---

## 5. Networking, media and install

### 5.1 ATS / local network (app Info.plist)
```xml
<key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
<key>NSLocalNetworkUsageDescription</key><string>Connects to a VisoSwap backend on your Wi-Fi.</string>
<key>NSPhotoLibraryAddUsageDescription</key><string>Save finished videos to your library.</string>
```
Tunnels are https. Backend binds `0.0.0.0` (`config.py:122`). Under LiveContainer the host's plist probably governs
(5.6), but keep these so Simulator and any normal install work.

### 5.2 Mac discovery
Manual entry (`http://<mac>.local:8000` or IP; `.local` name resolution under LiveContainer checked in S5). Bonjour
browsing needs `_visoswap._tcp` in `NSBonjourServices`; the LiveContainer host list (44 `_tcp` entries) lacks it, so
browsing is expected to fail there: dropped from MVP.

### 5.3 Video downscale (decision 5)
- Options: **Original** (LAN backends only; tunnel backends disable it when > 95 MB), **720p**, **480p**.
- `VideoCompressor` uses `AVAssetReader`/`AVAssetWriter` (H.264 for broad ffmpeg compatibility, AAC 128 kbps) with
  fixed bitrates so the estimate is deterministic: size ≈ duration × (video + audio bitrate) / 8 × 1.02.
  Starting bitrates: 720p 4 Mbps, 480p (854×480) 1.8 Mbps (2:30 clip ≈ 77 MB / 36 MB). Tune in spike S2.
- If 480p is still over 95 MB on a tunnel: block Start and offer **Trim** (time range applied in the reader), or switch
  to a LAN backend. No chunked upload in MVP.
- Reader/writer does not do what export presets do: apply the source `preferredTransform` (portrait clips), convert
  HDR (HLG / Dolby Vision iPhone footage) to SDR BT.709, and check the real output size against the cap before upload.
- Output to `tmp/`, deleted after upload succeeds. Progress shown for transcode and upload separately.

### 5.4 Transfers (LiveContainer-safe)
- **Foreground `URLSession`** for uploads/downloads, delegate progress, `UIApplication.beginBackgroundTask` to cover
  short app switches (system grants roughly 30 s, not enough for a 95 MB upload on a slow link), idle timer disabled
  while transferring, banner "keep VisoSwap open". On interruption: restart upload (server has no resume, `.part`
  is deleted, `projects.py:117-128`); downloads resume via `resumeData` (Range supported).
- No background `URLSession`, no `BGTaskScheduler` (host only permits `com.kdt.livecontainer.bgtask.*`).
- Frames: `URLCache` 50 MB mem / 300 MB disk (frames immutable, `playback.py:221`), decoded `NSCache` ~150 MB by
  cost, thumbnails sized to the view (`CGImageSourceCreateThumbnailAtIndex`), prefetch 8 (tunnel) / 24 (LAN), max 4
  concurrent, cancel behind playhead on seek, purge on memory warning.
- WS per open project; close on background, reopen + refetch `/frames` on foreground. Timeouts: health 10 s,
  JSON 30 s, start/preview 300 s.

### 5.5 Access key storage
`KeyStore`: `kSecClassGenericPassword`, service `visoswap.backend`, account = backend UUID,
`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, **no** `kSecAttrAccessGroup` (LiveContainer assigns one of its
128 groups per container). Spike S6 verifies under LiveContainer; fallback: store in `state.json` with a visible
"not in Keychain" note. LiveContainer containers are not sandboxed from each other, so other guest apps could read it.

### 5.6 LiveContainer: build, install, limits
Evidence tiers: **Read** = LiveContainer README and host `LiveContainer/Info.plist` + `entitlements.xml` at `main`
commit b0f53e8 (2026-11-20), which may differ from the installed release. **Inferred** = reasoning from those.
**Unverified** = needs device spike.

Build and install (dev loop is the Simulator; device gets a re-imported IPA):
1. `cd ios && xcodegen generate`.
2. `xcodebuild -project VisoSwapiOS.xcodeproj -scheme VisoSwapiOS -configuration Release -sdk iphoneos
   -destination 'generic/platform=iOS' -archivePath build/VisoSwap.xcarchive CODE_SIGNING_ALLOWED=NO archive`.
3. `mkdir -p build/Payload && cp -R build/VisoSwap.xcarchive/Products/Applications/VisoSwapiOS.app build/Payload/ &&
   (cd build && zip -qr VisoSwap.ipa Payload)` (wrapped in `ios/scripts/make-ipa.sh`).
4. Move the IPA to the phone (AirDrop/Files), LiveContainer "+" -> select IPA -> run. Update = re-import (data kept:
   unverified).

| Topic | Tier | Consequence for the app |
|---|---|---|
| App is `dlopen`ed into the host, `mainBundle` swapped; signed with LiveContainer's cert (JIT-less) | Read | Unsigned arm64 IPA should be fine; whether an unsigned IPA is accepted is unverified (S5). |
| Guest entitlements not applied; no app extensions; no remote push | Read | No share extension, widgets, push, iCloud, app groups. None needed for MVP. |
| Permissions global (Read); prompts expected to show host strings ("The guest app is requesting for this permission.") | Inferred | Explain in-app before Photos/local-network prompts. |
| JIT optional, only needed for some guest apps | Read | VisoSwap needs no JIT. |
| Host ATS: `NSAllowsArbitraryLoads` + `NSAllowsLocalNetworking` | Read | LAN http works whichever plist is consulted (inferred). |
| Host `NSBonjourServices` = 44 `_tcp` entries, no `_visoswap._tcp` | Read (failure inferred) | Bonjour browsing fails; manual entry. |
| Host `UIBackgroundModes` incl. audio/fetch/processing; BGTask ids `com.kdt.livecontainer.bgtask.*` | Read | Don't use BGTasks; background URLSession relaunch delegate may never reach the guest: unverified, avoided. |
| Keychain: 128 access groups, one per container at random | Read | Works in principle; S6 confirms. |
| `com.apple.developer.kernel.increased-memory-limit` on host | Read | Some memory headroom; still budget < 300 MB. |
| "Fix File Picker" per-app option | Read | If `.fileImporter` fails, enable it; Photos picker preferred. |
| No Xcode debugger on device | Inferred | In-app log viewer (OSLog to file, export via Share). |

---

## 6. Risks and unknowns (ranked)

| # | Risk | De-risk |
|---|---|---|
| R1 | 100 MB tunnel cap vs phone video (1 min 4K ≈ 400 MB). | S2: 150 MB upload through `swap.basic.int.eu.org` (expect 413 HTML); transcode timing/size on the phone. |
| R2 | Per-frame HTTPS GETs over the tunnel may lag stream mode. | S3: 200 frame GETs, p50/p95 at 4 concurrent; if poor, batch-frames endpoint later. |
| R3 | LiveContainer unknowns: unsigned IPA acceptance, Keychain, foreground upload with app switch, update keeps data. | S5/S6 on the phone with a hello-world IPA before Phase 2 UI. |
| R4 | Auth rollout breaks the web UI or notebooks (cookie `Secure` on LAN, `X-Forwarded-Proto` absent). | Backend tests in 2.1; manual check of `/mobile` on LAN http and via tunnel. |
| R5 | Long synchronous calls hit 524. | S4: time `scheduler/start` on a cold Kaggle kernel; "re-read on 524" regardless. |
| R6 | Ephemeral kernels lose projects/takes (~90 min). | 404 handling, "download before kernel stops" prompts. |
| R7 | Remote fastapi unpinned in the notebook; Range behaviour may differ from local Starlette 0.41.3. | S2 also `curl -r 0-99` on `/video` through the tunnel. |
| R8 | Only iOS 27.x testable; floor 18 untested. | Accept; avoid 26/27-only APIs behind `if #available`. |

Not determinable from code: the user's Cloudflare plan limits; LiveContainer release on the phone; whether
cloudflared sets `X-Forwarded-Proto`; where the Colab notebook lives.

---

## 7. Phased tasks

S <= 0.5 day, M 1-2 days, L 3-5 days. "Parallel" = disjoint files. Spikes: S1 was the old iOS 16 device check
(dropped); S2 upload cap + transcode, S3 frame latency, S4 cold-start timing, S5 LiveContainer IPA import +
`<mac>.local` resolution + upload across app switch, S6 Keychain under LiveContainer.

**Phase 0: spikes and shell (gate).** DoD: Simulator + phone (LiveContainer) launch a shell app; spike numbers in this
doc; UI option chosen.
| Task | Size | Files | Depends |
|---|---|---|---|
| P0.1 Build `VisoSwapCore` for iOS Simulator | S | none | – |
| P0.2 XcodeGen project, app entry, root tabs per chosen mockup (placeholder views), Info.plist, `make-ipa.sh` | S | `ios/project.yml`, `App/*`, `Info.plist`, `scripts/*` | P0.1, Q1 |
| P0.3 Spikes S2-S4 (tunnel) | M | this doc | – |
| P0.4 Spikes S5-S6 (LiveContainer) | S | scratch app | P0.2 |
Parallel: P0.3 with everything else.

**Phase 1: backend auth + Core hardening.** DoD: backend tests green with key unset/set; `/mobile` works with key on
LAN http and via tunnel; `swift test` green; Mac app runs against a keyed Mac backend.
| Task | Size | Files | Depends |
|---|---|---|---|
| P1.1 B3+B1: auth middleware, config, health field, WS check, `private` cache headers | M | `backend/auth.py`, `config.py`, `main.py`, `api/ws.py`, `api/playback.py`, `api/faces.py`, `tests/test_auth.py` | – |
| P1.2 Web key prompt + cookie login; rebuild and commit `frontend/dist` (it is tracked in git and the Kaggle notebook clones it, no npm build there) | S | `frontend/src/lib/api.ts`, `frontend/src/components/KeyPrompt.tsx`, `frontend/dist/**` | P1.1 |
| P1.3 Notebook secret wiring (Kaggle; Colab when located) | S | `visoswap_kaggle.ipynb` | P1.1 |
| P1.4 Core: Health, APIError, apiKey (same-host only), socket request + liveness + lock fix + stop on 401/403 | M | `APIClient.swift`, `Health.swift`, `APIError.swift`, `ProjectSocket.swift` | P0.1 |
| P1.5 Core: models, Multipart + progress, `APIClientProtocol` | S | `Models.swift`, `Multipart.swift`, `APIClientProtocol.swift` | P1.4 |
| P1.6 Core: `FrameFetcher`; Mac `ImageCache` wraps it (API unchanged) | M | `FrameFetcher.swift`, `VisoSwapMac/ImageCache.swift` | P0.1 |
| P1.7 Core tests + Mac/smoke key support | M | `swift/Tests/**`, `Package.swift`, `VisoSwapMac/AppModel.swift`, `visoswap-smoke/main.swift` | P1.4-P1.6 |
Parallel: backend track P1.1 -> P1.2/P1.3 alongside Swift track P1.4 -> P1.5, with P1.6 independent.
Land P1.1-P1.2 on `master`, then cherry-pick to `mac-silicon`; `backend/config.py` differs between branches, so that
file needs a manual merge.

**Phase 2: iOS MVP shell.** DoD: on Mac LAN and one tunnel backend: add backend with key, see
health/wrong-key/offline, create project, upload with 720p/480p/original, add + activate a face.
| Task | Size | Files | Depends |
|---|---|---|---|
| P2.1 BackendStore, KeyStore, JSON persistence, Backends + Settings screens | M | `Model/BackendStore.swift`, `Support/KeyStore.swift`, `Views/Backends*`, `Views/Settings*` | P0.2, P1.4 |
| P2.2 SessionModel + Projects list | M | `Model/SessionModel.swift`, `Views/Projects*` | P2.1, P1.5 |
| P2.3 Faces: picker, Vision crop, JPEG, upload, activate | L | `Views/Faces*`, `Media/FaceCropper.swift` | P0.2, P1.5 |
| P2.4 Video import + `VideoCompressor` (orientation transform, HDR to SDR, estimate, trim, real-size check vs cap) | L | `Media/VideoImport.swift`, `Media/VideoCompressor.swift` | P0.2 |
| P2.5 TransferModel (foreground upload/download, background-task grace, resume) | M | `Model/TransferModel.swift` | P1.5 |
| P2.6 New Project screen (screen 2) wiring P2.3-P2.5 | M | `Views/NewProject*` | P2.2-P2.5 |
Parallel: P2.1, P2.3, P2.4 (each fills a P0.2 placeholder, no `App/*` edits); P2.5 with P2.4 once its API is agreed.

**Phase 3: Studio, playback, results.** DoD: full flow on the phone via LiveContainer against Kaggle (or Colab) and
the Mac: live overlay keeps up, export run, download, Save to Photos; killed kernel shows "offline"; wrong key shows
"wrong key".
| Task | Size | Files | Depends |
|---|---|---|---|
| P3.1 StudioModel (socket, index, poll fallback, run control) | M | `Model/StudioModel.swift` | P2.2 |
| P3.2 PlayerController (AVPlayer + cookie, overlay, scrubber, buffer marker) + Player screen (4) | L | `Player/*` | P3.1, P1.6 |
| P3.3 Generating screen (3): counts, throughput, buffer, stop | M | `Views/Generating*` | P3.1 |
| P3.4 Results screen (5): download, preview, Photos, share, partial badge | M | `Views/Results*` | P2.5 |
| P3.5 Banners, 404/524 recovery, in-app log viewer | S | `Views/Banners.swift`, `Support/Log*.swift` | P3.1 |
Parallel: P3.2, P3.3, P3.4 after P3.1 (P3.4 needs only P2.5).

**Phase 4 (later):** retry/preview/compose/presets, iPad, B2 chunked upload, B4 target-face picking, accessibility
pass (`swiftui-accessibility-auditor`).

**Test plan.** Unit (Core): MockURLProtocol with recorded responses for every row in section 2; error mapping
(string detail, 422 list, Cloudflare 530 HTML, 524, 401, timeout); `SocketEvent.parse`; FrameIndex; multipart bytes;
key header on HTTP and WS requests. Backend: `tests/test_auth.py` (2.1). Integration (opt-in `VISOSWAP_IT_URL`,
`VISOSWAP_KEY`): Mac backend with key: health -> project -> 3 s mp4 -> face -> 1 s export range -> wait `recording`
-> download -> delete. App: view-model tests on `APIClientProtocol` stubs; `VideoCompressor` estimate vs actual on a
fixture. Simulator: iOS 27.2 against `http://localhost:8000`. Device (LiveContainer): LAN + tunnel, upload while
switching apps briefly, Keychain persistence across relaunch and IPA re-import, memory < 300 MB over 2 min of live overlay.

---

## 8. Decisions and remaining items

Decided (rev 3):
1. UI: **A (`/mobile` style)**. P0.2 builds the shell from `ios-A-mobile-style.html`. Light theme and the
   Backends/Settings screens are extrapolated from A's palette.
2. Colab notebook for `clswap`: not needed. Colab backend is deployed by launcher/agent scripts from the same
   `master` code (no separate notebook), so P1.3 adds `VISOSWAP_API_KEY` to the Colab launcher env and the Kaggle
   notebook secret instead.
3. Debugging: occasional normal Xcode install (free team, 7-day signing) is the default fallback for device-only
   issues. Revisit if it proves a blocker.
4. Mac preset: manual `<mac>.local` / IP entry (no Bonjour).

Build: sequential phases P0 to P3 by Sonnet agents, backend auth (P1.x) first, each phase consulting the advisor.
No code is written until the user says go.
