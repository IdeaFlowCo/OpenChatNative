#!/bin/sh
# Prints xcodebuild settings that stamp the iPhone and Watch apps with one shared build time.
set -eu
cd "$(dirname "$0")/.."
revision=$(git rev-parse --short=12 HEAD)
[ -z "$(git status --porcelain)" ] || revision="$revision-dirty"
now=$(date -u +%s)
printf 'CURRENT_PROJECT_VERSION=%s OC_BUILD_TIME_UTC=%s OC_SOURCE_REVISION=%s OC_CHANNEL=%s\n' \
  "$(date -u -r "$now" +%y%m%d%H%M)" "$(date -u -r "$now" +%Y-%m-%dT%H:%M:%SZ)" "$revision" "${OC_CHANNEL:-simulator}"
