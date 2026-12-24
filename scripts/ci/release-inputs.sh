#!/bin/bash
# Prints the release inputs as git pathspecs, one per line. They are the `paths`
# of the push trigger in cd-release.yml, so the list is written only there.
set -euo pipefail

cd "$(dirname "$0")/../.."

awk '
  /^    paths:/ { inside = 1; next }
  inside && /^      - / {
    sub(/^      - */, "")
    gsub(/[\047"]|[[:space:]]+$/, "")
    print ":(glob)" $0
    found = 1
    next
  }
  inside && !/^ *(#|\r?$)/ { exit }
  END { if (!found) { print "No release inputs in cd-release.yml" > "/dev/stderr"; exit 1 } }
' .github/workflows/cd-release.yml
