#!/usr/bin/env bash
#
# Check tests/compare-ansi.sh against the results files in
# tests/compare-ansi/, edited in a temporary copy for each case.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
COMPARE="$ROOT/tests/compare-ansi.sh"
FIXTURES="$ROOT/tests/compare-ansi"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

failures=0

fresh_copy() {
  rm -rf "$WORK/case"
  mkdir "$WORK/case"
  cp "$FIXTURES"/*.txt "$WORK/case/"
}

set_result() {
  local file="$1" name="$2" result="$3"
  sed -i.bak "s/^$name .*/$name $result/" "$WORK/case/$file"
  rm -f "$WORK/case/$file.bak"
}

# Runs the comparison and checks its exit status and full output.
expect() {
  local description="$1" want_status="$2" want_output="$3"
  local output status=0
  output="$("$COMPARE" "$WORK/case/zisp.txt" "$WORK/case/sbcl.txt" "$WORK/case/clisp.txt")" || status=$?
  if [[ "$status" != "$want_status" || "$output" != "$want_output" ]]; then
    echo "FAIL: $description"
    echo "  wanted status $want_status and output:"
    printf '%s\n' "$want_output" | sed 's/^/    /'
    echo "  got status $status and output:"
    printf '%s\n' "$output" | sed 's/^/    /'
    failures=$((failures + 1))
  else
    echo "ok: $description"
  fi
}

fresh_copy
expect "identical results print nothing and pass" 0 ""

fresh_copy
set_result sbcl.txt CAR.2 fail
expect "a test flipped in one reference is named" 0 \
  "CAR.2 zisp=pass sbcl=fail clisp=pass"

fresh_copy
set_result zisp.txt FORMAT.1 fail
expect "a test zisp fails and every reference passes fails the comparison" 1 \
  "FORMAT.1 zisp=fail sbcl=pass clisp=pass
1 tests fail in zisp that every reference passes"

fresh_copy
set_result zisp.txt FORMAT.1 fail
set_result clisp.txt FORMAT.1 fail
expect "a test one reference also fails is named without failing the comparison" 0 \
  "FORMAT.1 zisp=fail sbcl=pass clisp=fail"

fresh_copy
sed -i.bak '/^CAR.1 /d' "$WORK/case/clisp.txt"
expect "a test a reference did not run is named with a dash" 0 \
  "CAR.1 zisp=pass sbcl=pass clisp=-"

(( failures == 0 )) || { echo "$failures cases failed"; exit 1; }
echo "all cases passed"
