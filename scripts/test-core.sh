#!/bin/sh
# Runs the core package's tests on Linux, in Docker. The app itself only builds in CI (it needs macOS).
# Extra arguments go to `swift test`, e.g. --filter FrameDecoderTests
set -eu
cd "$(dirname "$0")/.."
if [ -n "${IMUKS_STREAM_FILE:-}" ]; then
    capture=$(realpath "$IMUKS_STREAM_FILE")
fi
docker build -q -t imuks-core - < scripts/core.Dockerfile > /dev/null
exec docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp \
    ${capture:+-v "$capture:/capture.jsonl:ro" -e IMUKS_STREAM_FILE=/capture.jsonl} \
    -v "$PWD:/src" -w /src/Packages/ImuksCore \
    imuks-core swift test --scratch-path .build-linux "$@"
