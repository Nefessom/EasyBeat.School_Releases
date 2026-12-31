#!/bin/bash
# Our own source of Flatpak updates: an OSTree repository whose files are the assets of one GitHub release, `flatpak-source`
# (a pre-release: never "Latest"). Programs know it as https://easybeat.school/flatpak/…; the site only redirects there
# (EasyBeat.web, vercel.json), so the place can change without touching installed programs. Not GitHub Pages: app.asar packed is
# 151 MB, Pages takes 100. From here `flatpak update`, the app stores and the program's own «Обновить» take the new version.
#
#   make-source.sh SITE OUT BUILT…
#     SITE   new folder: the files of the source, flat, as they are uploaded
#     OUT    where the .flatpak files for the release go
#     BUILT  repositories made by flatpak-builder --repo=…, one per processor
#   VERSION      the version being released
#   GPG_KEY      fingerprint of the signing key in the current GNUPGHOME. ALWAYS the same key: programs already installed trust only it.
#   SOURCE_URL   for tests only
#
# Address in the program -> file here:  repo/objects/ab/cdef.filez -> ab-cdef.filez,  repo/summaries/x.gz -> x.gz,  repo/x -> x,  x -> x
set -euo pipefail
SITE=$1; OUT=$2; shift 2
: "${VERSION:?}" "${GPG_KEY:?}"
APP=school.easybeat.App; HERE=$(cd "$(dirname "$0")" && pwd)
BASE=${SOURCE_URL:-https://easybeat.school/flatpak}; URL=$BASE/repo; R=$(mktemp -d)/repo
FLATHUB=https://dl.flathub.org/repo/flathub.flatpakrepo

grep -q "<release version=\"$VERSION\"" "$HERE/$APP.metainfo.xml" || { echo "metainfo.xml has no <release version=\"$VERSION\">: app stores would show the old number"; exit 1; }
[ "$(grep -o '<release version="[^"]*"' "$HERE/$APP.metainfo.xml" | head -1)" = "<release version=\"$VERSION\"" ] || { echo "$VERSION must be the first <release> in metainfo.xml"; exit 1; }

mkdir -p "$SITE" "$OUT"
[ -z "$(ls -A "$SITE")" ] || { echo "$SITE is not empty"; exit 1; }
ostree init --mode=archive --repo="$R"
gpg --export "$GPG_KEY" > "$SITE/easybeat-school.gpg"; [ -s "$SITE/easybeat-school.gpg" ]

for built in "$@"; do
  for ref in $(ostree refs --repo="$built" --list | grep "^app/$APP/"); do
    flatpak build-commit-from --no-update-summary --src-repo="$built" --src-ref="$ref" --gpg-sign="$GPG_KEY" --subject="EasyBeat.School $VERSION" --timestamp=NOW "$R" "$ref"
  done
done
flatpak build-update-repo --title="EasyBeat.School" --homepage=https://easybeat.school --default-branch=master --gpg-sign="$GPG_KEY" "$R"

for a in x86_64:x86_64 aarch64:arm64; do
  ostree rev-parse --repo="$R" "app/$APP/${a%:*}/master" >/dev/null 2>&1 || { [ -n "${ONE_ARCH:-}" ] && continue; echo "no ${a%:*}"; exit 1; }
  # A program installed from this file knows the source, so it updates by itself from then on.
  flatpak build-bundle --arch="${a%:*}" --repo-url="$URL" --runtime-repo="$FLATHUB" --gpg-keys="$SITE/easybeat-school.gpg" "$R" "$OUT/EasyBeat.School-$VERSION-linux-${a#*:}.flatpak" "$APP" master
done

cat > "$SITE/easybeat-school.flatpakref" <<REF
[Flatpak Ref]
Title=EasyBeat.School
Name=$APP
Branch=master
Url=$URL
SuggestRemoteName=easybeat-school
Homepage=https://easybeat.school
IsRuntime=false
RuntimeRepo=$FLATHUB
GPGKey=$(base64 -w0 "$SITE/easybeat-school.gpg")
REF
echo "$VERSION" > "$SITE/version.txt"

(cd "$R" && find objects -type f) | while read -r f; do n=${f#objects/}; cp "$R/$f" "$SITE/${n/\//-}"; done
cp "$R"/summaries/* "$SITE/"
cp "$R"/{config,summary,summary.sig,summary.idx,summary.idx.sig} "$SITE/"
n=$(find "$SITE" -type f | wc -l); echo "the source: $n files, $(du -sm "$SITE" | cut -f1) MB"
[ "$n" -lt 900 ] || { echo "a GitHub release holds 1000 files"; exit 1; }
rm -rf "$(dirname "$R")"
