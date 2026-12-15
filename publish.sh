#!/bin/bash
# One command after committing app changes: ./publish.sh 0.1.1
set -euo pipefail
cd "$(dirname "$0")"
version="${1:?Usage: ./publish.sh VERSION}"
if [ -n "$(git status --porcelain)" ]; then
  echo 'Commit your app changes before publishing.' >&2; exit 1
fi
if git rev-parse "v$version" >/dev/null 2>&1; then
  echo "Tag v$version already exists; do not overwrite published versions." >&2; exit 1
fi
./release.sh "$version"
git add macos/Info.plist
if ! git diff --cached --quiet; then git commit -m "Release $version"; fi
git tag -a "v$version" -m "Ludicrous PDF $version"
git push origin main "v$version"
release_dir="$PWD/dist/releases/$version"
gh release create "v$version" --repo 3digitdev/ludicrous-pdf --verify-tag --draft \
  --title "Ludicrous PDF $version" --notes-file "$release_dir/RELEASE-NOTES.md" \
  "$release_dir"/*.dmg "$release_dir"/*.zip "$release_dir/INSTALL.md" \
  "$release_dir/SHA256SUMS.txt" "$release_dir/appcast.xml"
gh release edit "v$version" --repo 3digitdev/ludicrous-pdf --draft=false --latest
# Publish the signed feed only after the download is available.
mkdir -p updates
cp "$release_dir/appcast.xml" updates/appcast.xml
git add updates/appcast.xml
git commit -m "Publish update feed for $version"
git push origin main
echo "Published https://github.com/3digitdev/ludicrous-pdf/releases/tag/v$version"
