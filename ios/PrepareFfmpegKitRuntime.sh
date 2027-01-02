#!/bin/sh
set -eu

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
VERSION="9.1.1-min"
CACHE_DIR="${HOME}/Library/Caches/anymex_extension_bridge/ffmpegkit-${VERSION}"
FRAMEWORKS_DIR="${SCRIPT_DIR}/anymex_extension_bridge/Frameworks"
BASE_URL="https://github.com/sk3llo/ffmpeg_kit_flutter/releases/download/${VERSION}"

mkdir -p "${CACHE_DIR}" "${FRAMEWORKS_DIR}"

fetch_lib() {
  name="$1"
  expected_sha="$2"
  zip_path="${CACHE_DIR}/${name}.xcframework.zip"
  url="${BASE_URL}/${name}.xcframework.zip"

  if [ -d "${FRAMEWORKS_DIR}/${name}.xcframework" ]; then
    return 0
  fi

  if [ -f "${zip_path}" ]; then
    actual="$(/usr/bin/shasum -a 256 "${zip_path}" | /usr/bin/cut -d ' ' -f 1)"
    [ "${actual}" != "${expected_sha}" ] && rm -f "${zip_path}"
  fi

  if [ ! -f "${zip_path}" ]; then
    temporary="${zip_path}.download"
    rm -f "${temporary}"
    /usr/bin/curl --fail --location --retry 3 --output "${temporary}" "${url}"
    actual="$(/usr/bin/shasum -a 256 "${temporary}" | /usr/bin/cut -d ' ' -f 1)"
    if [ "${actual}" != "${expected_sha}" ]; then
      rm -f "${temporary}"
      echo "SHA-256 mismatch for ${url}" >&2
      exit 1
    fi
    mv "${temporary}" "${zip_path}"
  fi

  /usr/bin/unzip -q -o "${zip_path}" -d "${FRAMEWORKS_DIR}"
  test -d "${FRAMEWORKS_DIR}/${name}.xcframework/ios-arm64/${name}.framework"
}

fetch_lib "ffmpegkit" "e19b6f19ea80640f806a889b45a33bea0ca15873fdd83692bb17133f40314a6e"
fetch_lib "libavcodec" "52528e72b3832cf0d7898b9e84a634232997474fd43c8321cbe251101d37fc9a"
fetch_lib "libavdevice" "2cf3605cbd3df8f0121917d201f4c776801856435b44200cbe06c7bb6b537fde"
fetch_lib "libavfilter" "998dfca94cc5235f5442f0f4c4b1b32449886e2da4f0cbf8719bbe6a065c86e6"
fetch_lib "libavformat" "367ef9c02c9e3ee52f686a64a06f62b33592216b5c27c6e35470876225903bab"
fetch_lib "libavutil" "d3472c07ccd698340b823f26504a5cb732915e395e31e83706a87a863b064b48"
libswresample_sha="42c35ac955f20c318e2e935e4d080664e2e74d3ac37394ee741667483f1f4429"
fetch_lib "libswresample" "${libswresample_sha}"
fetch_lib "libswscale" "0cddd9c953b862be740b4c284cabc616999847932a809685b87f875710dc38d7"

echo "Prepared FFmpegKit ${VERSION} XCFrameworks for anymex_extension_bridge"
