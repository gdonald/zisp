;; Every form here must evaluate to T.
;;
;; Lambda forms as operators, declarations in locally and symbol-macrolet,
;; proclaim's argument, macro functions, the literals compile keeps, and
;; defmacro inside lexical bindings.

(eq ((lambda (x) x) 'a) 'a)

(equal ((lambda (&optional (y 2)) (list y))) '(2))

(handler-case (progn (eval '((not-a-lambda) 1)) nil)
  (error () t))

(equal (let ((x 'a))
         (declare (special x))
         (let ((x 'b))
           (list x (locally (declare (special x)) x) x)))
       '(b a b))

(eq (let ((x :good))
      (declare (special x))
      (let ((x :bad))
        (symbol-macrolet () (declare (special x)) x)))
    :good)

(handler-case (progn (eval '(symbol-macrolet ((x 10)) (declare (special x)) 20)) nil)
  (program-error () t))

(handler-case (progn (proclaim '(type integer . foo)) nil)
  (type-error () t))

(handler-case (progn (proclaim 'optimize) nil)
  (type-error () t))

(functionp (macro-function 'pop))

(let ((name (gensym)))
  (setf (macro-function name) (macro-function 'pop))
  (equal (eval `(let ((x '(a b c))) (list (,name x) x)))
         '(a (b c))))

(let ((first-list (list 'a 'b))
      (second-list (list 'a 'b)))
  (not (funcall (compile nil `(lambda () (eq ',first-list ',second-list))))))

(handler-case (progn (eval '(macroexpand 'x nil nil)) nil)
  (program-error () t))

(let (setter)
  (let ((captured 0))
    (setq setter (lambda (new) (setq captured new)))
    (defmacro eval-and-compile-captured () `',captured))
  (and (eql (eval '(eval-and-compile-captured)) 0)
       (progn (funcall setter :changed) t)
       (eq (eval '(eval-and-compile-captured)) :changed)))

(progn
  (let ((default-a 1) (default-b 2))
    (defmacro eval-and-compile-keys ((&key (a default-a) (b default-b)))
      `(list ',a ',b)))
  (equal (mapcar #'eval '((eval-and-compile-keys ())
                          (eval-and-compile-keys (:a x))
                          (eval-and-compile-keys (:b y :b z :a x))))
         '((1 2) (x 2) (x y))))

(progn
  (let ((tag :tagged))
    (defmacro eval-and-compile-whole (&whole whole first &environment environment . rest)
      "Quotes what it was given."
      (declare (ignore environment))
      `'(,tag ,(car whole) ,first ,rest)))
  (equal (eval '(eval-and-compile-whole 1 2 3))
         '(:tagged eval-and-compile-whole 1 (2 3))))

(flet ((helper () :from-flet))
  (defmacro eval-and-compile-flet () `',(helper))
  (eq (eval '(eval-and-compile-flet)) :from-flet))
