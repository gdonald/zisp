#!/usr/bin/env bash
#
# Run the whole ansi-test suite under SBCL or CLISP the way the suite's
# doit.lsp runs it, with every note switched on, and write one
# "NAME pass" or "NAME fail" line per test.
#
#   tests/run-ansi-reference.sh sbcl
#   tests/run-ansi-reference.sh clisp
#   RESULTS=/path/to/sbcl.txt tests/run-ansi-reference.sh sbcl
#   LOG=/path/to/run.log tests/run-ansi-reference.sh sbcl   # keep the suite's output
#
# The results go to zig-out/ansi-results/<lisp>.txt by default. The suite
# writes a fasl next to each file it compiles, so it runs in a copy with
# no fasls in it. The run fails when the results file and rt's own count
# of the tests it ran disagree.


set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUITE="$ROOT/vendor/ansi-test"
DRIVER="$ROOT/tests/lisp/ansi-reference.lisp"
WRITER="$ROOT/tests/lisp/ansi-write-results.lisp"

die() { echo "error: $*" >&2; exit 1; }

LISP="${1:-}"
case "$LISP" in
  sbcl|clisp) ;;
  *) die "usage: tests/run-ansi-reference.sh sbcl|clisp" ;;
esac
command -v "$LISP" >/dev/null || die "$LISP is not on the PATH"
[[ -d "$SUITE" ]] || die "ansi-test suite not found at $SUITE. Initialize the submodule."

RESULTS="${RESULTS:-$ROOT/zig-out/ansi-results/$LISP.txt}"
mkdir -p "$(dirname "$RESULTS")"
RESULTS="$(cd "$(dirname "$RESULTS")" && pwd)/$(basename "$RESULTS")"
rm -f "$RESULTS"

COPY="$(mktemp -d)"
trap 'rm -rf "$COPY"' EXIT
rsync -a --exclude '*.zfasl' --exclude '.git' "$SUITE/" "$COPY/"
LOG="${LOG:-$COPY/run.log}"

settings="(progn (defvar cl-user::*ansi-results-file* \"$RESULTS\") (defvar cl-user::*ansi-write-results* \"$WRITER\"))"

status=0
case "$LISP" in
  sbcl)
    # The debugger stays on, since invoke-debugger.1 binds its hook. With
    # stdin closed, an error that reaches it ends the run.
    (cd "$COPY" && sbcl --dynamic-space-size 4096 --noinform --no-sysinit --no-userinit \
      --eval "$settings" --load "$DRIVER" --eval "(sb-ext:exit)") \
      >"$LOG" 2>&1 </dev/null || status=$?
    ;;
  clisp)
    (cd "$COPY" && clisp -ansi -q -norc -x "$settings" -x "(load \"$DRIVER\")") \
      >"$LOG" 2>&1 </dev/null || status=$?
    ;;
esac

summary="$(grep -aE 'failures? with .* out of [0-9]+ tests?\.' "$LOG" | tail -n1 || true)"
if [[ -z "$summary" || ! -f "$RESULTS" ]]; then
  tail -n 20 "$LOG"
  die "$LISP stopped before it reported (exit $status)"
fi
ran="$(sed -E 's/.* out of ([0-9]+) tests?\..*/\1/' <<<"$summary")"

lines="$(wc -l <"$RESULTS" | tr -d ' ')"
passed="$(grep -c ' pass$' "$RESULTS" || true)"
failed="$(grep -c ' fail$' "$RESULTS" || true)"
echo "ansi-test ($LISP): $passed passed, $failed failed, results in $RESULTS"
(( lines == ran )) || die "$RESULTS has $lines lines where rt ran $ran tests"
