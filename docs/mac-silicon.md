# Apple Silicon (macOS arm64)

## Backend
```
python3.11 -m venv .venv && .venv/bin/pip install -r requirements-engine-mac.txt -r requirements-backend.txt
.venv/bin/python tools/convert_models_mac.py        # fp32 Inswapper twin (~12x faster on CoreML)
cp .env.mac.example .env
.venv/bin/python -m backend.main                    # port 8000
```
- Provider `CoreML` = ONNX Runtime CoreMLExecutionProvider. Torch stays on CPU (ORT IO binding needs host pointers). Stored `CUDA`/`TensorRT` settings map to CoreML on darwin.
- `RetinaFace` runs CPU-only: CoreML rejects its 512 input (static output shape check).
- Converted models live in `model_assets_mac/` (gitignored); hashed originals untouched.
- Measured (M-series, 768x432 clip): ~0.4 s/frame end to end, `GENERATION_CONCURRENCY=1`.
- Beware a stray `DATA_DIR` env var: pydantic reads it as the data dir.
- Test suite: same 51 failures as master on this machine (probe stderr noise, Windows paths); none new.

## Swift client (`swift/`)
SwiftPM: `VisoSwapCore` (Foundation-only API client, models, frame index, WebSocket; iOS-reusable), `VisoSwapMac` (SwiftUI app), `visoswap-smoke` (`--selftest` offline, or live against a backend).
```
cd swift && swift run VisoSwapMac            # VISOSWAP_URL overrides server
swift run visoswap-smoke --selftest
swift run visoswap-smoke http://127.0.0.1:8000
```
No Xcode here, so XCTest/Swift Testing and iOS builds are unavailable; iOS target is unbuilt.
