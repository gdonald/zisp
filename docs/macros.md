# Macros

## Macros are not hygienic

Common Lisp macros are deliberately unhygienic. An expansion is spliced into
the caller's code as plain list structure, so a variable introduced by the
expansion can capture, or be captured by, a variable of the same name at the
call site:

```lisp
(defmacro bad-swap-add (a b)
  `(let ((tmp ,a)) (+ ,b tmp)))

(let ((tmp 7))
  (bad-swap-add tmp 3))   ; TMP in the expansion shadows the caller's TMP
```

This is by design. The standard tool for avoiding unwanted capture is
`gensym`, which returns a fresh uninterned symbol that cannot be eq to any
symbol appearing in user code:

```lisp
(defmacro good-swap-add (a b)
  (let ((tmp (gensym)))
    `(let ((,tmp ,a)) (+ ,b ,tmp))))
```

`gensym` names the symbol from a prefix (default `G`) and
`*gensym-counter*`, which it increments. With a string argument the string
replaces the prefix. With a non-negative integer argument that integer is
used as the counter and `*gensym-counter*` is left untouched. Uniqueness
comes from the symbol being uninterned, not from the name: two gensyms with
identical names are still different symbols.

`gentemp` instead interns the symbol it creates, probing `PREFIXn` names
until it finds one that is not already interned. It exists for completeness
and is deprecated in ANSI CL. Prefer `gensym`.

## Local macros and the environment

`macrolet` defines macros visible only in its body, and `symbol-macrolet`
defines symbols that evaluate as a form:

```lisp
(let ((cell (list 1 2)))
  (symbol-macrolet ((head (car cell)))
    (setq head 10)        ; sets (car cell)
    cell))                ; => (10 2)
```

A macro with an `&environment` parameter receives the lexical
environment of its call, which holds the local macros and symbol macros
in scope there. Passing it to `macroexpand`, `macroexpand-1` or
`macro-function` expands in that environment:

```lisp
(defmacro expanded (form &environment env)
  `',(macroexpand form env))

(macrolet ((twice (x) `(* 2 ,x)))
  (expanded (twice 3)))   ; => (* 2 3)
```

The environment is only valid while the macro that received it is
running.

`setf` and the other place macros expand a place in the environment of
their call, so a local macro or a symbol macro can name a place. A
`macrolet` macro hides a global setf expander of the same name:

```lisp
(macrolet ((head (place) `(car ,place)))
  (let ((cell (list 1 2)))
    (incf (head cell))
    cell))                ; => (2 2)
```

## Macro functions

`macro-function` returns a function of two arguments, the call form and
the environment, that returns the expansion. `(setf macro-function)`
makes a symbol a global macro that expands through the function it is
given:

```lisp
(setf (macro-function 'first-of) (macro-function 'pop))
(let ((x (list 1 2))) (list (first-of x) x))   ; => (1 (2))
```

A `defmacro` inside `let`, `flet` or another binding form closes over
those bindings, interpreted and compiled alike.
