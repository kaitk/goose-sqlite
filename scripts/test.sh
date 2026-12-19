#!/bin/sh
# Runs every test this repository has, and fails on the first step that fails:
# the typecheck of the package's modules and of each root file under test/, then the
# tests under test/<area>/ (test/run_tests.py, which reports all of its
# failures).
#
# GOOSE or GOOSE_COMMIT names the compiler (default: the pinned release,
# scripts/goose.sh), and CC the C compiler for goose build (default: the one
# goose build finds).
set -eu

root=$(cd "$(dirname "$0")/.." && pwd)
. "$root/scripts/goose.sh"
goose=$GOOSE

step() {
    echo
    echo "== $*"
}

step "goose format --check"
# Not build/: the Goose release fetched there carries files of its own.
"$goose" format --check "$root"/*.goose "$root/test"

for f in "$root"/*.goose "$root"/test/*.goose; do
    step "check ${f#"$root"/}"
    "$goose" check "$f"
done

step "test/run_tests.py"
python3 "$root/test/run_tests.py"
