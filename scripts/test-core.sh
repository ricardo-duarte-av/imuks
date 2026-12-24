#!/bin/sh
# Runs the core package's tests on Linux, in Docker. The app itself only builds in CI (it needs macOS).
# Extra arguments go to `swift test`, e.g. --filter FrameDecoderTests
set -eu
cd "$(dirname "$0")/.."
if [ -n "${IMUKS_STREAM_FILE:-}" ]; then
    capture=$(realpath "$IMUKS_STREAM_FILE")
fi
exec docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
    ${capture:+-v "$capture:/capture.jsonl:ro" -e IMUKS_STREAM_FILE=/capture.jsonl} \
    -v "$PWD:/src" -w /src/Packages/ImuksCore \
    swift:6.3.3-noble swift test --scratch-path .build-linux "$@"
