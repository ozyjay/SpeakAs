#!/usr/bin/env bash
set -euo pipefail

project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"
export SPEAKAS_TEST_MODEL=1
exec swift test --filter TypedRevisionIntegrationTests
