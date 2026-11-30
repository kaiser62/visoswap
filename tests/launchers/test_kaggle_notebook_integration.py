"""The shipped notebook must take every launcher knob and keep the restorer's CUDA fix.

Two branches once changed the notebook separately: one added the EXTRA_MODELS line,
the other the cuDNN rewrite. A server running the launcher from one and the notebook
from the other refused every Kaggle launch that asked for extra models.
"""

import json
from pathlib import Path

import kaggle_launch as KL

NOTEBOOK = Path(__file__).resolve().parents[2] / "visoswap_kaggle.ipynb"


def _source(nb):
    return "\n".join("".join(c["source"]) for c in nb["cells"])


def test_real_notebook_accepts_extra_models_and_api_only():
    nb = KL.inject_notebook(json.loads(NOTEBOOK.read_text()), "", "",
                            extra_models="GFPGANv1.4,FaceLandmark5", webui=False)
    src = _source(nb)
    assert "EXTRA_MODELS = 'GFPGANv1.4,FaceLandmark5'" in src
    assert "WEBUI_ENABLED = '0'" in src


def test_real_notebook_rewrites_cudnn_cu13_last():
    src = _source(json.loads(NOTEBOOK.read_text()))
    ort = src.index("onnxruntime-gpu>=1.27")
    assert src.index("--force-reinstall --no-deps nvidia-cudnn-cu13") > ort
