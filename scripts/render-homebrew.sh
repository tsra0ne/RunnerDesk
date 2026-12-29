#!/bin/bash
set -euo pipefail

if [[ $# -ne 3 || ! "$2" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ || ! -f "$3" ]]; then
  printf 'Usage: %s formula|cask vMAJOR.MINOR.PATCH release-asset\n' "$0" >&2
  exit 2
fi
case "$1" in
  formula) template=runner-desk-formula.rb.in ;;
  cask) template=runner-desk.rb.in ;;
  *) printf 'Choose formula or cask.\n' >&2; exit 2 ;;
esac

script_dir="$(cd "$(dirname "$0")" && pwd)"
checksum="$(shasum -a 256 < "$3" | cut -d ' ' -f 1)"
sed -e "s/@VERSION@/${2#v}/g" -e "s/@SHA256@/$checksum/g" \
  "$script_dir/../packaging/$template"
