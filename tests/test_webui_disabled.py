"""API-only mode: VISOSWAP_WEBUI=off serves the API and nothing else.

The point of the mode is a smaller surface: no page, no mobile page, no docs, no
`/url=` shortcut, and an API that needs the key. These tests pin each surface,
plus the boot refusal that stops a keyless, UI-less backend from existing.

Two answers are deliberate and worth knowing before changing anything here:
`/docs` is 401 without the key (AuthMiddleware runs before routing) and 404 with
it (the routes are unregistered), and `/` is 404 while `/api/health` is 200
without the key — health is the one open endpoint, and it is how the dashboard,
the iOS probe and both launchers learn the mode.
"""
import pytest
from fastapi.testclient import TestClient

from backend.config import Settings, get_settings
from backend.main import create_app
from backend.models.database import db

KEY = "test-key-123456"
H = "X-VisoSwap-Key"


def _app(monkeypatch, tmp_path, webui):
    monkeypatch.setenv("MODELS_VERIFY_MODE", "fast")
    monkeypatch.setenv("DATABASE_URL", "sqlite:///{}".format(tmp_path / "app.db"))
    monkeypatch.setenv("DATA_DIR", str(tmp_path))
    monkeypatch.setenv("OUTPUT_DIR", str(tmp_path / "output"))
    monkeypatch.setenv("VISOSWAP_API_KEY", KEY)
    if webui is None:
        monkeypatch.delenv("VISOSWAP_WEBUI", raising=False)
    else:
        monkeypatch.setenv("VISOSWAP_WEBUI", webui)
    get_settings.cache_clear()
    db._conn = None
    return create_app()


@pytest.fixture()
def off(monkeypatch, tmp_path):
    """An API-only app with a key, isolated from the real data dir."""
    app = _app(monkeypatch, tmp_path, "off")
    with TestClient(app) as c:
        yield c
    get_settings.cache_clear()


@pytest.fixture()
def on(monkeypatch, tmp_path):
    """The default app (web UI on) with the same key, for contrast."""
    app = _app(monkeypatch, tmp_path, None)
    with TestClient(app) as c:
        yield c
    get_settings.cache_clear()


# --- health -----------------------------------------------------------------


def test_health_reports_the_mode_and_stays_open(off):
    r = off.get("/api/health")
    assert r.status_code == 200
    body = r.json()
    assert body["webui"] == "off"
    assert body["auth"] == "required"


def test_default_mode_reports_the_ui_on(on):
    body = on.get("/api/health").json()
    assert body["webui"] == "on"
    assert body["auth"] == "required"


def test_the_ui_routes_still_exist_when_the_mode_is_on(on):
    assert on.get("/mobile").status_code == 200
    assert on.get("/docs").status_code in (200, 401)


# --- the browser surface is gone --------------------------------------------


@pytest.mark.parametrize("path", ["/", "/mobile", "/mobile/", "/mobile/anything"])
def test_browser_surface_is_gone(off, path):
    r = off.get(path)
    assert r.status_code == 404
    assert r.json()["detail"] == "web UI disabled"


@pytest.mark.parametrize("path", ["/docs", "/redoc", "/openapi.json"])
def test_docs_are_unregistered_for_a_keyed_caller(off, path):
    # Without the key the middleware answers first; with it, routing does.
    assert off.get(path).status_code == 401
    assert off.get(path, headers={H: KEY}).status_code == 404


def test_url_shortcut_does_not_create_a_project(off):
    r = off.get("/url=https://example.com/a.mp4", headers={H: KEY})
    assert r.status_code == 404
    assert r.json()["detail"] == "web UI disabled"
    assert off.get("/api/projects", headers={H: KEY}).json() == []


def test_the_page_route_does_not_create_a_project_either(off):
    r = off.get("/?url=https%3A%2F%2Fexample.com%2Fa.mp4", headers={H: KEY})
    assert r.status_code == 404
    assert off.get("/api/projects", headers={H: KEY}).json() == []


# --- the API is the only thing left ----------------------------------------


def test_api_needs_the_key(off):
    assert off.get("/api/projects").status_code == 401
    assert off.get("/api/projects", headers={H: KEY}).status_code == 200


def test_session_endpoint_still_trades_the_key_for_a_cookie(off):
    # Media loads (AVPlayer, <img>) authenticate with this cookie, so a
    # UI-less backend still has to hand it out: it is not a page.
    r = off.post("/api/auth/session", json={"key": KEY})
    assert r.status_code == 200
    assert r.cookies.get("visoswap_key") == KEY


def test_a_wrong_key_is_still_refused(off):
    assert off.get("/api/projects", headers={H: "not-the-key"}).status_code == 401


# --- the boot interlock -----------------------------------------------------


def test_keyless_api_only_boot_is_refused(monkeypatch):
    monkeypatch.setenv("VISOSWAP_WEBUI", "off")
    monkeypatch.setenv("VISOSWAP_API_KEY", "")
    with pytest.raises(Exception) as e:
        Settings()
    message = str(e.value)
    assert "VISOSWAP_WEBUI" in message and "VISOSWAP_API_KEY" in message


def test_keyless_ui_on_still_boots(monkeypatch):
    # The default stays keyless-friendly; only API-only mode demands a key.
    monkeypatch.setenv("VISOSWAP_WEBUI", "on")
    monkeypatch.setenv("VISOSWAP_API_KEY", "")
    assert Settings().webui_enabled is True


@pytest.mark.parametrize("text,want", [("off", False), ("on", True), ("0", False),
                                       ("1", True), ("false", False), ("true", True)])
def test_mode_accepts_the_usual_boolean_spellings(text, want):
    s = Settings(VISOSWAP_WEBUI=text, VISOSWAP_API_KEY="k")
    assert s.webui_enabled is want
