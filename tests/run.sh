#!/usr/bin/env bash
# Runs every tests/test_*.sh; no Docker daemon needed.
set -uo pipefail
rc=0
for t in "$(dirname "$0")"/test_*.sh; do bash "$t" || rc=1; done
exit $rc
