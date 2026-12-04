;; The environment functions, the standard symbols and the package rules.
;; Every form here must evaluate to T.

;; COMMON-LISP exports the standard symbols and no others.
(let ((n 0)) (do-external-symbols (s :cl) (declare (ignore s)) (incf n)) (= n 978))
(null (nth-value 1 (find-symbol "%STRUCTURE-P" "CL-USER")))
(eq (nth-value 1 (find-symbol "GC" "EXT")) :external)

;; Universal time round-trips, counting from 1900 in UTC.
(= (encode-universal-time 0 0 0 1 1 2000 0) 3155673600)
(equal (multiple-value-list (decode-universal-time (encode-universal-time 5 4 3 2 1 2020 0) 0))
       '(5 4 3 2 1 2020 3 nil 0))
(equal (multiple-value-list (decode-universal-time (encode-universal-time 0 0 1 1 1 1900 -5) -5))
       '(0 0 1 1 1 1900 0 nil -5))
(integerp (get-universal-time))

;; Text into characters and integers.
(equal (multiple-value-list (parse-integer " -12 ")) '(-12 5))
(equal (multiple-value-list (parse-integer "ff" :radix 16)) '(255 2))
(equal (multiple-value-list (parse-integer "12ab" :junk-allowed t)) '(12 2))
(handler-case (progn (parse-integer "x") nil) (parse-error () t))
(eql (character "a") #\a)
(eql (character 'b) #\B)

;; A character names a package.
(progn (unless (find-package "Q") (make-package "Q" :use nil))
       (eq (find-package #\Q) (find-package "Q")))

;; The standard macros zisp runs as special operators have macro
;; definitions too.
(and (macro-function 'defun) (not (special-operator-p 'defun)))
(equal (funcall (macro-function 'lambda) '(lambda (x) x) nil) '(function (lambda (x) x)))
(equal (multiple-value-list (funcall #'macroexpand-1 '(no-such-macro 1))) '((no-such-macro 1) nil))

;; The counter in gensym names is *gensym-counter*, any size.
(let ((*gensym-counter* 12345)) (gensym) (= *gensym-counter* 12346))
(string= (let ((*gensym-counter* (expt 10 30))) (symbol-name (gensym)))
         "G1000000000000000000000000000000")
(handler-case (progn (gensym t) nil)
  (type-error (c) (equal (type-error-expected-type c) '(or string unsigned-byte))))
(and (typep 5 'unsigned-byte) (not (typep -5 'unsigned-byte)) (typep -5 'signed-byte))

;; apropos finds symbols by name, ignoring case.
(not (null (member 'car (apropos-list "car" :cl))))

;; trace writes each call and its values, and untrace puts the function back.
(progn
  (defun environment-corpus-square (x) (* x x))
  (trace environment-corpus-square)
  (let ((out (with-output-to-string (*trace-output*) (environment-corpus-square 3))))
    (untrace environment-corpus-square)
    (and (search "called with (3)" out)
         (search "returned 9" out)
         (string= "" (with-output-to-string (*trace-output*) (environment-corpus-square 4))))))
(not (null (search "Evaluation took" (with-output-to-string (*trace-output*) (time (+ 1 2))))))

;; Synonym, concatenated and echo streams.
(let ((s (make-string-output-stream)))
  (let ((*standard-output* s))
    (write-string "x" (make-synonym-stream '*standard-output*)))
  (string= (get-output-stream-string s) "x"))
(with-input-from-string (a "1 ")
  (with-input-from-string (b "2")
    (let ((both (make-concatenated-stream a b)))
      (and (eql (read both) 1) (eql (read both) 2)))))
(let ((in (make-string-input-stream "x")) (out (make-string-output-stream)))
  (let ((echo (make-echo-stream in out)))
    (and (eq (echo-stream-input-stream echo) in)
         (eq (echo-stream-output-stream echo) out))))
(eq (stream-external-format (make-string-input-stream "")) :utf-8)

(and (pathname-match-p "a/b.lisp" "a/*.lisp")
     (not (pathname-match-p "a/b.txt" "a/*.lisp")))

(stringp (lisp-implementation-type))
(stringp (machine-type))

(let ((*modules* *modules*))
  (provide "CORPUS-MODULE")
  (and (null (require "CORPUS-MODULE"))
       (handler-case (progn (require "CORPUS-MISSING-MODULE") nil)
         (error () t))))
(handler-case (progn (funcall 'when t) nil)
  (undefined-function (condition) (eq (cell-error-name condition) 'when)))
(handler-case (progn (apply 'defconstant '(x 10)) nil)
  (undefined-function () t))

;; Printing about the image: apropos with no match, disassemble of a
;; function with no bytecode, and room.
(equal (with-output-to-string (*standard-output*)
         (apropos "CORPUS-NO-SYMBOL-HAS-THIS-NAME"))
       "")
(let ((value t))
  (and (search "no bytecode" (with-output-to-string (*standard-output*)
                               (setq value (disassemble 'car))))
       (null value)))
(let ((figures nil))
  (and (plusp (length (with-output-to-string (*standard-output*) (setq figures (room nil)))))
       (integerp (getf figures :live-bytes))))
(handler-case (progn (room :everything) nil) (type-error () t))

;; A traced generic function takes new methods and stays traced.
(progn
  (untrace)
  (defgeneric corpus-traced (x))
  (trace corpus-traced)
  (defmethod corpus-traced ((x integer)) (* x 2))
  (prog1 (and (equal (trace) '(corpus-traced))
              (plusp (length (with-output-to-string (*trace-output*)
                               (assert (eql (corpus-traced 4) 8))))))
    (untrace)))

;; Documentation kept on a function object.
(let ((fn (lambda () nil)))
  (and (null (documentation fn t))
       (equal (setf (documentation fn 'function) "Kept.") "Kept.")
       (equal (documentation fn t) "Kept.")))

;; ed starts no editor for a function, nor without one named.
(handler-case (progn (ed 'car) nil) (error () t))
(handler-case (progn (cl::%edit-with nil nil) nil) (error () t))
(handler-case (progn (ed "a.lisp" nil) nil) (program-error () t))

;; Structures laid out as lists and vectors.
(progn
  (defstruct (corpus-list-point (:type list) :named (:initial-offset 1)) x (y 2))
  (let ((point (make-corpus-list-point :x 1)))
    (and (equal point '(nil corpus-list-point 1 2))
         (corpus-list-point-p point)
         (not (corpus-list-point-p '(nil other 1 2)))
         (eql (corpus-list-point-y point) 2)
         (progn (setf (corpus-list-point-x point) 5) (equal point '(nil corpus-list-point 5 2)))
         (not (eq (copy-corpus-list-point point) point))
         (null (find-class 'corpus-list-point nil)))))
(progn
  (defstruct (corpus-list-base (:type list)) a)
  (defstruct (corpus-list-more (:type list) (:include corpus-list-base (a 7)) :named) b)
  (equal (make-corpus-list-more :b 3) '(7 corpus-list-more 3)))
(progn
  (defstruct (corpus-vector-pair (:type vector) (:constructor corpus-pair-of (left right))) left right)
  (equalp (corpus-pair-of 1 2) #(1 2)))
(progn
  (defstruct (corpus-bits (:type (vector bit)) (:initial-offset 1)) (low 1) (high 0))
  (let ((bits (make-corpus-bits)))
    (and (equal bits #*010)
         (progn (setf (corpus-bits-high bits) 1) (eql (corpus-bits-high bits) 1)))))
(handler-case (progn (macroexpand-1 '(defstruct (corpus-bad (:type (vector bit)) :named) a)) nil)
  (error () t))
(handler-case (progn (macroexpand-1 '(defstruct (corpus-bad (:type hash-table)) a)) nil)
  (error () t))
(handler-case (progn (macroexpand-1 '(defstruct (corpus-bad (:type list) (:predicate corpus-bad-p)) a)) nil)
  (error () t))
(handler-case (progn (macroexpand-1 '(defstruct (corpus-bad (:type list) (:include corpus-list-point-missing)) a)) nil)
  (error () t))
