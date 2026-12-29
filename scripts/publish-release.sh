#!/bin/bash
set -euo pipefail

tag="${1:-}"
signed_app="${2:-false}"
if [[ ! "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ || ( "$signed_app" != true && "$signed_app" != false ) ]]; then
  printf 'Usage: %s vMAJOR.MINOR.PATCH true|false\n' "$0" >&2
  exit 2
fi

source_asset=RunnerDesk-source.tar.gz
app_asset=RunnerDesk-macos-universal.zip
(cd dist && shasum -a 256 -c "$source_asset.sha256")
if [[ "$signed_app" == true ]]; then
  (cd dist && shasum -a 256 -c "$app_asset.sha256")
fi

state="$(gh release view "$tag" --json isDraft --jq '.isDraft' 2>/dev/null || true)"
if [[ -z "$state" ]]; then
  gh release create "$tag" --verify-tag --draft --title "Runner Desk ${tag#v}" --generate-notes
  state=true
fi

if [[ "$state" == true ]]; then
  gh release upload "$tag" "dist/$source_asset" "dist/$source_asset.sha256" --clobber
  if [[ "$signed_app" == true ]]; then
    gh release upload "$tag" "dist/$app_asset" "dist/$app_asset.sha256" --clobber
  fi
  gh release edit "$tag" --draft=false
elif [[ "$signed_app" == true ]]; then
  if ! gh release view "$tag" --json assets --jq '.assets[].name' | grep -Fxq "$app_asset"; then
    gh release upload "$tag" "dist/$app_asset" "dist/$app_asset.sha256"
  fi
fi

latest="$(gh release view --json tagName --jq '.tagName')"
if [[ "$latest" != "$tag" ]]; then
  printf 'Homebrew follows the latest release, %s.\n' "$latest"
  exit 0
fi

published="$(mktemp -d "${RUNNER_TEMP:-/tmp}/runner-desk-published.XXXXXXXX")"
trap 'rm -rf "$published"' EXIT
gh release download "$tag" --pattern "$source_asset*" --dir "$published"
(cd "$published" && shasum -a 256 -c "$source_asset.sha256")
mkdir -p Formula
scripts/render-homebrew.sh formula "$tag" "$published/$source_asset" > Formula/runner-desk.rb
git add Formula/runner-desk.rb

if [[ "$signed_app" == true ]]; then
  gh release download "$tag" --pattern "$app_asset*" --dir "$published"
  (cd "$published" && shasum -a 256 -c "$app_asset.sha256")
  mkdir -p Casks
  scripts/render-homebrew.sh cask "$tag" "$published/$app_asset" > Casks/runner-desk.rb
  git add Casks/runner-desk.rb
fi

if git diff --cached --quiet; then exit 0; fi
git config user.name 'github-actions[bot]'
git config user.email '41898282+github-actions[bot]@users.noreply.github.com'
git commit -m "Update Runner Desk Homebrew definitions for $tag" \
  -m 'Co-authored-by: Codex <noreply@openai.com>'
git push origin HEAD:main
