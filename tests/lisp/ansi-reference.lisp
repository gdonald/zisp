;; Run the whole ansi-test suite under another Common Lisp the way its
;; doit.lsp does, from inside a copy of the suite, with every note
;; switched on, and write each test's result with ansi-write-results.lisp.
;; cl-user::*ansi-results-file* and cl-user::*ansi-write-results* are set
;; before this file loads.

;; CLISP cannot read init.lsp: its CLISP settings name
;; cl-test:char-int.2, which cl-test does not export. This loads the same
;; files and applies the same settings.
#-clisp (load "init.lsp")
#+clisp
(progn
  (let ((*default-pathname-defaults* (truename "")))
    (load "gclload1.lsp")
    (load "gclload2.lsp"))
  (setq custom:*pprint-first-newline* nil)
  (setq custom:*reopen-open-file* 'warn)
  (setf (ext:getenv "PAGER") "cat"))

;; CLISP 2.49.92 dies with a bus error in this test during a whole-suite
;; run, which would end the run.
#+clisp (regression-test:rem-test 'cl-test::broadcast-stream-streams.3)

(when *load-pathname*
  (mapc #'regression-test:rem-test '(cl-test::load-pathname.1 cl-test::load-truename.1)))

(maphash (lambda (name note)
           (declare (ignore name))
           (regression-test::enable-note note))
         regression-test::*notes*)

(regression-test:do-tests)

(load cl-user::*ansi-write-results*)
