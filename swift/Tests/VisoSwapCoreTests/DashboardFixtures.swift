// Captured from the dashboard in fake mode (LAUNCHER_FAKE=1, tools/launchers/webui/run.sh fake). Throwaway data only.
enum DashboardFixtures {
    static let dashboard = #"""
{
 "targets": {
  "kaggle": {
   "target": "kaggle",
   "state": "healthy",
   "state_help": "running and answering",
   "raw_state": "RUNNING",
   "pending": false,
   "summary": "fake kernel: RUNNING",
   "error": "",
   "next": "",
   "url": "https://kaggle.example.org",
   "mobile_url": "https://kaggle.example.org/mobile",
   "healthy": true,
   "busy": false,
   "busy_action": null,
   "age_s": 4.1,
   "health": {
    "status": "ok",
    "concurrency": 3,
    "auth": "required",
    "webui": "off",
    "default_backend": "cuda",
    "version": "fake",
    "ffmpeg": true,
    "ytdlp": true
   },
   "concurrency": 3,
   "auth": "required",
   "webui": "off",
   "gpu": "T4 x2 (requested)",
   "process_mode": null,
   "settings": null,
   "session": null,
   "kernel": "fakeuser/visoswap-studio",
   "uptime_s": 12539,
   "uptime_source": "fake lastRunTime (estimate)",
   "max_minutes": 90,
   "time_left_s": 0,
   "last_options": {},
   "warnings": [
    "The kernel stops itself in about 1 min (max 90 min)."
   ],
   "max_minutes_source": "assumed default 90 min (not launched from here)"
  },
  "colab": {
   "target": "colab",
   "state": "down",
   "state_help": "not running",
   "raw_state": "NO_SESSION",
   "pending": false,
   "summary": "fake session: NO_SESSION",
   "error": "",
   "next": "",
   "url": "https://colab.example.org",
   "mobile_url": "https://colab.example.org/mobile",
   "healthy": false,
   "busy": false,
   "busy_action": null,
   "age_s": 4.1,
   "health": null,
   "concurrency": null,
   "auth": null,
   "gpu": null,
   "process_mode": null,
   "settings": null,
   "session": null,
   "kernel": null,
   "uptime_s": null,
   "uptime_source": null,
   "max_minutes": null,
   "time_left_s": null,
   "last_options": {},
   "warnings": []
  }
 },
 "bridge": {
  "configured": false,
  "targets": [],
  "ok": null,
  "detail": ""
 },
 "now": 1795552182.170368,
 "pending": false,
 "in_docker": false,
 "fake": true,
 "login_methods": {
  "kaggle": [
   {
    "id": "token",
    "label": "Paste API token",
    "available": true,
    "hint": "kaggle.com > Settings > API > Create New Token"
   },
   {
    "id": "json",
    "label": "Upload or paste kaggle.json",
    "available": true,
    "hint": "kaggle.com > Settings > API > Create Legacy API Key (downloads kaggle.json)"
   },
   {
    "id": "cli",
    "label": "Native command",
    "available": true,
    "command": "tools/launchers/kaggle-launch.sh --login"
   }
  ],
  "colab": [
   {
    "id": "relay",
    "label": "Google sign-in (paste the code)",
    "available": true,
    "hint": "",
    "why": ""
   },
   {
    "id": "token-file",
    "label": "Import a token file",
    "available": true,
    "hint": "On a Mac where `colab` is already logged in, run the command below, upload the file here, then delete it. It holds a long-lived credential.",
    "command": "security find-generic-password -s google-colab-cli -a oauth_token -w > colab-token.json"
   },
   {
    "id": "cli",
    "label": "Native command",
    "available": true,
    "command": "tools/launchers/colab-launch.sh --login"
   }
  ],
  "cloudflare": [
   {
    "id": "token",
    "label": "Paste tunnel token",
    "available": true,
    "hint": "Zero Trust > Networks > Tunnels > your tunnel > token (stored mode 600, never shown)"
   },
   {
    "id": "api-token",
    "label": "Cloudflare API token",
    "available": true,
    "hint": "Account: Cloudflare Tunnel Edit, Zone: DNS Edit (used once, not stored)"
   },
   {
    "id": "cli",
    "label": "Native command",
    "available": true,
    "command": "cloudflared tunnel login"
   }
  ]
 }
}
"""#
    static let quotas = #"""
{
 "kaggle": {
  "available": true,
  "pending": true,
  "summary": "GPU 18.92h left of 30.0h",
  "warn": null,
  "warn_text": "",
  "login_required": false,
  "gpu": {
   "used": 11.08,
   "remaining": 18.92,
   "total": 30.0,
   "refresh_at": "2026-11-28T00:00:00+00:00"
  },
  "tpu": {
   "used": 0.0,
   "remaining": 20.0,
   "total": 20.0,
   "refresh_at": "2026-11-28T00:00:00+00:00"
  },
  "unit": "h",
  "percent_left": 63,
  "age_s": 12535.7
 },
 "colab": {
  "available": false,
  "pending": true,
  "summary": "no Colab quota: no Google login stored",
  "warn": null,
  "warn_text": "",
  "login_required": true,
  "age_s": 12559.5
 },
 "pending": true
}
"""#
    static let checks = #"""
{
 "targets": {
  "kaggle": {
   "ok": true,
   "summary": "ready",
   "checks": [
    {
     "id": "kaggle.auth",
     "service": "kaggle login",
     "state": "ok",
     "detail": "credentials valid",
     "fix": "",
     "runnable": false,
     "blocking": true
    },
    {
     "id": "cloudflare",
     "service": "Cloudflare tunnel",
     "state": "missing",
     "detail": "no token stored",
     "fix": "kaggle-launch --setup",
     "runnable": true,
     "blocking": false
    }
   ]
  },
  "colab": {
   "ok": true,
   "summary": "ready",
   "checks": [
    {
     "id": "colab.login",
     "service": "colab login",
     "state": "invalid",
     "detail": "not logged in",
     "fix": "log in",
     "runnable": true,
     "blocking": true
    },
    {
     "id": "cloudflare",
     "service": "Cloudflare tunnel",
     "state": "missing",
     "detail": "no token stored",
     "fix": "colab-launch --setup",
     "runnable": true,
     "blocking": false
    }
   ]
  }
 },
 "login_commands": {
  "kaggle": "tools/launchers/kaggle-launch.sh --login",
  "colab": "tools/launchers/colab-launch.sh --login"
 },
 "in_docker": false,
 "login_methods": {
  "kaggle": [
   {
    "id": "token",
    "label": "Paste API token",
    "available": true,
    "hint": "kaggle.com > Settings > API > Create New Token"
   },
   {
    "id": "json",
    "label": "Upload or paste kaggle.json",
    "available": true,
    "hint": "kaggle.com > Settings > API > Create Legacy API Key (downloads kaggle.json)"
   },
   {
    "id": "cli",
    "label": "Native command",
    "available": true,
    "command": "tools/launchers/kaggle-launch.sh --login"
   }
  ],
  "colab": [
   {
    "id": "relay",
    "label": "Google sign-in (paste the code)",
    "available": true,
    "hint": "",
    "why": ""
   },
   {
    "id": "token-file",
    "label": "Import a token file",
    "available": true,
    "hint": "On a Mac where `colab` is already logged in, run the command below, upload the file here, then delete it. It holds a long-lived credential.",
    "command": "security find-generic-password -s google-colab-cli -a oauth_token -w > colab-token.json"
   },
   {
    "id": "cli",
    "label": "Native command",
    "available": true,
    "command": "tools/launchers/colab-launch.sh --login"
   }
  ],
  "cloudflare": [
   {
    "id": "token",
    "label": "Paste tunnel token",
    "available": true,
    "hint": "Zero Trust > Networks > Tunnels > your tunnel > token (stored mode 600, never shown)"
   },
   {
    "id": "api-token",
    "label": "Cloudflare API token",
    "available": true,
    "hint": "Account: Cloudflare Tunnel Edit, Zone: DNS Edit (used once, not stored)"
   },
   {
    "id": "cli",
    "label": "Native command",
    "available": true,
    "command": "cloudflared tunnel login"
   }
  ]
 },
 "login_ui": {
  "kaggle": true,
  "colab": true
 },
 "login_note": {
  "kaggle": "",
  "colab": ""
 }
}
"""#
    static let logs = #"""
{
 "target": "kaggle",
 "source": "job",
 "ok": true,
 "lines": [
  "---- 2026-11-24 23:00:25 kaggle start ----",
  "FAILED: kaggle login: not logged in  Next: log in",
  "---- 2026-11-24 23:00:33 kaggle login ----",
  "got ***",
  "DONE",
  "---- 2026-11-24 23:00:41 kaggle start ----",
  "== fake step 0 FAKE_TOKEN=***",
  "fake step 1 FAKE_TOKEN=***",
  "fake step 2 FAKE_TOKEN=***",
  "DONE"
 ],
 "age_s": 0
}
"""#
    static let jobFailed = #"""
{
 "id": "c2023e75380f",
 "target": "colab",
 "action": "start",
 "state": "failed",
 "lines": [],
 "next": 0,
 "result": {
  "ok": false,
  "error": "colab login: not logged in",
  "next": "log in",
  "checks": [
   {
    "id": "colab.login",
    "service": "colab login",
    "state": "invalid",
    "detail": "not logged in",
    "fix": "log in",
    "runnable": true,
    "blocking": true
   }
  ]
 },
 "prompt": null
}
"""#
    static let jobWaiting = #"""
{
 "id": "8f54de72d532",
 "target": "colab",
 "action": "login",
 "state": "waiting",
 "lines": [],
 "next": 0,
 "result": null,
 "prompt": {
  "kind": "code",
  "msg": "paste the code",
  "url": "https://accounts.google.com/o/oauth2/auth?client_id=abc&state=s1"
 }
}
"""#
}
