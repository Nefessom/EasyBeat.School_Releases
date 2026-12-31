#!/bin/bash
# Our own source of Flatpak updates: an OSTree repository whose files are the assets of three GitHub pre-releases (never
# "Latest"; one holds 1000 files at most): `flatpak-source` — the lists, `flatpak-objects-0` and `-1` — the pieces, by the first digit. Programs know it as https://easybeat.school/flatpak/…; the site only redirects there
# (EasyBeat.web, vercel.json), so the place can change without touching installed programs. Not GitHub Pages: app.asar packed is
# 151 MB, Pages takes 100. From here `flatpak update`, the app stores and the program's own «Обновить» take the new version.
#
#   make-source.sh SITE OUT BUILT…
#     SITE   new folder; in it a folder for each of the three, with the files as they are uploaded
#     OUT    where the .flatpak files for the release go
#     BUILT  repositories made by flatpak-builder --repo=…, one per processor
#   VERSION      the version being released
#   GPG_KEY      fingerprint of the signing key in the current GNUPGHOME. ALWAYS the same key: programs already installed trust only it.
#   SOURCE_URL   for tests only
#
# Address in the program -> file here:  repo/objects/ab/cdef.filez -> flatpak-objects-1/ab-cdef.filez,  repo/summaries/x.gz, repo/x, x -> flatpak-source/x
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
S=$SITE/flatpak-source; mkdir "$S" "$SITE"/flatpak-objects-{0,1}
ostree init --mode=archive --repo="$R"
gpg --export "$GPG_KEY" > "$S/easybeat-school.gpg"; [ -s "$S/easybeat-school.gpg" ]

for built in "$@"; do
  for ref in $(ostree refs --repo="$built" --list | grep "^app/$APP/"); do
    flatpak build-commit-from --no-update-summary --src-repo="$built" --src-ref="$ref" --gpg-sign="$GPG_KEY" --subject="EasyBeat.School $VERSION" --timestamp=NOW "$R" "$ref"
  done
done
flatpak build-update-repo --title="EasyBeat.School" --homepage=https://easybeat.school --default-branch=master --gpg-sign="$GPG_KEY" "$R"

for a in x86_64:x86_64 aarch64:arm64; do
  ostree rev-parse --repo="$R" "app/$APP/${a%:*}/master" >/dev/null 2>&1 || { [ -n "${ONE_ARCH:-}" ] && continue; echo "no ${a%:*}"; exit 1; }
  # A program installed from this file knows the source, so it updates by itself from then on.
  flatpak build-bundle --arch="${a%:*}" --repo-url="$URL" --runtime-repo="$FLATHUB" --gpg-keys="$S/easybeat-school.gpg" "$R" "$OUT/EasyBeat.School-$VERSION-linux-${a#*:}.flatpak" "$APP" master
done

cat > "$S/easybeat-school.flatpakref" <<REF
[Flatpak Ref]
Title=EasyBeat.School
Name=$APP
Branch=master
Url=$URL
SuggestRemoteName=easybeat-school
Homepage=https://easybeat.school
IsRuntime=false
RuntimeRepo=$FLATHUB
GPGKey=$(base64 -w0 "$S/easybeat-school.gpg")
REF
echo "$VERSION" > "$S/version.txt"

cat > "$S/easybeat-school.flatpakrepo" <<REPO
[Flatpak Repo]
Title=EasyBeat.School
Url=$URL
Homepage=https://easybeat.school
DefaultBranch=master
GPGKey=$(base64 -w0 "$S/easybeat-school.gpg")
REPO
(cd "$R" && find objects -type f) | while read -r f; do
  n=${f#objects/}; case $n in [0-7]*) to=0 ;; *) to=1 ;; esac
  cp "$R/$f" "$SITE/flatpak-objects-$to/${n/\//-}"
done
cp "$R"/summaries/* "$R"/{config,summary,summary.sig,summary.idx,summary.idx.sig} "$S/"
echo "the source: $(du -sm "$SITE" | cut -f1) MB"
for d in "$SITE"/*; do n=$(find "$d" -type f | wc -l); echo "  $(basename "$d"): $n files"; [ "$n" -lt 800 ] || { echo "too many: a GitHub release holds 1000, and an update needs room"; exit 1; }; done
rm -rf "$(dirname "$R")"
