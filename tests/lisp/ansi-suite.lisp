;; Run the whole ansi-test suite the way its doit.lsp does, from inside a
;; copy of the suite. An error while the suite loads ends the run with the
;; file it came from. Any failing test fails the run.

(handler-bind ((error (lambda (condition)
                        (format t "~&ANSI-LOAD-ERROR ~A ~S ~A~%"
                                *load-truename* (type-of condition) condition)
                        (finish-output)
                        (quit 3))))
  (load "init.lsp"))

(when *load-pathname*
  (mapc #'regression-test:rem-test '(cl-test::load-pathname.1 cl-test::load-truename.1)))

(rt::disable-note :nil-vectors-are-strings)
(regression-test:do-tests)

(format t "~&ANSI-SUITE ~D ~D ~D~%"
        (length (cdr rt::*entries*))
        (length regression-test::*passed-tests*)
        (length regression-test::*failed-tests*))
(finish-output)
(quit (if regression-test::*failed-tests* 1 0))
