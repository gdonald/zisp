#!/usr/bin/env bash
#
# Run the whole ansi-test suite against zisp the way the suite's own
# doit.lsp runs it: init.lsp, gclload1.lsp, gclload2.lsp, then every test.
#
#   tests/run-ansi-suite.sh
#   ZISP=/path/to/zisp tests/run-ansi-suite.sh
#   MODE=compile tests/run-ansi-suite.sh     # every test runs as bytecode
#   VERBOSE=1 tests/run-ansi-suite.sh        # show the suite's output
#   LOG=/path/to/run.log tests/run-ansi-suite.sh   # keep the suite's output
#   RESULTS=/path/to/zisp.txt tests/run-ansi-suite.sh
#
# The suite writes a fasl next to each file it compiles, so it runs in a
# copy with no fasls in it, and the checkout is not written to. Any
# failing test fails the run.
#
# RESULTS names a file to write one "NAME pass" or "NAME fail" line per
# test to, the format tests/run-ansi-reference.sh writes for SBCL and
# CLISP.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
ZISP="${ZISP:-$ROOT/zig-out/bin/zisp}"
SUITE="$ROOT/vendor/ansi-test"
DRIVER="$ROOT/tests/lisp/ansi-suite.lisp"
MODE="${MODE:-interpret}"
VERBOSE="${VERBOSE:-0}"
LOG="${LOG:-}"
RESULTS="${RESULTS:-}"

die() { echo "error: $*" >&2; exit 1; }

[[ -d "$SUITE" ]] || die "ansi-test suite not found at $SUITE. Initialize the submodule."
[[ -x "$ZISP"  ]] || die "zisp binary not found at $ZISP. Run 'zig build' first."
ZISP="$(cd "$(dirname "$ZISP")" && pwd)/$(basename "$ZISP")"

COPY="$(mktemp -d)"
trap 'rm -rf "$COPY"' EXIT
rsync -a --exclude '*.zfasl' --exclude '.git' "$SUITE/" "$COPY/"
LOG="${LOG:-$COPY/run.log}"

settings=()
if [[ -n "$RESULTS" ]]; then
  mkdir -p "$(dirname "$RESULTS")"
  RESULTS="$(cd "$(dirname "$RESULTS")" && pwd)/$(basename "$RESULTS")"
  rm -f "$RESULTS"
  settings+=(--eval "(defvar cl-user::*ansi-results-file* \"$RESULTS\")"
             --eval "(defvar cl-user::*ansi-write-results* \"$ROOT/tests/lisp/ansi-write-results.lisp\")")
fi

status=0
(cd "$COPY" && "$ZISP" --batch --eval "(setf ext:*evaluator-mode* :$MODE)" \
  ${settings[@]+"${settings[@]}"} --load "$DRIVER") >"$LOG" 2>&1 || status=$?
output="$(tr -d '\000' <"$LOG")"
[[ "$VERBOSE" == "1" ]] && echo "$output"

if grep -q '^ANSI-LOAD-ERROR' <<<"$output"; then
  grep '^ANSI-LOAD-ERROR' <<<"$output"
  die "the suite did not load"
fi

tally="$(grep -E '^ANSI-SUITE [0-9]+ [0-9]+ [0-9]+$' <<<"$output" | tail -n1 || true)"
if [[ -z "$tally" ]]; then
  echo "$output" | tail -n 20
  die "the suite stopped before it reported (exit $status)"
fi
read -r _ registered passed failed <<<"$tally"
ran=$((passed + failed))
awk '/^Test .* failed$/ { report = 40 }
     report > 0 { print; report-- }' <<<"$output"
awk '/failures? with .* unexpected/ { show = 1 }
     show && !/^ANSI-SUITE/ { print }' <<<"$output"
pct=$(awk -v p="$passed" -v t="$ran" 'BEGIN{ if (t > 0) printf "%.1f", 100*p/t; else print "0.0" }')
echo "ansi-test ($MODE): $passed / $ran ($pct%) tests passed, $((registered - ran)) of $registered switched off by a note"
if [[ -n "$RESULTS" ]]; then
  lines="$(wc -l <"$RESULTS" | tr -d ' ')"
  (( lines == ran )) || die "$RESULTS has $lines lines where rt ran $ran tests"
  echo "results in $RESULTS"
fi
exit "$status"
