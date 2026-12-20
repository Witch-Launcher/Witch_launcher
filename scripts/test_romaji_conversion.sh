#!/bin/bash
# Checks the romaji -> kana converter without a device.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "${SCRIPT_DIR}/.." && pwd)"
INPUT_DIR="${ROOT_DIR}/Natives/input"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "${WORK_DIR}"' EXIT

if ! command -v clang >/dev/null 2>&1; then
    echo "clang is required" >&2
    exit 1
fi

clang -fobjc-arc -I"${INPUT_DIR}" -framework Foundation \
    -o "${WORK_DIR}/romaji_converter_test" \
    "${SCRIPT_DIR}/romaji_converter_test.m" "${INPUT_DIR}/RomajiConverter.m"

"${WORK_DIR}/romaji_converter_test"
