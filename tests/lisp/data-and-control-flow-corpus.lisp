;; Every form here must evaluate to T.
;;
;; Places that expand in their environment, case clauses without forms,
;; lexical block names, declarations in binding forms, variable
;; documentation, equalp on structures and hash tables, and the datum a
;; type error carries.

(let ((x nil) (y nil) (z nil))
  (and (equal (multiple-value-list (setf (values x y z) (values 1 2 3))) '(1 2 3))
       (equal (list x y z) '(1 2 3))))

(let ((a t) (b t) (c t) (d t))
  (setf (values a (values b c) d) (values 0 1 2))
  (equal (list a b c d) '(0 1 nil 2)))

(let ((x (list 'a)))
  (and (eq (setf (the symbol (car x)) 'b) 'b)
       (equal x '(b))))

(macrolet ((head (place) `(car ,place)))
  (let ((cell (list 1 2)))
    (and (eql (setf (head cell) 6) 6)
         (equal cell '(6 2))
         (eql (incf (head cell)) 7))))

(symbol-macrolet ((pair (values first-part second-part)))
  (let ((first-part nil) (second-part nil))
    (setq pair (values 1 2))
    (equal (list first-part second-part) '(1 2))))

(symbol-macrolet ((left (aref cells (incf index)))
                  (right (aref cells (incf index))))
  (let ((cells (vector 0 1 2 3 4 5)) (index 0))
    (psetq left (aref cells (incf index)) right (aref cells (incf index)))
    (and (equalp cells #(0 2 2 4 4 5)) (eql index 4))))

(let ((count 0) (cell (list nil)))
  (symbol-macrolet ((slot (car (progn (incf count) cell))))
    (multiple-value-setq (slot) (values :stored :dropped)))
  (and (equal cell '(:stored)) (eql count 1)))

(eql (multiple-value-setq () (values 4 5)) 4)

(equal (list (case 'a (a) (t 'b))
             (typecase 1 (integer) (t 'a))
             (ecase 'a (a) (b 'b)))
       '(nil nil nil))

(handler-case (progn (ecase 1 (t :matched)) nil)
  (type-error () t))

(progn
  (defun corpus-accessor (cell) (car cell))
  (defsetf corpus-accessor (cell) (new)
    (return-from corpus-accessor `(setf (car ,cell) ,new)))
  (let ((cell (cons 'a 'b)))
    (and (eq (setf (corpus-accessor cell) 'c) 'c)
         (equal cell '(c . b)))))

(eq (block done
      (flet ((leave (x) (return-from done x)))
        (block done (mapcar #'leave '(good bad))))
      'bad)
    'good)

(flet ((read-z () (locally (declare (special z)) z)))
  (eql (prog ((z 10)) (declare (special z)) (return (read-z))) 10))

(let ((x 'bad))
  (declare (special x))
  (flet ((read-x () x))
    (flet ((with-key (&key (x 'good)) (declare (special x)) (read-x)))
      (eq (with-key) 'good))))

(let ((x 'bad))
  (declare (special x))
  (flet ((read-x () x))
    (and (eq (multiple-value-bind (x) (values 'good) (declare (special x)) (read-x)) 'good)
         (eq (destructuring-bind (x) '(good) (declare (special x)) (read-x)) 'good))))

(let ((x :good))
  (declare (special x))
  (let ((x :bad))
    (declare (ignorable x))
    (eq (macrolet () (declare (special x)) x) :good)))

(let ((*macro-sees* nil))
  (declare (special *macro-sees*))
  (let ((*reader* (lambda () *macro-sees*)))
    (declare (special *reader*))
    (eval '(macrolet ((peek (*macro-sees*) (declare (special *reader* *macro-sees*)) (funcall *reader*)))
            (peek t)))))

(flet ((nothing () nil))
  (let ((f #'nothing))
    (declare (type (function () null) f))
    (null (funcall f))))

(handler-case (progn (funcall (lambda (&key) t) :allow-other-keys nil :allow-other-keys t :other t) nil)
  (program-error () t))

(progn
  (defvar *corpus-variable* 1 "Kept by defvar.")
  (defparameter *corpus-parameter* 2 "Kept by defparameter.")
  (equal (list (documentation '*corpus-variable* 'variable)
               (documentation '*corpus-parameter* 'variable))
         '("Kept by defvar." "Kept by defparameter.")))

(progn
  (defstruct corpus-point x y)
  (defstruct corpus-other x y)
  (and (equalp (make-corpus-point :x 1 :y #\a) (make-corpus-point :x 1.0 :y #\A))
       (not (equalp (make-corpus-point :x 1) (make-corpus-other :x 1)))))

(progn
  (defclass corpus-class () ((slot :initarg :slot)))
  (not (equalp (make-instance 'corpus-class :slot 1) (make-instance 'corpus-class :slot 1))))

(let ((first-table (make-hash-table :test 'equal))
      (second-table (make-hash-table :test #'equal)))
  (setf (gethash "key" first-table) "value")
  (setf (gethash "key" second-table) "VALUE")
  (and (equalp first-table second-table)
       (progn (setf (gethash "more" second-table) 1)
              (not (equalp first-table second-table)))))

(let ((table (make-hash-table :test 'equalp)))
  (setf (gethash "AB" table) 1)
  (and (equalp (vector #\a #\b) "Ab")
       (eql (gethash (vector #\a #\b) table) 1)
       (equalp (make-array 0 :element-type nil) "")))

(let ((bits (make-array 5 :element-type 'bit :initial-contents '(0 1 0 1 0))))
  (equal (make-array 4 :element-type 'bit :displaced-to bits :displaced-index-offset 1)
         #*1010))

(and (typep (code-char 955) 'extended-char)
     (not (typep #\a 'extended-char))
     (not (typep 1 'extended-char)))

(flet ((type-error-of (thunk)
         (handler-case (progn (funcall thunk) nil)
           (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))))
  (and (equal (type-error-of (lambda () (funcall #'car 'a))) '(a list))
       (equal (type-error-of (lambda () (funcall #'cadr '(1 . 2)))) '(2 list))
       (equal (type-error-of (lambda () (fboundp '(setf)))) '((setf) (or symbol (cons (eql setf) (cons symbol null)))))
       (equal (type-error-of (lambda () (every 0 '(a)))) '(0 (or function symbol)))
       (equal (type-error-of (lambda () (some #'null 0))) '(0 sequence))
       (equal (type-error-of (lambda () (some #'null '(a b . c)))) '(c list))
       (equal (type-error-of (lambda () (values-list '(a b . c)))) '(c list))))

(progn
  (defun corpus-pair (a b) (cons a b))
  (flet ((corpus-pair (a b) (list b a)))
    (and (equal (funcall 'corpus-pair 1 2) '(1 . 2))
         (equal (funcall #'corpus-pair 1 2) '(2 1)))))

(and (functionp (symbol-function 'block))
     (functionp (fdefinition 'setq)))
