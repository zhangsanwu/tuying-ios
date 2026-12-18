#!/bin/bash
# Same distributions as AMap3DMap-NO-IDFA 11.3.300 and AMapFoundation-NO-IDFA 1.9.5.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p Vendor/Downloads
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
fetch() {
  local file="$1" sha="$2" fw="$3"
  local url="https://a.amap.com/lbs/static/zip/$file"
  local archive="Vendor/Downloads/$file"
  if ! echo "$sha  $archive" | shasum -a 256 -c - >/dev/null 2>&1; then
    if [[ "$fw" == MAMapKit ]]; then
      python3 fetch-map.py "$url" "$archive" 45042391
    else
      curl --proto '=https' --proto-redir '=https' --retry 7 --connect-timeout 12 --max-time 90 -fsSL \
        "$url" -o "$archive"
    fi
    if ! echo "$sha  $archive" | shasum -a 256 -c -; then
      rm -f "$archive" "${archive%.zip}".part*
      return 1
    fi
  fi
  ditto -x -k "$archive" "$stage"
  xcrun lipo "$stage/$fw.framework/$fw" -verify_arch arm64
  ditto "$stage/$fw.framework" "Vendor/$fw.framework"
}
fetch AMap_iOS_Foundation_NO_IDFA_Lib_V1.9.5.zip 6800a9d47225e3be49fcc2efec7f343acd529fa10a4a05945d04ca3638dd5835 AMapFoundationKit
fetch AMap_iOS_3DMap_Lib_V11.3.300.zip 680767b0dd7a29d91f46cb87fd2577696f7560426d48e05f70158240a01652c5 MAMapKit
test -f Vendor/MAMapKit.framework/AMap.bundle/bundleVersion.txt
