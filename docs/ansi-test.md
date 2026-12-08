# ansi-test

The [ansi-test](https://gitlab.common-lisp.net/ansi-test/ansi-test) suite is the
compliance gate for zisp. `tests/run-ansi-suite.sh` runs the whole suite the
way the suite's own `doit.lsp` does, and `tests/run-ansi.sh` runs it one
category at a time.

## Running

```sh
zig build ansi-test                           # the whole suite
ZISP=/path/to/zisp tests/run-ansi-suite.sh    # override binary path
MODE=compile tests/run-ansi-suite.sh          # every test runs as bytecode
LOG=run.log tests/run-ansi-suite.sh           # keep what the suite printed
tests/run-ansi.sh                             # every category, one zisp each
tests/run-ansi.sh cons numbers                # only listed categories
VERBOSE=1 tests/run-ansi.sh                   # show every test
```

`zig build ansi-test` builds a ReleaseSafe zisp into `zig-out/suite/`
whatever `-Doptimize` says, then runs `tests/run-ansi-suite.sh` with
`ZISP` set to it. A Debug build records a stack trace on every
allocation, which turns a run of minutes into one of hours.

`tests/run-ansi-suite.sh` copies the suite to a directory with no fasls
in it and loads `tests/lisp/ansi-suite.lisp` there. That loads
`init.lsp`, which loads `gclload1.lsp` and then `gclload2.lsp`, the file
that loads every category's `load.lsp`, and runs every test with
`regression-test:do-tests`. An error while the suite loads ends the run
with the file it came from.

The run exits non-zero when any test fails. The script prints rt's
summary with the name of each failing test and the count passed. Every
note the suite tags tests with is on, so every test runs. GitHub CI runs the suite interpreted and
with `MODE=compile` on every commit.

`tests/run-ansi.sh <category>` runs one category the same way in a zisp
of its own: `gclload1.lsp`, then that category's `load.lsp`, through
`tests/lisp/ansi-category.lisp`. The categories are the 24 that
`gclload2.lsp` loads, in its order.

`zig build -Dansi-tests=true` folds the ansi-test run into the default
build — useful for "run everything before I push" but too slow for
day-to-day iteration.

The slices that need rt and the auxiliary files the suite compiles
before loading have a harness of their own:

```sh
zig build rt-tests -- format                # through the ReleaseSafe build
tests/run-rt-tests.sh format                # pass rate, non-zero below the floor
tests/run-rt-tests.sh typep subtypep        # several slices
tests/run-rt-tests.sh objects               # the CLOS files, in the suite's own order
FLOOR=95 tests/run-rt-tests.sh typep        # raise the floor
MODE=compile tests/run-rt-tests.sh loop     # compile every form before running it
```

`MODE=compile` sets `ext:*evaluator-mode*` to `:compile` before the
framework loads, so every test runs as bytecode.

A slice is a driver at `tests/lisp/ansi-<name>.lisp` naming the files it
wants. `tests/lisp/ansi-rt.lisp` brings the framework up ahead of it,
with the suite's `universe.lsp` and `cl-symbol-names.lsp`, which the
auxiliary files and many tests read. It also loads the suite's
`notes.lsp`.

`subtypep` is also compared with SBCL's, call by call:

```sh
zig build subtypep-sbcl                     # through the ReleaseSafe build
tests/run-subtypep-sbcl-diff.sh             # needs sbcl on the PATH
VERBOSE=1 tests/run-subtypep-sbcl-diff.sh   # list every mismatch
```

SBCL runs the `subtypep` slice with each call it makes recorded
(`tests/lisp/subtypep-sbcl-log.lisp`), and zisp answers the same calls
(`tests/lisp/subtypep-sbcl-diff.lisp`). A call zisp answers `nil nil`
where SBCL is certain fails the run. A call the two answer differently
with certainty is counted and not failed: those come from the element
types each upgrades arrays to, the part types each upgrades complexes
to, and the width of a fixnum.

A self-checking corpus under `tests/lisp/`, one whose every top-level
form evaluates to T, can be run under SBCL too, which shows its expected
values are SBCL's. GitHub CI runs it on the unwind-protect, instance
initialization and loop corpora:

```sh
tests/run-corpus-sbcl.sh tests/lisp/unwind-protect-corpus.lisp \
  tests/lisp/init-protocol.lisp tests/lisp/loop-corpus.lisp
```

## Notes switched off

A test the suite tags with a note runs only while the note is on. zisp
switches a note off only where the standard permits the behavior the
note's tests reject, and lists it here. No note is switched off.

`tests/ansi_notes_test.zig` fails when this list and the notes the
harness files switch off differ.

A `(vector nil)` is a string in zisp, as in CLISP: the STRING entry in
CLHS 16.2 makes a string a specialized vector whose elements are of type
`character` or a subtype of it, and `nil` is a subtype of `character`.
Such a string holds no character, so storing one into it signals a
`type-error`. It is not a `base-string`.

## Comparing with SBCL and CLISP

`tests/run-ansi-reference.sh` runs the whole suite under SBCL or CLISP
with every note switched on and writes one `NAME pass` or `NAME fail`
line per test. With `RESULTS` set, `tests/run-ansi-suite.sh` writes
zisp's results in the same format.
`tests/compare-ansi.sh` prints each test whose result differs, with `-`
for a test an implementation did not run, and exits non-zero when a test
fails in zisp that every reference passes.

```sh
tests/run-ansi-reference.sh sbcl            # zig-out/ansi-results/sbcl.txt
tests/run-ansi-reference.sh clisp           # zig-out/ansi-results/clisp.txt
RESULTS=zig-out/ansi-results/zisp.txt zig build ansi-test
tests/compare-ansi.sh zig-out/ansi-results/zisp.txt \
  zig-out/ansi-results/sbcl.txt zig-out/ansi-results/clisp.txt
tests/run-compare-ansi-test.sh              # cases for compare-ansi.sh
```

GitHub CI runs all of these on every commit.

CLISP cannot read the suite's `init.lsp`, whose CLISP settings name
`cl-test:char-int.2`, a symbol `cl-test` does not export, so
`tests/lisp/ansi-reference.lisp` loads `gclload1.lsp` and
`gclload2.lsp` itself and applies the same settings. CLISP 2.49.92 dies
with a bus error in `broadcast-stream-streams.3` during a whole-suite
run, so that test is removed before a CLISP run.

The tests tagged `:nil-vectors-are-strings`, run under zisp, SBCL 2.6.10
and CLISP 2.49.92 with every note on:

| Test | zisp | SBCL | CLISP |
| ---- | ---- | ---- | ----- |
| `BASE-STRING.5` | pass | pass | pass |
| `BASE-STRING.6` | pass | pass | pass |
| `CONCATENATE.31` | pass | pass | pass |
| `CONCATENATE.32` | pass | pass | pass |
| `COPY-SEQ.19` | pass | pass | pass |
| `EQUAL.13` | pass | fail | pass |
| `EQUAL.14` | pass | fail | pass |
| `INTERN.3` | pass | fail | pass |
| `MAKE-STRING-INPUT-STREAM.10` | pass | fail | pass |
| `MAKE-STRING-OUTPUT-STREAM.11` | pass | pass | pass |
| `MAKE-STRING-OUTPUT-STREAM.12` | pass | fail | pass |
| `MAKE-STRING-OUTPUT-STREAM.4` | pass | pass | pass |
| `MAKE-STRING.10` | pass | pass | pass |
| `MAKE-SYMBOL.11` | pass | fail | pass |
| `NSTRING-CAPITALIZE.12` | pass | fail | pass |
| `NSTRING-DOWNCASE.11` | pass | fail | pass |
| `NSTRING-UPCASE.11` | pass | fail | pass |
| `PARSE-INTEGER.21` | pass | fail | pass |
| `PPRINT-LOGICAL-BLOCK.7` | pass | fail | pass |
| `PRINT.STRING.NIL.1` | pass | fail | pass |
| `PRINT.STRING.NIL.2` | pass | fail | pass |
| `READ-SEQUENCE.NIL-VECTOR.1` | pass | pass | pass |
| `SIMPLE-BASE-STRING.10` | pass | pass | pass |
| `SIMPLE-BASE-STRING.11` | pass | pass | pass |
| `SIMPLE-BASE-STRING.9` | pass | pass | pass |
| `SIMPLE-STRING-IS-NOT-SIMPLE-1D-ARRAY-OF-CHARACTER.1` | pass | pass | pass |
| `SIMPLE-STRING-IS-NOT-SIMPLE-1D-ARRAY-OF-CHARACTER.3` | pass | pass | pass |
| `SIMPLE-STRING-IS-NOT-SIMPLE-1D-ARRAY-OF-CHARACTER.5` | pass | pass | pass |
| `SIMPLE-STRING-P.8` | pass | fail | pass |
| `SIMPLE-STRING-P.9` | pass | fail | pass |
| `SIMPLE-STRING.10` | pass | pass | pass |
| `SIMPLE-STRING.11` | pass | fail | pass |
| `SIMPLE-STRING.12` | pass | fail | pass |
| `SIMPLE-STRING.13` | pass | fail | pass |
| `SIMPLE-STRING.8` | pass | pass | pass |
| `SIMPLE-STRING.9` | pass | pass | pass |
| `STRING-CAPITALIZE.11` | pass | fail | pass |
| `STRING-DOWNCASE.11` | pass | fail | pass |
| `STRING-EQUAL.NIL-ARRAY.1` | pass | fail | pass |
| `STRING-GREATERP.NIL-ARRAY.1` | pass | fail | pass |
| `STRING-IS-NOT-VECTOR-OF-CHARACTER.1` | pass | pass | pass |
| `STRING-IS-NOT-VECTOR-OF-CHARACTER.3` | pass | pass | pass |
| `STRING-IS-NOT-VECTOR-OF-CHARACTER.5` | pass | pass | pass |
| `STRING-LEFT-TRIM.20` | pass | fail | pass |
| `STRING-LEFT-TRIM.21` | pass | pass | pass |
| `STRING-LESSP.NIL-ARRAY.1` | pass | fail | pass |
| `STRING-NOT-EQUAL.NIL-ARRAY.1` | pass | fail | pass |
| `STRING-NOT-GREATERP.NIL-ARRAY.1` | pass | fail | pass |
| `STRING-NOT-LESSP.NIL-ARRAY.1` | pass | fail | pass |
| `STRING-RIGHT-TRIM.20` | pass | fail | pass |
| `STRING-RIGHT-TRIM.21` | pass | pass | pass |
| `STRING-TRIM.20` | pass | fail | pass |
| `STRING-TRIM.21` | pass | pass | pass |
| `STRING-UPCASE.11` | pass | fail | pass |
| `STRING.10` | pass | fail | pass |
| `STRING.12` | pass | fail | pass |
| `STRING.13` | pass | fail | pass |
| `STRING.8` | pass | fail | pass |
| `STRING.9` | pass | fail | pass |
| `STRING/=.NIL-ARRAY.1` | pass | fail | pass |
| `STRING<.NIL-ARRAY.1` | pass | fail | pass |
| `STRING<=.NIL-ARRAY.1` | pass | fail | pass |
| `STRING=.NIL-ARRAY.1` | pass | fail | pass |
| `STRING>.NIL-ARRAY.1` | pass | fail | pass |
| `STRING>=.NIL-ARRAY.1` | pass | fail | pass |
| `STRINGP.10` | pass | fail | pass |
| `STRINGP.9` | pass | fail | pass |
| `SXHASH.8` | pass | fail | pass |
| `WITH-INPUT-FROM-STRING.10` | pass | fail | pass |
| `WITH-OUTPUT-TO-STRING.4` | pass | pass | pass |
| `WITH-OUTPUT-TO-STRING.9` | pass | pass | pass |
| `WRITE-LINE.2` | pass | fail | pass |
| `WRITE-STRING.2` | pass | fail | pass |

## Layout

`vendor/ansi-test/` is the upstream suite as a git submodule (GPL — kept
out of our tree on purpose). Initialize with:

```sh
git submodule update --init --recursive
```

The suite is organized into ~22 category subdirectories (`reader/`,
`cons/`, `numbers/`, …). Each category contains many `.lsp` files; each
file contains many `(deftest)` calls.

The framework itself lives in two files at the suite root:

- `rt-package.lsp` — package definition for `:cl-test`
- `rt.lsp` — `deftest`, `do-tests`, `pending-tests`

Each category's `load.lsp` compiles the auxiliary files it needs and
loads its test files. A category run prints an `ANSI-RT <category>
<registered> <passed> <failed>` line, which `tests/run-ansi.sh` reads.
The registered counts of the 24 categories add up to the whole run's.

## Status

`tests/run-ansi.sh --read-only` parses every `.lsp` without evaluating
and reports the parse rate.

The framework itself runs: `rt-package.lsp` defines the package, `rt.lsp`
defines `deftest`, `do-tests`, and the entry structure, and a test defined
with `deftest` is reported by `(do-tests)`.

The suite's own loader, `gclload1.lsp`, runs to the end: it compiles
`rt.lsp` and the auxiliary files to fasls, loads them and `universe.lsp`,
and enters `cl-test`. `zig build gclload` checks that through
`tests/run-gclload.sh`, which runs it in a copy of the suite with no
fasls in it. `gclload1.lsp` reuses a fasl it finds newer than its source,
so one an older zisp left in the checkout would be loaded in place of a
fresh compile, and the copy is also what keeps the checkout from being
written to.
