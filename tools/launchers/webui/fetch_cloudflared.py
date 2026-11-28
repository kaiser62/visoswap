"""Build-time helper: download cloudflared for the image arch, with timeouts and retries (slow or flaky links).

cloudflared itself is NOT pinned: the URL follows `releases/latest`. This script only reports that fact so a build log
says what went in; changing it is not in scope here."""
import sys
import urllib.request

PINNED = False   # cloudflared is fetched from releases/latest, so the image carries whatever was newest at build time
print("cloudflared: version not pinned (releases/latest); this is reported, not changed", flush=True)

url = "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-" + sys.argv[1]
for i in range(8):
    try:
        data = urllib.request.urlopen(url, timeout=30).read()
        if len(data) > 10_000_000:
            open("/usr/local/bin/cloudflared", "wb").write(data)
            break
    except Exception as e:
        print("retry", i, e, flush=True)
else:
    sys.exit("cloudflared download failed")
