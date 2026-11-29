# Packages

`COMMON-LISP` exports the 978 symbols the standard names and no others.
The implementation's own helpers, whose names hold a `%`, are internal to
it: a program reaches one as `cl::%name`.

    (cl::%structure-p x)

What zisp adds for programs to call is exported from `EXTENSIONS`, whose
nickname is `EXT`, and `COMMON-LISP-USER` uses it, so `(gc)`, `(quit)`
and `ext:*evaluator-mode*` read there unqualified. `COMMON-LISP` holds
these symbols too, internally, so the implementation's Lisp sources name
them without a prefix.

A character is a string designator, so `(find-package #\Z)` finds the
package named `Z`.

## Correctable errors

These signal a `package-error` with a `continue` restart:

| Operation | Error | What `continue` does |
| --- | --- | --- |
| `make-package` | the name is taken | returns the package that has it |
| `make-package` | a nickname is taken | leaves that nickname out |
| `delete-package` | no package has the name | returns `nil` |
| `delete-package` | other packages use it | has them stop using it, then deletes it |
| `import` | a different symbol of that name is accessible | leaves the symbol out |
| `defpackage` | `:import-from` or `:shadowing-import-from` names a missing symbol | leaves the symbol out |

`defpackage` signals a `program-error` when it is given `:size` or
`:documentation` twice, when a name appears in more than one of
`:shadow`, `:shadowing-import-from`, `:import-from` and `:intern`, and
when a name is in both `:intern` and `:export`.

## Compiling a file

`compile-file` evaluates a file's `in-package` and `defpackage` forms as
it compiles them, so the forms after them are read in the package they
name, and it puts `*package*` back when it is done. A fasl written as
text names every symbol with its package, so it reads back the same in
whatever package is current.
