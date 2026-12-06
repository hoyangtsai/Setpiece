#!/usr/bin/env bash
# Set the version and sha256 of a Homebrew cask file in place.
#
#   scripts/update-cask.sh path/to/Casks/setpiece.rb 1.2 <sha256 of Setpiece-1.2.zip>
#
# Used by .github/workflows/homebrew-tap.yml; safe to run by hand.
set -euo pipefail

if [ $# -ne 3 ]; then
  echo "usage: $0 <cask.rb> <version> <sha256>" >&2
  exit 2
fi
cask=$1 version=$2 sha=$3

if ! [[ $version =~ ^[0-9]+(\.[0-9]+){1,2}$ ]]; then
  echo "error: version '$version' is not of the form MAJOR.MINOR or MAJOR.MINOR.PATCH" >&2
  exit 1
fi
if ! [[ $sha =~ ^[0-9a-f]{64}$ ]]; then
  echo "error: '$sha' is not a sha256 (64 lowercase hex characters)" >&2
  exit 1
fi
for stanza in version sha256; do
  if [ "$(grep -cE "^  $stanza \"[^\"]*\"$" "$cask")" -ne 1 ]; then
    echo "error: $cask has no single '  $stanza \"…\"' line to update" >&2
    exit 1
  fi
done

sed -i.bak -E \
  -e "s/^  version \"[^\"]*\"$/  version \"$version\"/" \
  -e "s/^  sha256 \"[^\"]*\"$/  sha256 \"$sha\"/" \
  "$cask"
rm -f "$cask.bak"
