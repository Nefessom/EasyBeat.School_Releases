#!/bin/bash
# The whole way on a real Linux: a program installed from our source updates itself through Flatpak's service, the way the
# «Обновить» button does it, and the new version is the one that starts. In a session of its own, for this user, no window.
#   test-update.sh BUILT [PORTAL]
#     BUILT   repository made by flatpak-builder for this processor;  PORTAL  electron/flatpakPortal.cjs, when not the built program's own (from 0.8.6)
# Needs: flatpak, ostree, gpg, python3, dbus, xdg-permission-store (package xdg-desktop-portal), the runtime from Flathub for this user.
set -euo pipefail
[ -n "${IN_BUS:-}" ] || exec env IN_BUS=1 dbus-run-session -- "$0" "$(realpath "$1")" ${2:+"$(realpath "$2")"}
BUILT=$1; PORTAL=${2:-}; HERE=$(cd "$(dirname "$0")" && pwd); APP=school.easybeat.App; REF=app/$APP/$(flatpak --default-arch)/master
T=$(mktemp -d); export GNUPGHOME=$T/gpg; mkdir -m700 "$GNUPGHOME"
gpg --batch --quiet --passphrase '' --quick-gen-key 'EasyBeat test' ed25519 sign never
export GPG_KEY VERSION SOURCE_URL=http://127.0.0.1:8765 ONE_ARCH=1
GPG_KEY=$(gpg --list-keys --with-colons | awk -F: '/^fpr/{print $10; exit}')
VERSION=$(grep -o '<release version="[^"]*"' "$HERE/$APP.metainfo.xml" | head -1 | cut -d'"' -f2)
cat > "$T/web.py" <<'PY'
# The site and GitHub in one: the same redirects as in EasyBeat.web/vercel.json, and the flat files behind them.
import http.server, os, re, sys
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        p = self.path
        if p.startswith('/files/'):
            f = os.path.join(sys.argv[1], 'site', os.path.basename(p))
            if not os.path.isfile(f): self.send_error(404); return
            self.send_response(200); self.send_header('Content-Length', str(os.path.getsize(f))); self.end_headers()
            with open(f, 'rb') as d:
                while b := d.read(1 << 20): self.wfile.write(b)
            return
        m = re.fullmatch(r'/repo/objects/([0-9a-f]{2})/([0-9a-f]+\.[a-z0-9]+)', p) or re.fullmatch(r'/repo/summaries/([^/]+)()', p) or re.fullmatch(r'/(?:repo/)?([^/]+)()', p)
        if not m: self.send_error(404); return
        self.send_response(307); self.send_header('Location', '/files/' + '-'.join(x for x in m.groups() if x)); self.send_header('Content-Length', '0'); self.end_headers()
    do_HEAD = do_GET
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(('127.0.0.1', 8765), H).serve_forever()
PY
python3 "$T/web.py" "$T" & web=$!
trap 'kill $web 2>/dev/null || true; flatpak uninstall --user -y $APP >/dev/null 2>&1 || true; rm -rf "$T"' EXIT
commit() { flatpak info --user --show-commit "$APP"; }
source_commit() { flatpak remote-info --user --show-commit "$(flatpak info --user --show-origin "$APP")" "$REF"; }

"$HERE/make-source.sh" "$T/site" "$T/out" "$BUILT"
echo '--- 1. installed from the file of the release'
flatpak install --user -y "$T"/out/*.flatpak; first=$(commit); [ "$first" = "$(source_commit)" ]

echo '--- 2. a new version comes out'
ostree checkout --repo="$BUILT" --user-mode "$REF" "$T/new"; echo new > "$T/new/files/eb-new-version"
flatpak build-export --update-appstream "$T/built2" "$T/new" master
rm -rf "$T/site"; "$HERE/make-source.sh" "$T/site" "$T/out" "$T/built2"; second=$(source_commit); [ "$first" != "$second" ]

echo '--- 3. the program updates itself and starts the new version'
flatpak permission-set flatpak updates "$APP" yes   # what the person answers in the system's question
mkdir "$T/x"; its=/app/easybeat/resources/app.asar/electron/flatpakPortal.cjs
if [ -n "$PORTAL" ]; then cp "$PORTAL" "$T/x/portal.cjs"; its=$T/x/portal.cjs; fi
cat > "$T/x/go.cjs" <<JS
const p = require('$its'); const seen = [];
p.updateSelf({ onProgress: (x) => seen.push(x) }).then((ok) => { console.log('updated', ok, 'progress', seen.length); process.exit(ok ? 0 : 1); }, (e) => { console.log('ERROR', e.message); process.exit(1); });
JS
inside() { flatpak run --user --filesystem="$T/x" --env=ELECTRON_RUN_AS_NODE=1 --command=/app/easybeat/easybeat-school.bin "$APP" "$@"; }
inside "$T/x/go.cjs"; [ "$(commit)" = "$second" ]
if inside "$T/x/go.cjs"; then echo 'nothing newer must be "false"'; exit 1; fi
flatpak run --user --command=test "$APP" -e /app/eb-new-version

echo '--- 4. the command from the window, over a program installed without a source'
flatpak uninstall --user -y "$APP"; flatpak build-bundle "$BUILT" "$T/old.flatpak" "$APP" master; flatpak install --user -y "$T/old.flatpak"
flatpak install -y --reinstall --user --from "$SOURCE_URL/easybeat-school.flatpakref"; [ "$(commit)" = "$second" ]
echo 'ALL PASS'
