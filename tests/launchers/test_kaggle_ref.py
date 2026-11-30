"""VISOSWAP_REF reaches the Kaggle notebook, or the launch stops."""
import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "tools" / "launchers"))
import kaggle_launch as KL  # noqa: E402

NOTEBOOK = ROOT / "visoswap_kaggle.ipynb"


def source(nb):
    return "\n".join("".join(cell["source"]) for cell in nb["cells"])


def inject(ref):
    return KL.inject_notebook(json.loads(NOTEBOOK.read_text()), "", "", ref=ref)


def test_the_requested_ref_is_written_into_the_notebook():
    src = source(inject("integrate/public"))
    assert "VISOSWAP_REF = 'integrate/public'" in src
    assert "VISOSWAP_REF = 'master'" not in src


def test_no_ref_keeps_master():
    assert "VISOSWAP_REF = 'master'" in source(inject(None))


def test_the_clone_cell_checks_out_the_ref_and_never_pulls_master():
    src = source(json.loads(NOTEBOOK.read_text()))
    assert "'fetch', '--depth', '1', 'origin', VISOSWAP_REF" in src
    assert "git pull origin master" not in src


@pytest.mark.parametrize("bad", ["--upload-pack=x", "a b", "a;b", "a'b"])
def test_a_ref_that_is_not_a_name_is_refused(bad):
    with pytest.raises(KL.LaunchError):
        inject(bad)


def test_a_notebook_without_the_ref_line_is_refused():
    with pytest.raises(KL.LaunchError):
        KL.inject_notebook({"cells": [{"source": ["x = 1"]}]}, "", "", ref="integrate/public")


def test_build_bundle_takes_the_ref_from_kaggle_env(monkeypatch):
    seen = {}
    monkeypatch.setattr(KL, "inject_notebook", lambda *a, **k: seen.update(ref=a[9] if len(a) > 9 else k.get("ref")) or {"cells": []})
    args = type("A", (), {"concurrency": None, "profile": False, "max_minutes": None, "extra_models": None})()
    bundle = KL.build_bundle({"VISOSWAP_REF": " integrate/public "}, "user/kernel", None, args)
    try:
        assert seen["ref"] == "integrate/public"
    finally:
        import shutil
        shutil.rmtree(bundle)
