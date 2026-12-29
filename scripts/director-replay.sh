#!/usr/bin/env bash
# Run both read-only catalog matrices, keeping only anonymized rows.
set -eo pipefail
cd "$(dirname "$0")/.."
: "${LOUPE_REPLAY_CATALOG:?Select a local catalog}"
: "${LOUPE_REPLAY_FOLDERS:?Select comma-separated folder IDs in a fixed order}"
: "${LOUPE_REPLAY_PROFILE:?Select a viewing profile}"
: "${LOUPE_REPLAY_PREFERENCES:?Select the preferences suite containing that profile}"
. scripts/libjxl-env.sh
export LOUPE_SOLO_AUDIT=1
run_matrix() {
    swift test --jobs 4 --no-parallel --triple "$DEPS_TRIPLE" "$@" \
        --filter ContextReplayTests.compositions |
        awk '/^(SOLO|SOLO_MOTION|RUN|WOW|EPISODES|CONTINUITY|CAMERA|RHYTHM|DEPTH|REPEATS|ADJACENT|PHRASE|ATTENTION|VIEW|SHOT|SEARCH|FEATURES|PLAN_TIME) / {print} /✘|error:/ {print > "/dev/stderr"}'
}
export LOUPE_DEPTH_AUDIT=1 LOUPE_TRACE_VIEWS=1
run_matrix
unset LOUPE_DEPTH_AUDIT
run_matrix --skip-build
