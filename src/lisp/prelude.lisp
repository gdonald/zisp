;; Boot prelude: standard macros defined in Lisp, loaded after the native
;; builtins are registered. Expansions bottom out in the if / progn / let
;; special forms.
;;
;; Everything here is read in COMMON-LISP so the standard names it defines
;; are inherited by every package that uses CL. The export list at the end
;; keeps the `%`-prefixed helpers internal.

(in-package "COMMON-LISP")

;; The standard macros this implementation runs as special operators have
;; macro definitions as well (CLHS 3.1.2.1.2.2), expanding to the same
;; operators under `%` names.
(defmacro defun (&whole form &rest args) (declare (ignore args)) (cons '%defun (cdr form)))
(defmacro defmacro (&whole form &rest args) (declare (ignore args)) (cons '%defmacro (cdr form)))
(defmacro defvar (&whole form &rest args) (declare (ignore args)) (cons '%defvar (cdr form)))
(defmacro defparameter (&whole form &rest args) (declare (ignore args)) (cons '%defparameter (cdr form)))
(defmacro defconstant (&whole form &rest args) (declare (ignore args)) (cons '%defconstant (cdr form)))
(defmacro declaim (&whole form &rest args) (declare (ignore args)) (cons '%declaim (cdr form)))
(defmacro in-package (&whole form &rest args) (declare (ignore args)) (cons '%in-package (cdr form)))
(defmacro destructuring-bind (&whole form &rest args) (declare (ignore args)) (cons '%destructuring-bind (cdr form)))
(defmacro multiple-value-bind (&whole form &rest args) (declare (ignore args)) (cons '%multiple-value-bind (cdr form)))
(defmacro multiple-value-list (&whole form &rest args) (declare (ignore args)) (cons '%multiple-value-list (cdr form)))
(defmacro lambda (&whole form &rest args) (declare (ignore args)) (list 'function form))
(defmacro return (&optional value) (list 'return-from nil value))

(defconstant lambda-list-keywords
  '(&allow-other-keys &aux &body &environment &key &optional &rest &whole))

;; No fixed cap on argument or value counts: a call is limited only by what
;; a fixnum can index.
(defconstant call-arguments-limit most-positive-fixnum)
(defconstant lambda-parameters-limit most-positive-fixnum)
(defconstant multiple-values-limit most-positive-fixnum)

(defmacro when (test &body body)
  `(if ,test (progn ,@body) nil))

(defmacro unless (test &body body)
  `(if ,test nil (progn ,@body)))

(defmacro cond (&rest clauses)
  (if (null clauses)
      nil
      (let ((clause (car clauses)))
        (if (atom clause)
            (error "COND clause is not a list: ~s" clause)
            (if (cdr clause)
                `(if ,(car clause)
                     (progn ,@(cdr clause))
                     (cond ,@(cdr clauses)))
                (let ((tmp (gensym)))
                  `(let ((,tmp ,(car clause)))
                     (if ,tmp ,tmp (cond ,@(cdr clauses))))))))))

(defmacro and (&rest forms)
  (if (null forms)
      t
      (if (null (cdr forms))
          (car forms)
          `(if ,(car forms) (and ,@(cdr forms)) nil))))

(defmacro or (&rest forms)
  (if (null forms)
      nil
      (if (null (cdr forms))
          (car forms)
          (let ((tmp (gensym)))
            `(let ((,tmp ,(car forms)))
               (if ,tmp ,tmp (or ,@(cdr forms))))))))

(defmacro prog1 (first-form &body body)
  (let ((tmp (gensym)))
    `(let ((,tmp ,first-form))
       ,@body
       ,tmp)))

(defmacro prog2 (first-form second-form &body body)
  `(progn ,first-form (prog1 ,second-form ,@body)))

(defun %clause-body (clause)
  "The forms of a case or typecase clause, which give NIL when there are none."
  (if (cdr clause) (cdr clause) '(nil)))

(defmacro case (keyform &rest clauses)
  (let ((tmp (gensym)))
    `(let ((,tmp ,keyform))
       (cond
         ,@(mapcar
            (lambda (clause)
              (if (atom clause)
                  (error "CASE clause is not a list: ~s" clause)
                  (let ((keys (car clause)))
                    (if (or (eq keys 't) (eq keys 'otherwise))
                        `(t ,@(%clause-body clause))
                        (if (listp keys)
                            `((or ,@(mapcar (lambda (key) `(eql ,tmp ',key)) keys))
                              ,@(%clause-body clause))
                            `((eql ,tmp ',keys) ,@(%clause-body clause)))))))
            clauses)))))

(defun %keys-as-lists (clauses)
  "Clauses whose key is T or OTHERWISE rewritten to list that symbol, since
ecase and ccase take those symbols as keys and have no otherwise clause."
  (mapcar (lambda (clause)
            (if (and (consp clause) (or (eq (car clause) 't) (eq (car clause) 'otherwise)))
                (cons (list (car clause)) (cdr clause))
                clause))
          clauses))

(defun %case-keys (clauses)
  "Every key the clauses of a `case` name, for the type a ccase error expects."
  (mapcan (lambda (clause)
            (let ((keys (car clause)))
              (if (listp keys) (copy-list keys) (list keys))))
          clauses))

(defmacro ecase (keyform &rest clauses)
  (let ((tmp (gensym)))
    `(let ((,tmp ,keyform))
       (case ,tmp
         ,@(%keys-as-lists clauses)
         (otherwise (error 'type-error
                           :datum ,tmp
                           :expected-type '(member ,@(%case-keys clauses))))))))

(defmacro ccase (keyplace &rest clauses)
  (let ((block (gensym "CCASE"))
        (current (gensym "VALUE"))
        (new (gensym "NEW"))
        (stream (gensym "STREAM")))
    `(block ,block
       (loop
         (let ((,current ,keyplace))
           (case ,current
             ,@(mapcar (lambda (clause)
                         `(,(car clause) (return-from ,block (progn ,@(cdr clause)))))
                       (%keys-as-lists clauses)))
           (restart-case
               (error 'type-error
                      :datum ,current
                      :expected-type '(member ,@(%case-keys clauses)))
             (store-value (,new)
               :report (lambda (,stream)
                         (format ,stream "Supply a new value for ~S." ',keyplace))
               :interactive %prompt-for-value
               (setf ,keyplace ,new))))))))

(defmacro typecase (keyform &rest clauses)
  (let ((tmp (gensym)))
    `(let ((,tmp ,keyform))
       (cond
         ,@(mapcar
            (lambda (clause)
              (if (atom clause)
                  (error "TYPECASE clause is not a list: ~s" clause)
                  (if (or (eq (car clause) 't) (eq (car clause) 'otherwise))
                      `(t ,@(%clause-body clause))
                      `((typep ,tmp ',(car clause)) ,@(%clause-body clause)))))
            clauses)))))

(defmacro etypecase (keyform &rest clauses)
  (let ((tmp (gensym)))
    `(let ((,tmp ,keyform))
       (typecase ,tmp
         ,@clauses
         (otherwise (error 'type-error
                           :datum ,tmp
                           :expected-type '(or ,@(mapcar #'car clauses))))))))

(defmacro ctypecase (keyplace &rest clauses)
  (let ((block (gensym "CTYPECASE"))
        (current (gensym "VALUE"))
        (new (gensym "NEW"))
        (stream (gensym "STREAM")))
    `(block ,block
       (loop
         (let ((,current ,keyplace))
           (typecase ,current
             ,@(mapcar (lambda (clause)
                         `(,(car clause) (return-from ,block (progn ,@(cdr clause)))))
                       clauses))
           (restart-case
               (error 'type-error
                      :datum ,current
                      :expected-type '(or ,@(mapcar #'car clauses)))
             (store-value (,new)
               :report (lambda (,stream)
                         (format ,stream "Supply a new value for ~S." ',keyplace))
               :interactive %prompt-for-value
               (setf ,keyplace ,new))))))))

;; --- setf ---

(defun %pair-lists (names forms)
  (mapcar (lambda (name form) (list name form)) names forms))

(defun get-setf-expansion (place &optional env)
  (if (symbolp place)
      (multiple-value-bind (expansion expanded) (macroexpand-1 place env)
        (if expanded
            (get-setf-expansion expansion env)
            (let ((store (gensym)))
              (values nil nil (list store) `(setq ,place ,store) place))))
      (let ((expander (and (not (%local-macro-p (car place) env))
                           (get (car place) '%setf-expander))))
        (if expander
            (funcall expander place env)
            (multiple-value-bind (expansion expanded) (macroexpand-1 place env)
              (if expanded
                  (get-setf-expansion expansion env)
                  (%setf-function-expansion place)))))))

(defun %local-macro-p (name env)
  "True when NAME names a macrolet macro in ENV, which shadows a global
setf expander for NAME."
  (and env
       (symbolp name)
       (let ((local (macro-function name env)))
         (and local (not (eq local (macro-function name)))))))

(defun %setf-function-expansion (place)
  "CLHS 5.1.2.9: a place with no expander that is not a macro form is a
call to the function named `(setf accessor)`, given the new value first."
  (let ((temps (mapcar (lambda (arg) (declare (ignore arg)) (gensym)) (cdr place)))
        (store (gensym)))
    (values temps (cdr place) (list store)
            `(funcall #'(setf ,(car place)) ,store ,@temps)
            `(,(car place) ,@temps))))

(defun %variable-place-p (place env)
  "True when PLACE is a variable and not a symbol macro."
  (and (symbolp place) (not (nth-value 1 (macroexpand-1 place env)))))

(defun %setf-expand-1 (place val-form env)
  (if (%variable-place-p place env)
      `(setq ,place ,val-form)
      (multiple-value-bind (temps vals stores store-form access-form)
          (get-setf-expansion place env)
        (declare (ignore access-form))
        `(let* ,(%pair-lists temps vals)
           (multiple-value-bind ,stores ,val-form
             ,store-form)))))

(defun %setf-pairs (pairs env)
  (if (null pairs)
      nil
      (cons (%setf-expand-1 (car pairs) (cadr pairs) env)
            (%setf-pairs (cddr pairs) env))))

(defmacro setf (&environment env &rest pairs)
  (cond ((null pairs) nil)
        ((null (cdr pairs)) (error "odd number of arguments to SETF"))
        ((null (cddr pairs)) (%setf-expand-1 (car pairs) (cadr pairs) env))
        (t `(progn ,@(%setf-pairs pairs env)))))

(defun %make-short-setf-expander (accessor update)
  (lambda (place env)
    (declare (ignore env))
    (let ((temps (mapcar (lambda (arg) (declare (ignore arg)) (gensym)) (cdr place)))
          (store (gensym)))
      (values temps (cdr place) (list store)
              `(,update ,@temps ,store)
              `(,accessor ,@temps)))))

(defun %make-long-setf-expander (accessor stores expansion-fn)
  (lambda (place env)
    (declare (ignore env))
    (let ((temps (mapcar (lambda (arg) (declare (ignore arg)) (gensym)) (cdr place)))
          (store-syms (mapcar (lambda (store) (declare (ignore store)) (gensym)) stores)))
      (values temps (cdr place) store-syms
              (funcall expansion-fn temps store-syms)
              `(,accessor ,@temps)))))

(defun %body-in-block (name body)
  "BODY with its docstring and declarations first and its forms inside a
block named NAME."
  (if (or (and (consp (car body)) (eq (car (car body)) 'declare))
          (and (stringp (car body)) (cdr body)))
      (cons (car body) (%body-in-block name (cdr body)))
      (list (list* 'block name body))))

(defmacro defsetf (accessor second &rest rest)
  (if (symbolp second)
      `(progn
         (%put ',accessor '%setf-expander (%make-short-setf-expander ',accessor ',second))
         ',accessor)
      `(progn
         (%put ',accessor '%setf-expander
               (%make-long-setf-expander ',accessor ',(car rest)
                                          (lambda (%temps %stores)
                                            (destructuring-bind ,second %temps
                                              (destructuring-bind ,(car rest) %stores
                                                ,@(%body-in-block accessor (cdr rest)))))))
         ',accessor)))

(defmacro define-setf-expander (accessor lambda-list &body body)
  (let ((expander (gensym)))
    `(progn
       (defmacro ,expander ,lambda-list ,@(%body-in-block accessor body))
       (%put ',accessor '%setf-expander (macro-function ',expander))
       ',accessor)))

;; Built-in places. Store forms return the new value.

(defsetf car (cell) (new) `(progn (rplaca ,cell ,new) ,new))
(defsetf cdr (cell) (new) `(progn (rplacd ,cell ,new) ,new))
(defsetf nth (n list) (new) `(progn (rplaca (nthcdr ,n ,list) ,new) ,new))
(defsetf first (list) (new) `(progn (rplaca ,list ,new) ,new))
(defsetf rest (list) (new) `(progn (rplacd ,list ,new) ,new))
(defsetf second (list) (new) `(progn (rplaca (nthcdr 1 ,list) ,new) ,new))
(defsetf third (list) (new) `(progn (rplaca (nthcdr 2 ,list) ,new) ,new))
(defsetf fourth (list) (new) `(progn (rplaca (nthcdr 3 ,list) ,new) ,new))
(defsetf fifth (list) (new) `(progn (rplaca (nthcdr 4 ,list) ,new) ,new))
(defsetf sixth (list) (new) `(progn (rplaca (nthcdr 5 ,list) ,new) ,new))
(defsetf seventh (list) (new) `(progn (rplaca (nthcdr 6 ,list) ,new) ,new))
(defsetf eighth (list) (new) `(progn (rplaca (nthcdr 7 ,list) ,new) ,new))
(defsetf ninth (list) (new) `(progn (rplaca (nthcdr 8 ,list) ,new) ,new))
(defsetf tenth (list) (new) `(progn (rplaca (nthcdr 9 ,list) ,new) ,new))

;; setf on the compound accessors: the first letter picks which half
;; of the innermost cons to replace, and the rest is the path to it.
(defsetf caar (x) (v) `(progn (rplaca (car ,x) ,v) ,v))
(defsetf cadr (x) (v) `(progn (rplaca (cdr ,x) ,v) ,v))
(defsetf cdar (x) (v) `(progn (rplacd (car ,x) ,v) ,v))
(defsetf cddr (x) (v) `(progn (rplacd (cdr ,x) ,v) ,v))
(defsetf caaar (x) (v) `(progn (rplaca (caar ,x) ,v) ,v))
(defsetf caadr (x) (v) `(progn (rplaca (cadr ,x) ,v) ,v))
(defsetf cadar (x) (v) `(progn (rplaca (cdar ,x) ,v) ,v))
(defsetf caddr (x) (v) `(progn (rplaca (cddr ,x) ,v) ,v))
(defsetf cdaar (x) (v) `(progn (rplacd (caar ,x) ,v) ,v))
(defsetf cdadr (x) (v) `(progn (rplacd (cadr ,x) ,v) ,v))
(defsetf cddar (x) (v) `(progn (rplacd (cdar ,x) ,v) ,v))
(defsetf cdddr (x) (v) `(progn (rplacd (cddr ,x) ,v) ,v))
(defsetf caaaar (x) (v) `(progn (rplaca (caaar ,x) ,v) ,v))
(defsetf caaadr (x) (v) `(progn (rplaca (caadr ,x) ,v) ,v))
(defsetf caadar (x) (v) `(progn (rplaca (cadar ,x) ,v) ,v))
(defsetf caaddr (x) (v) `(progn (rplaca (caddr ,x) ,v) ,v))
(defsetf cadaar (x) (v) `(progn (rplaca (cdaar ,x) ,v) ,v))
(defsetf cadadr (x) (v) `(progn (rplaca (cdadr ,x) ,v) ,v))
(defsetf caddar (x) (v) `(progn (rplaca (cddar ,x) ,v) ,v))
(defsetf cadddr (x) (v) `(progn (rplaca (cdddr ,x) ,v) ,v))
(defsetf cdaaar (x) (v) `(progn (rplacd (caaar ,x) ,v) ,v))
(defsetf cdaadr (x) (v) `(progn (rplacd (caadr ,x) ,v) ,v))
(defsetf cdadar (x) (v) `(progn (rplacd (cadar ,x) ,v) ,v))
(defsetf cdaddr (x) (v) `(progn (rplacd (caddr ,x) ,v) ,v))
(defsetf cddaar (x) (v) `(progn (rplacd (cdaar ,x) ,v) ,v))
(defsetf cddadr (x) (v) `(progn (rplacd (cdadr ,x) ,v) ,v))
(defsetf cdddar (x) (v) `(progn (rplacd (cddar ,x) ,v) ,v))
(defsetf cddddr (x) (v) `(progn (rplacd (cdddr ,x) ,v) ,v))
(defsetf elt %set-elt)
(defsetf aref %set-aref)
(defsetf svref %set-svref)
(defsetf row-major-aref %set-row-major-aref)
(defsetf fill-pointer %set-fill-pointer)
(defsetf logical-pathname-translations %set-logical-pathname-translations)
(defsetf char %set-char)
(defsetf schar %set-char)
(defsetf symbol-value %set-symbol-value)
(defsetf symbol-function %set-symbol-function)
(defsetf symbol-plist %set-symbol-plist)
(defsetf fdefinition %set-fdefinition)

(defsetf gethash (key table &optional default) (new)
  (declare (ignore default))
  `(%puthash ,key ,table ,new))

(defsetf get (sym indicator &optional default) (new)
  (declare (ignore default))
  `(%put ,sym ,indicator ,new))

;; --- place-modifying macros ---

(defmacro push (item place &environment env)
  (if (%variable-place-p place env)
      `(setq ,place (cons ,item ,place))
      (multiple-value-bind (temps vals stores store-form access-form)
          (get-setf-expansion place env)
        (let ((item-temp (gensym)))
          `(let* ((,item-temp ,item)
                  ,@(%pair-lists temps vals)
                  (,(car stores) (cons ,item-temp ,access-form)))
             ,store-form)))))

(defmacro pop (place &environment env)
  (if (%variable-place-p place env)
      (let ((old (gensym)))
        `(let ((,old ,place))
           (setq ,place (cdr ,old))
           (car ,old)))
      (multiple-value-bind (temps vals stores store-form access-form)
          (get-setf-expansion place env)
        (let ((old (gensym)))
          `(let* (,@(%pair-lists temps vals)
                  (,old ,access-form)
                  (,(car stores) (cdr ,old)))
             ,store-form
             (car ,old))))))

(defun %bind-keyword-arguments (keys)
  "Bindings evaluating each value form in KEYS once, in order, and the
keyword arguments with those values in their place."
  (let ((bindings nil)
        (arguments nil))
    (do ((walk keys (cddr walk)))
        ((endp walk) (values (nreverse bindings) (nreverse arguments)))
      (let ((temp (gensym)))
        (setq bindings (cons (list temp (cadr walk)) bindings))
        (setq arguments (list* temp (car walk) arguments))))))

(defmacro pushnew (&environment env item place &rest keys)
  (let ((item-temp (gensym)))
    (multiple-value-bind (key-bindings key-arguments) (%bind-keyword-arguments keys)
      (if (%variable-place-p place env)
          `(let* ((,item-temp ,item) ,@key-bindings)
             (setq ,place (adjoin ,item-temp ,place ,@key-arguments)))
          (multiple-value-bind (temps vals stores store-form access-form)
              (get-setf-expansion place env)
            `(let* ((,item-temp ,item)
                    ,@(%pair-lists temps vals)
                    ,@key-bindings
                    (,(car stores) (adjoin ,item-temp ,access-form ,@key-arguments)))
               ,store-form))))))

(defun %modify-number-place (operator place delta env)
  "Store OPERATOR applied to PLACE and DELTA back into PLACE. The place's
subforms are evaluated first, then DELTA, and the place is read last."
  (let* ((constant (numberp delta))
         (delta-temp (if constant delta (gensym)))
         (delta-binding (if constant nil (list (list delta-temp delta)))))
    (if (%variable-place-p place env)
        `(let (,@delta-binding)
           (setq ,place (,operator ,place ,delta-temp)))
        (multiple-value-bind (temps vals stores store-form access-form)
            (get-setf-expansion place env)
          `(let* (,@(%pair-lists temps vals)
                  ,@delta-binding
                  (,(car stores) (,operator ,access-form ,delta-temp)))
             ,store-form)))))

(defmacro incf (place &optional (delta 1) &environment env)
  (%modify-number-place '+ place delta env))

(defmacro decf (place &optional (delta 1) &environment env)
  (%modify-number-place '- place delta env))

;; --- psetf, rotatef, shiftf, multiple-value-setq ---

(defun %place-expansions (places env)
  (mapcar (lambda (place) (multiple-value-list (get-setf-expansion place env))) places))

(defmacro psetf (&environment env &rest pairs)
  "Every place's subforms and its new value are evaluated left to right,
and only then are the places stored into."
  (when (oddp (length pairs))
    (error "odd number of arguments to PSETF"))
  (let ((steps nil))
    (do ((walk pairs (cddr walk)))
        ((null walk))
      (push (cons (multiple-value-list (get-setf-expansion (car walk) env)) (cadr walk)) steps))
    (setq steps (nreverse steps))
    (let ((body `(progn ,@(mapcar (lambda (step) (nth 3 (car step))) steps) nil)))
      (dolist (step (reverse steps) body)
        (destructuring-bind ((temps vals stores store-form access-form) . value) step
          (declare (ignore store-form access-form))
          (setq body `(let* ,(%pair-lists temps vals)
                        (multiple-value-bind ,stores ,value ,body))))))))

(defmacro rotatef (&environment env &rest places)
  (if (null places)
      nil
      (let* ((expansions (%place-expansions places env))
             (bindings (mapcan (lambda (e) (%pair-lists (first e) (second e))) expansions))
             (rotated (append (cdr expansions) (list (car expansions))))
             (body `(progn ,@(mapcar #'fourth expansions) nil)))
        (mapc (lambda (target source)
                (setq body `(multiple-value-bind ,(third target) ,(fifth source) ,body)))
              (reverse expansions) (reverse rotated))
        `(let* ,bindings ,body))))

(defmacro shiftf (&environment env &rest places-and-value)
  (let* ((places (butlast places-and-value))
         (new-value (car (last places-and-value)))
         (expansions (%place-expansions places env))
         (bindings (mapcan (lambda (e) (%pair-lists (first e) (second e))) expansions))
         (old (gensym "OLD"))
         (sources (append (mapcar #'fifth (cdr expansions)) (list new-value)))
         (body `(progn ,@(mapcar #'fourth expansions) ,old)))
    (mapc (lambda (target source)
            (setq body `(multiple-value-bind ,(third target) ,source ,body)))
          (reverse expansions) (reverse sources))
    `(let* (,@bindings (,old ,(fifth (car expansions))))
       ,body)))

(defmacro multiple-value-setq (variables form)
  (if variables
      `(values (setf (values ,@variables) ,form))
      `(values ,form)))

(define-setf-expander values (&environment env &rest places)
  "Each place takes the value at its position, and the store form gives
the stored values."
  (let ((expansions (%place-expansions places env)))
    (values (mapcan (lambda (expansion) (copy-list (first expansion))) expansions)
            (mapcan (lambda (expansion) (copy-list (second expansion))) expansions)
            (mapcar (lambda (expansion) (car (third expansion))) expansions)
            `(values ,@(mapcar (lambda (expansion)
                                 (if (cdr (third expansion))
                                     `(let ,(mapcar #'list (cdr (third expansion)))
                                        ,(fourth expansion))
                                     (fourth expansion)))
                               expansions))
            `(values ,@(mapcar #'fifth expansions)))))

(define-setf-expander the (&environment env type place)
  (multiple-value-bind (temps vals stores store-form access-form)
      (get-setf-expansion place env)
    (values temps vals stores
            `(multiple-value-bind ,stores (the ,type (values ,@stores)) ,store-form)
            `(the ,type ,access-form))))

(defun (setf aref) (new-value array &rest subscripts)
  (apply #'%set-aref array (append subscripts (list new-value))))

(define-setf-expander apply (function &rest arguments)
  "`(setf (apply #'name ...) new)` calls `(setf name)` with the new value
first and the arguments spread the way `apply` spreads them."
  (unless (and (consp function) (eq (car function) 'function))
    (error "setf of apply needs a function named with #', given ~S." function))
  (let ((temps (mapcar (lambda (argument) (declare (ignore argument)) (gensym)) arguments))
        (store (gensym "NEW")))
    (values temps arguments (list store)
            `(apply #'(setf ,(cadr function)) ,store ,@temps)
            `(apply ,function ,@temps))))

;; --- defstruct ---

(defun %struct-string (x)
  (format nil "~A" x))

(defun %struct-symbol (prefix suffix)
  (intern (format nil "~A~A" prefix suffix)))

(defun %struct-option (options key default)
  (labels ((scan (rest)
             (cond ((null rest) default)
                   ((eq (car rest) key) default)
                   ((and (consp (car rest)) (eq (car (car rest)) key))
                    (if (consp (cdr (car rest))) (car (cdr (car rest))) default))
                   (t (scan (cdr rest))))))
    (scan options)))

(defun %struct-conc-name (name options)
  "The accessor prefix, or nil when a :conc-name option is given without
a name or with nil and the slot names are the accessor names."
  (dolist (option options (format nil "~A-" name))
    (cond ((eq option :conc-name) (return nil))
          ((and (consp option) (eq (car option) :conc-name))
           (return (and (cadr option) (%struct-string (cadr option))))))))

(defun %struct-accessor-name (conc slot)
  (if conc (%struct-symbol conc slot) slot))

(defun %struct-check-options (options)
  (labels ((scan (rest)
             (unless (null rest)
               (let ((key (if (consp (car rest)) (car (car rest)) (car rest))))
                 (unless (member key '(:conc-name :constructor :predicate :copier :include
                                       :print-function :print-object
                                       :type :named :initial-offset))
                   (error "defstruct option ~S is not supported" key)))
               (scan (cdr rest)))))
    (scan options)))

(defun %struct-slot-name (slot)
  (if (consp slot) (car slot) slot))

(defun %struct-slot-initform (slot)
  (if (consp slot) (car (cdr slot)) nil))

(defun %struct-slot-type (slot)
  "The :type a slot is declared with, or T."
  (labels ((scan (options)
             (cond ((null options) t)
                   ((eq (car options) :type) (car (cdr options)))
                   (t (scan (cdr (cdr options)))))))
    (if (consp slot) (scan (cdr (cdr slot))) t)))

(defun %struct-description (slot)
  "A slot description as (name initform)."
  (list (%struct-slot-name slot) (%struct-slot-initform slot)))

(defun %struct-include (options)
  "The (:include name override...) option, or nil."
  (dolist (option options nil)
    (when (and (consp option) (eq (car option) :include))
      (return option))))

(defun %struct-included-descriptions (include)
  "The slot descriptions a structure takes from the one it includes, each
override given in the :include option replacing the included initform."
  (when include
    (let ((parent (cadr include))
          (overrides (mapcar #'%struct-description (cddr include))))
      (unless (get parent '%structure-descriptions)
        (error "~S is not a structure type that can be included." parent))
      (mapcar (lambda (description)
                (or (assoc (car description) overrides) description))
              (get parent '%structure-descriptions)))))

(defun %struct-constructors (name options)
  "Each constructor the options ask for, as (name lambda-list), the
lambda list nil for a keyword constructor. Without a :constructor option
there is one keyword constructor named make-NAME."
  (let ((found nil) (given nil))
    (dolist (option options)
      (cond ((or (eq option :constructor) (equal option '(:constructor)))
             (setq given t)
             (push (list (%struct-symbol "MAKE-" name) nil) found))
            ((and (consp option) (eq (car option) :constructor))
             (setq given t)
             (when (cadr option)
               (push (list (cadr option) (cddr option)) found)))))
    (if given
        (nreverse found)
        (list (list (%struct-symbol "MAKE-" name) nil)))))

(defun %struct-lambda-variables (lambda-list)
  (let ((names nil))
    (dolist (item lambda-list names)
      (unless (member item lambda-list-keywords)
        (push (let ((head (if (consp item) (car item) item)))
                (if (consp head) (cadr head) head))
              names)))))

(defun %struct-boa-lambda-list (lambda-list descriptions)
  "LAMBDA-LIST with each &optional and &key parameter that names a slot
and has no default taking the slot's initform."
  (let ((section nil))
    (mapcar (lambda (item)
              (cond ((member item lambda-list-keywords) (setq section item) item)
                    ((and (member section '(&optional &key))
                          (or (symbolp item) (null (cdr item))))
                     (let* ((head (if (consp item) (car item) item))
                            (variable (if (consp head) (cadr head) head))
                            (description (assoc variable descriptions)))
                       (if description (list head (cadr description)) item)))
                    (t item)))
            lambda-list)))

(defun %struct-constructor-form (name constructor descriptions
                                 &optional (make-form (lambda (variables)
                                                        `(%make-structure ',name ,@variables))))
  (destructuring-bind (function-name positional) constructor
    (if (null positional)
        (let ((variables (mapcar (lambda (description) (gensym (symbol-name (car description))))
                                 descriptions)))
          `(defun ,function-name
               (&key ,@(mapcar (lambda (description variable)
                                 `((,(intern (symbol-name (car description)) "KEYWORD") ,variable)
                                   ,(cadr description)))
                               descriptions variables))
             ,(funcall make-form variables)))
        (let* ((parameters (%struct-lambda-variables (car positional)))
               (variables (mapcar (lambda (description)
                                    (if (member (car description) parameters)
                                        (car description)
                                        (gensym (symbol-name (car description)))))
                                  descriptions))
               (others (mapcan (lambda (description variable)
                                 (unless (eq variable (car description))
                                   (list (list variable (cadr description)))))
                               descriptions variables)))
          `(defun ,function-name (,@(%struct-boa-lambda-list (car positional) descriptions)
                                  ,@(when others
                                      (if (member '&aux (car positional))
                                          others
                                          (cons '&aux others))))
             ,(funcall make-form variables))))))

(defun %struct-accessors (conc slot-names)
  (mapcar (lambda (slot) (%struct-accessor-name conc slot)) slot-names))

(defun %struct-accessor-forms (accessors index)
  (if (null accessors)
      nil
      (list* `(defun ,(car accessors) (%struct) (%structure-ref %struct ,index))
             `(defsetf ,(car accessors) (%obj) (%new)
                (list '%set-structure-ref %obj ,index %new))
             (%struct-accessor-forms (cdr accessors) (+ index 1)))))

(defun %struct-printer-forms (name options)
  "A print-object method for the :print-function or :print-object option."
  (let ((print-function (%struct-option options :print-function nil))
        (print-object (%struct-option options :print-object nil)))
    (cond (print-function
           `((setq *%structure-print-object* t)
             (defmethod print-object ((%object ,name) %stream)
               (funcall (function ,print-function) %object %stream 0)
               %object)))
          (print-object
           `((setq *%structure-print-object* t)
             (defmethod print-object ((%object ,name) %stream)
               (funcall (function ,print-object) %object %stream)
               %object)))
          (t nil))))

;; A structure with a :type option is a list or vector laid out as the
;; cells say: (:pad) for each place :initial-offset skips, (:name symbol)
;; for the name a :named structure holds, and (:slot name initform) for
;; each slot. An included structure's cells come first.
(defun %typed-struct-layout (name options slots include)
  (let ((parent (and include (get (cadr include) '%structure-layout)))
        (overrides (and include (mapcar #'%struct-description (cddr include))))
        (offset (%struct-option options :initial-offset 0)))
    (when (and include (not (get (cadr include) '%structure-representation)))
      (error "~S is not a structure type of the same representation that can be included."
             (cadr include)))
    (append (mapcar (lambda (cell)
                      (let ((override (and (eq (car cell) :slot)
                                           (assoc (cadr cell) overrides))))
                        (if override (cons :slot override) cell)))
                    parent)
            (make-list offset :initial-element '(:pad))
            (and (member :named options) (list (list :name name)))
            (mapcar (lambda (slot) (cons :slot (%struct-description slot))) slots))))

(defun %typed-struct-make-form (representation layout variables)
  (let ((contents (mapcar (lambda (cell)
                            (case (car cell)
                              (:pad nil)
                              (:name `',(cadr cell))
                              (t (pop variables))))
                          layout)))
    (cond ((eq representation 'list) `(list ,@contents))
          ((or (eq representation 'vector) (equal representation '(vector t)))
           `(vector ,@contents))
          (t
           (let ((made (gensym "VECTOR")) (index -1))
             `(let ((,made (make-array ,(length layout)
                                       :element-type ',(cadr representation))))
                ,@(mapcan (lambda (cell content)
                            (incf index)
                            (unless (eq (car cell) :pad)
                              (list `(setf (aref ,made ,index) ,content))))
                          layout contents)
                ,made))))))

(defun %typed-defstruct (name options slots)
  (let* ((representation (%struct-option options :type nil))
         (include (%struct-include options))
         (layout (%typed-struct-layout name options slots include))
         (descriptions (mapcar #'cdr (remove :slot layout :key #'car :test-not #'eq)))
         (conc (%struct-conc-name name options))
         (constructors (%struct-constructors name options))
         (named (member :named options))
         (name-index (position name layout :key (lambda (cell) (and (eq (car cell) :name) (cadr cell)))
                                           :from-end t))
         (predicate (and named (%struct-option options :predicate (%struct-symbol name "-P"))))
         (copier (%struct-option options :copier (%struct-symbol "COPY-" name)))
         (reader (if (eq representation 'list) 'nth 'aref))
         (make-form (lambda (variables)
                      (%typed-struct-make-form representation layout variables))))
    (unless (or (eq representation 'list) (eq representation 'vector)
                (and (consp representation) (eq (car representation) 'vector)))
      (error "defstruct :type ~S is neither list nor a vector type" representation))
    (when (and named (consp representation) (cdr representation)
               (not (subtypep 'symbol (cadr representation))))
      (error "A :named structure of type ~S cannot hold its name." representation))
    (when (and (not named) (consp (assoc :predicate (remove-if-not #'consp options)))
               (cadr (assoc :predicate (remove-if-not #'consp options))))
      (error "defstruct ~S asks for a predicate without being :named" name))
    `(progn
       (%put ',name '%structure-descriptions ',descriptions)
       (%put ',name '%structure-layout ',layout)
       (%put ',name '%structure-representation ',representation)
       ,@(mapcar (lambda (constructor)
                   (%struct-constructor-form name constructor descriptions make-form))
                 constructors)
       ,@(when predicate
           (list `(defun ,predicate (%struct)
                    ,(if (eq representation 'list)
                         `(and (listp %struct)
                               (let ((%tail (nthcdr ,name-index %struct)))
                                 (and (consp %tail) (eq (car %tail) ',name))))
                         `(and (vectorp %struct)
                               (> (length %struct) ,name-index)
                               (eq (aref %struct ,name-index) ',name))))))
       ,@(when copier
           (list `(defun ,copier (%struct) (copy-seq %struct))))
       ,@(let ((index -1))
           (mapcan (lambda (cell)
                     (incf index)
                     (when (eq (car cell) :slot)
                       (let ((accessor (%struct-accessor-name conc (cadr cell))))
                         (list `(defun ,accessor (%struct)
                                  ,(if (eq reader 'nth)
                                       `(nth ,index %struct)
                                       `(aref %struct ,index)))
                               `(defsetf ,accessor (%obj) (%new)
                                  ,(if (eq reader 'nth)
                                       `(list 'setf (list 'nth ,index %obj) %new)
                                       `(list 'setf (list 'aref %obj ,index) %new)))))))
                   layout))
       ',name)))

(defmacro defstruct (name-and-options &rest slots)
  (when (and (consp name-and-options)
             (%struct-option (cdr name-and-options) :type nil))
    (%struct-check-options (cdr name-and-options))
    (return-from defstruct
      (%typed-defstruct (car name-and-options) (cdr name-and-options)
                        (if (stringp (car slots)) (cdr slots) slots))))
  (let* ((name (if (consp name-and-options) (car name-and-options) name-and-options))
         (options (if (consp name-and-options) (cdr name-and-options) nil))
         (slots (if (stringp (car slots)) (cdr slots) slots))
         (include (%struct-include options))
         (descriptions (append (%struct-included-descriptions include)
                               (mapcar #'%struct-description slots)))
         (conc (%struct-conc-name name options))
         (constructors (%struct-constructors name options))
         (predicate (%struct-option options :predicate (%struct-symbol name "-P")))
         (copier (%struct-option options :copier (%struct-symbol "COPY-" name)))
         (slot-names (mapcar #'car descriptions))
         (slot-types (append (and include
                                  (or (get (cadr include) '%structure-slot-types)
                                      (mapcar (lambda (description) description t)
                                              (%struct-included-descriptions include))))
                             (mapcar #'%struct-slot-type slots)))
         (accessors (%struct-accessors conc slot-names)))
    (%struct-check-options options)
    `(progn
       (%put ',name '%structure-slots ',slot-names)
       (%put ',name '%structure-descriptions ',descriptions)
       (%put ',name '%structure-slot-types ',slot-types)
       (%put ',name '%structure-keyword-constructor
             ',(dolist (constructor constructors)
                 (unless (cadr constructor) (return (car constructor)))))
       (%define-structure-class ',name ',slot-names ',(cadr include))
       ,@(mapcar (lambda (constructor) (%struct-constructor-form name constructor descriptions))
                 constructors)
       ,@(when predicate
           (list `(defun ,predicate (%struct)
                    (typep %struct ',name))))
       ,@(when copier
           (list `(defun ,copier (%struct) (%copy-structure %struct))))
       ,@(%struct-accessor-forms accessors 0)
       ,@(%struct-printer-forms name options)
       ',name)))

;; What `#S(name slot value ...)` reads as: a structure made by NAME's
;; keyword constructor, each slot named by a string designator. NIL when
;; NAME has no keyword constructor, which the reader reports.
(defun %read-structure (form)
  (let ((constructor (and (symbolp (car form))
                          (get (car form) '%structure-keyword-constructor))))
    (when constructor
      (let ((arguments nil))
        (do ((rest (cdr form) (cddr rest)))
            ((null rest))
          (push (intern (string (car rest)) "KEYWORD") arguments)
          (push (cadr rest) arguments))
        (apply constructor (nreverse arguments))))))

;; Set once a print-object method is defined for some structure type,
;; which is when the printer starts asking print-object about structures.
(defvar *%structure-print-object* nil)

(%put '%lexical-environment '%structure-slots '(value-frames function-frames))

(defun identity (x) x)

(defun sleep (seconds)
  (unless (and (realp seconds) (not (minusp seconds)))
    (error 'type-error :datum seconds :expected-type '(real 0)))
  (%sleep-nanoseconds (round (* seconds 1000000000)))
  nil)

;; `write` and `write-to-string` take the printer variables as keyword
;; arguments, each defaulting to what the variable already holds. Binding
;; them around the call is what makes the argument and the variable mean
;; the same thing.
(defmacro %with-print-options (options &body body)
  `(let ((*print-array* (getf ,options :array *print-array*))
         (*print-base* (getf ,options :base *print-base*))
         (*print-case* (getf ,options :case *print-case*))
         (*print-circle* (getf ,options :circle *print-circle*))
         (*print-escape* (getf ,options :escape *print-escape*))
         (*print-gensym* (getf ,options :gensym *print-gensym*))
         (*print-length* (getf ,options :length *print-length*))
         (*print-level* (getf ,options :level *print-level*))
         (*print-lines* (getf ,options :lines *print-lines*))
         (*print-miser-width* (getf ,options :miser-width *print-miser-width*))
         (*print-pprint-dispatch* (getf ,options :pprint-dispatch
                                        *print-pprint-dispatch*))
         (*print-pretty* (getf ,options :pretty *print-pretty*))
         (*print-radix* (getf ,options :radix *print-radix*))
         (*print-readably* (getf ,options :readably *print-readably*))
         (*print-right-margin* (getf ,options :right-margin *print-right-margin*)))
     ,@body))

(defparameter *%print-option-keys*
  '(:array :base :case :circle :escape :gensym :length :level :lines :miser-width
    :pprint-dispatch :pretty :radix :readably :right-margin))

(defun %check-print-options (options keys)
  "Signal a program-error for an odd number of OPTIONS, or for a key not in
KEYS unless the first :allow-other-keys among them is true."
  (unless (evenp (length options))
    (error 'program-error))
  (unless (getf options :allow-other-keys)
    (do ((rest options (cddr rest)))
        ((null rest))
      (unless (or (member (car rest) keys) (eq (car rest) :allow-other-keys))
        (error 'program-error)))))

(defun write-to-string (object &rest options)
  (%check-print-options options *%print-option-keys*)
  (%with-print-options options (%write-to-string object)))

(defun write (object &rest options)
  (%check-print-options options (cons :stream *%print-option-keys*))
  (%with-print-options options (%write object (getf options :stream nil)))
  object)

(defun proclaim (declaration)
  (let ((tail declaration))
    (tagbody next (when (consp tail) (setq tail (cdr tail)) (go next)))
    (when (or (atom declaration) tail)
      (error 'type-error :datum declaration :expected-type 'list)))
  (%proclaim declaration)
  nil)

;; A logical block runs its body with STREAM-SYMBOL bound to a pretty
;; stream, and with pprint-pop and pprint-exit-if-list-exhausted reading
;; the list. An object that is not a list is written as it is, and one
;; past *print-level*, or one *print-circle* has printed already, stands
;; in as # or its #n#.
(defmacro pprint-logical-block ((stream-symbol object &key (prefix nil prefix-p)
                                                         (per-line-prefix nil per-line-p)
                                                         (suffix ""))
                                &body body)
  (let ((stream-var (cond ((null stream-symbol) '*standard-output*)
                          ((eq stream-symbol t) '*terminal-io*)
                          (t stream-symbol)))
        (list (gensym "LIST"))
        (count (gensym "COUNT"))
        (done (gensym "DONE")))
    `(%pprint-logical-block
      ,stream-var ,object ,(if prefix-p prefix "") ,per-line-prefix ,suffix ,per-line-p ,(and prefix-p per-line-p)
      (lambda (,stream-var ,list)
        (let ((,count 0))
          (declare (ignorable ,count))
          (block ,done
            (macrolet ((pprint-exit-if-list-exhausted ()
                         '(when (null ,list) (return-from ,done nil)))
                       (pprint-pop ()
                         '(progn
                           (when (%pprint-pop-stops ,stream-var ,list ,count)
                             (return-from ,done nil))
                           (setq ,count (+ ,count 1))
                           (pop ,list))))
              ,@body)))))))

(defun %pprint-logical-block (stream object prefix per-line-prefix suffix per-line-p both body)
  (when both
    (error 'program-error))
  (let ((stream (cond ((null stream) *standard-output*)
                      ((eq stream t) *terminal-io*)
                      (t stream))))
    (unless (stringp prefix) (error 'type-error :datum prefix :expected-type 'string))
    (when (and per-line-p (not (stringp per-line-prefix)))
      (error 'type-error :datum per-line-prefix :expected-type 'string))
    (unless (stringp suffix) (error 'type-error :datum suffix :expected-type 'string))
    (if (not (listp object))
        (write object :stream stream)
        (multiple-value-bind (pretty fresh)
            (%pprint-open stream object (or per-line-prefix prefix) (or per-line-prefix "") suffix)
          (when pretty
            (unwind-protect (funcall body pretty object)
              (%pprint-close pretty suffix fresh))))))
  nil)

;; Whether pprint-pop stops instead of popping, having written what
;; stands for the rest of the list: ". " and a tail that is not a list or
;; is shared structure, or "..." past *print-length*.
(defun %pprint-pop-stops (stream list count)
  (cond ((not (listp list))
         (write-string ". " stream)
         (write list :stream stream)
         t)
        ((and *print-length* (not *print-readably*) (>= count *print-length*))
         (write-string "..." stream)
         t)
        ((and list (> count 0) (%pprint-shared-p stream list))
         (write-string ". " stream)
         (write list :stream stream)
         t)
        (t nil)))

(defun pprint-linear (stream list &optional (colon-p t) at-sign-p)
  (declare (ignore at-sign-p))
  (pprint-logical-block (stream list :prefix (if colon-p "(" "") :suffix (if colon-p ")" ""))
    (pprint-exit-if-list-exhausted)
    (loop (write (pprint-pop) :stream stream)
          (pprint-exit-if-list-exhausted)
          (write-char #\Space stream)
          (pprint-newline :linear stream))))

(defun pprint-fill (stream list &optional (colon-p t) at-sign-p)
  (declare (ignore at-sign-p))
  (pprint-logical-block (stream list :prefix (if colon-p "(" "") :suffix (if colon-p ")" ""))
    (pprint-exit-if-list-exhausted)
    (loop (write (pprint-pop) :stream stream)
          (pprint-exit-if-list-exhausted)
          (write-char #\Space stream)
          (pprint-newline :fill stream))))

(defun pprint-tabular (stream list &optional (colon-p t) at-sign-p (tabsize 16))
  (declare (ignore at-sign-p))
  (pprint-logical-block (stream list :prefix (if colon-p "(" "") :suffix (if colon-p ")" ""))
    (pprint-exit-if-list-exhausted)
    (loop (write (pprint-pop) :stream stream)
          (pprint-exit-if-list-exhausted)
          (write-char #\Space stream)
          (pprint-tab :section-relative 0 tabsize stream)
          (pprint-newline :fill stream))))

(defun %deftype-lambda-list (lambda-list)
  (let ((defaulting nil) (result nil) (rest lambda-list))
    (do () ((atom rest))
      (let ((param (car rest)))
        (cond ((member param '(&optional &key)) (setq defaulting t))
              ((member param '(&rest &body &aux &whole &environment &allow-other-keys))
               (setq defaulting nil))
              ((and defaulting (symbolp param)) (setq param (list param ''*)))
              ((and defaulting (consp param) (null (cdr param)))
               (setq param (list (car param) ''*))))
        (setq result (cons param result))
        (setq rest (cdr rest))))
    (append (reverse result) rest)))

(defmacro deftype (name lambda-list &body body)
  (when (and (stringp (car body)) (cdr body)) (pop body))
  `(%put-deftype ',name
                 (lambda (%args)
                   (destructuring-bind ,(%deftype-lambda-list lambda-list) %args
                     ,@(%leading-declares body)
                     (block ,name ,@(%strip-declares body))))))

(defvar *%compiler-macros* (make-hash-table :test 'equal))

(defun compiler-macro-function (name &optional environment)
  (declare (ignore environment))
  (values (gethash name *%compiler-macros*)))

(defun (setf compiler-macro-function) (new-function name &optional environment)
  (declare (ignore environment))
  (if new-function
      (setf (gethash name *%compiler-macros*) new-function)
      (remhash name *%compiler-macros*))
  new-function)

(defun (setf macro-function) (new-function symbol &optional environment)
  (declare (ignore environment))
  (eval `(defmacro ,symbol (&whole form &environment environment &rest arguments)
           (declare (ignore arguments))
           (funcall ',new-function form environment)))
  new-function)

;; A defmacro the compiler meets inside lexical bindings, as a macro
;; function that closes over them.
(defun %lexical-defmacro (name lambda-list body)
  (let ((whole (gensym "WHOLE"))
        (environment (gensym "ENVIRONMENT"))
        (parameters '()))
    (when (and (consp lambda-list) (eq (car lambda-list) '&whole))
      (setq whole (cadr lambda-list) lambda-list (cddr lambda-list)))
    (tagbody
     next
       (when lambda-list
         (if (atom lambda-list)
             (setq parameters (list* lambda-list '&rest parameters) lambda-list nil)
             (let ((item (pop lambda-list)))
               (if (eq item '&environment)
                   (setq environment (pop lambda-list))
                   (push item parameters))))
         (go next)))
    (when (and (stringp (car body)) (cdr body)) (pop body))
    `(progn
       (setf (macro-function ',name)
             (lambda (,whole ,environment)
               (declare (ignorable ,whole ,environment))
               (destructuring-bind ,(nreverse parameters) (cdr ,whole)
                 ,@(%leading-declares body)
                 (block ,name ,@(%strip-declares body)))))
       ',name)))

;; The arguments of a (funcall #'name ...) form start one place later
;; than those of a (name ...) form, and &whole is the form either way.
(defmacro define-compiler-macro (name lambda-list &body body)
  (let ((whole (gensym "WHOLE"))
        (environment (gensym "ENVIRONMENT"))
        (parameters '()))
    (loop while lambda-list
          do (let ((item (if (consp lambda-list) (pop lambda-list) (prog1 (list '&rest lambda-list) (setq lambda-list nil)))))
               (cond ((and (consp item) (eq (car item) '&rest))
                      (setq parameters (append (reverse item) parameters)))
                     ((eq item '&whole) (setq whole (pop lambda-list)))
                     ((eq item '&environment) (setq environment (pop lambda-list)))
                     (t (push item parameters)))))
    (setq parameters (nreverse parameters))
    `(progn
       (setf (compiler-macro-function ',name)
             (lambda (,whole ,environment)
               (declare (ignorable ,whole ,environment))
               (destructuring-bind ,parameters
                   (if (and (eq (car ,whole) 'funcall)
                            (consp (cadr ,whole))
                            (eq (car (cadr ,whole)) 'function))
                       (cddr ,whole)
                       (cdr ,whole))
                 (block ,(if (consp name) (cadr name) name) ,@body))))
       ',name)))

(defun %prompt-for-value ()
  (format *query-io* "~&Enter a form to be evaluated: ")
  (finish-output *query-io*)
  (list (eval (read *query-io*))))

(defmacro check-type (place type &optional type-string)
  (let ((current (gensym "VALUE"))
        (new (gensym "NEW"))
        (stream (gensym "STREAM")))
    `(loop
       (let ((,current ,place))
         (when (typep ,current ',type) (return nil))
         (restart-case
             (error 'simple-type-error
                    :datum ,current
                    :expected-type ',type
                    :format-control "The value of ~S is ~S, which is not ~A."
                    :format-arguments (list ',place ,current
                                            ,(or type-string
                                                 `(format nil "of type ~S" ',type))))
           (store-value (,new)
             :report (lambda (,stream)
                       (format ,stream "Supply a new value for ~S." ',place))
             :interactive %prompt-for-value
             (setf ,place ,new)))))))

(defmacro do-symbols ((var &optional (package '*package*) result) &body body)
  (%do-symbols-expansion var `(%accessible-symbols ,package) result body))

(defmacro do-external-symbols ((var &optional (package '*package*) result) &body body)
  (%do-symbols-expansion var `(%package-symbols ,package "EXTERNAL") result body))

(defmacro do-all-symbols ((var &optional result) &body body)
  (%do-symbols-expansion var '(%all-symbols) result body))

(defun %accessible-symbols (package)
  (append (%package-symbols package "PRESENT") (%package-symbols package "INHERITED")))

;; The body is a tagbody inside a block named nil, and RESULT is evaluated
;; with VAR bound to nil under the body's declarations.
(defun %do-symbols-expansion (var symbols result body)
  (let ((rest (gensym "REST"))
        (next (gensym "NEXT"))
        (declarations (%leading-declares body)))
    `(block nil
       (let ((,rest ,symbols))
         (tagbody
          ,next
            (when ,rest
              (let ((,var (car ,rest)))
                ,@declarations
                (tagbody ,@(%strip-declares body)))
              (setq ,rest (cdr ,rest))
              (go ,next))))
       (let ((,var nil))
         ,@declarations
         ,result))))

(defmacro with-open-file ((var filespec &rest options) &body body)
  (let ((declarations nil))
    (do () ((not (and (consp (car body)) (eq (car (car body)) 'declare))))
      (setq declarations (cons (car body) declarations))
      (setq body (cdr body)))
    `(let ((,var (open ,filespec ,@options)))
       ,@(reverse declarations)
       (unwind-protect (progn ,@body)
         (when ,var (close ,var))))))

(defmacro with-open-stream ((var stream) &body body)
  (let ((declarations nil))
    (do () ((not (and (consp (car body)) (eq (car (car body)) 'declare))))
      (setq declarations (cons (car body) declarations))
      (setq body (cdr body)))
    `(let ((,var ,stream))
       ,@(reverse declarations)
       (unwind-protect (progn ,@body)
         (close ,var)))))

(defmacro with-input-from-string ((var string &key index (start 0) end) &body body)
  (let ((declarations nil)
        (text (gensym "STRING"))
        (from (gensym "START"))
        (to (gensym "END")))
    (do () ((not (and (consp (car body)) (eq (car (car body)) 'declare))))
      (setq declarations (cons (car body) declarations))
      (setq body (cdr body)))
    `(let ((,text ,string) (,from ,start) (,to ,end))
       (let ((,var (make-string-input-stream ,text ,from ,to)))
         ,@(reverse declarations)
         (unwind-protect
              (multiple-value-prog1 (progn ,@body)
                ,@(when index `((setf ,index (+ ,from (%string-input-consumed ,var))))))
           (close ,var))))))

(defmacro with-output-to-string ((var &optional string &key (element-type ''character))
                                 &body body)
  (let ((declarations nil)
        (type (gensym "ELEMENT-TYPE")))
    (do () ((not (and (consp (car body)) (eq (car (car body)) 'declare))))
      (setq declarations (cons (car body) declarations))
      (setq body (cdr body)))
    (if string
        `(let ((,var (%make-fill-pointer-output-stream ,string))
               (,type ,element-type))
           (declare (ignore ,type))
           (let ()
             ,@(reverse declarations)
             (unwind-protect (progn ,@body)
               (close ,var))))
        `(let ((,var (make-string-output-stream :element-type ,element-type)))
           ,@(reverse declarations)
           (unwind-protect (progn ,@body (get-output-stream-string ,var))
             (close ,var))))))

(defmacro with-hash-table-iterator ((name table) &body body)
  (let ((remaining (gensym))
        (next (gensym)))
    `(let ((,remaining (%hash-table-entries ,table)))
       (flet ((,next ()
                (if (null ,remaining)
                    nil
                    (let ((entry (car ,remaining)))
                      (setq ,remaining (cdr ,remaining))
                      (values t (car entry) (cdr entry))))))
         (macrolet ((,name () '(,next)))
           ,@body)))))

(defmacro locally (&body body)
  (if (and (consp (car body)) (eq (caar body) 'declare))
      `(let () ,@body)
      `(progn ,@body)))

(defmacro nth-value (n form)
  `(nth ,n (multiple-value-list ,form)))

;; No condition can be signaled yet, so the handlers are evaluated and
;; discarded and the body runs unguarded.
(defmacro handler-bind (bindings &body body)
  `(progn ,@(mapcar #'cadr bindings) (progn ,@body)))

;; Until conditions are objects, an error carries only its name, so the first
;; handler clause takes every error rather than dispatching on the type.
(defmacro handler-case (form &rest clauses)
  (let* ((no-error (assoc :no-error clauses))
         (handlers (remove-if (lambda (clause) (eq (car clause) :no-error)) clauses))
         (outcome (gensym "OUTCOME")))
    (if (null handlers)
        (if no-error
            `(multiple-value-call (lambda ,(cadr no-error) ,@(cddr no-error)) ,form)
            form)
        `(let ((,outcome (multiple-value-list (%catch-error ,form))))
           (if (car ,outcome)
               ,(let ((clause (car handlers)))
                  (if (cadr clause)
                      `(let ((,(car (cadr clause)) (car ,outcome))) ,@(cddr clause))
                      `(progn ,@(cddr clause))))
               ,(if no-error
                    `(apply (lambda ,(cadr no-error) ,@(cddr no-error)) (cdr ,outcome))
                    `(values-list (cdr ,outcome))))))))

;; The two flags say no warnings were signaled and nothing failed.
(defun compile (name &optional definition)
  (let ((fn (cond ((functionp definition) (%compile-function definition name))
                  ((consp definition) (%compile-lambda definition name))
                  ((null name) (error "COMPILE needs a name or a definition."))
                  (t (%compile-function (symbol-function name) name)))))
    (when name (setf (symbol-function name) fn))
    (values (or name fn) nil nil)))

(defmacro define-symbol-macro (symbol expansion)
  `(progn (%define-symbol-macro ',symbol ',expansion) ',symbol))

;; How many calls are in progress, interpreted and compiled. A call in
;; tail position replaces its caller's frame, so a tail-recursive loop
;; keeps this where it started.
(define-symbol-macro ext::*tco-frame-counter* (%frame-count))

(defun %disassemble-target (fn)
  (let ((target (cond ((functionp fn) fn)
                      ((and (consp fn) (eq (car fn) 'lambda)) (%compile-lambda fn))
                      (t (fdefinition fn)))))
    (%compile-function target)))

(defun disassemble (fn)
  (let ((target (%disassemble-target fn)))
    (unless (%bytecode-function-p target)
      (format t "~&~S has no bytecode to list.~%" target)
      (return-from disassemble nil))
    (write-string (%disassembly target))
    (write-line "Constants:")
    (let ((index 0))
      (dolist (constant (%function-constants target))
        (format t "~5d  ~s~%" index constant)
        (setq index (1+ index))))
    nil))

;; A control string in the shape of a function: it writes to the stream
;; it is handed and gives back the arguments it did not use.
(defmacro formatter (control-string)
  `(lambda (stream &rest args) (apply #'%format-tail stream ,control-string args)))

(defmacro assert (test-form &optional places datum &rest arguments)
  (let ((stream (gensym "STREAM")))
    `(loop
       (when ,test-form (return nil))
       (restart-case
           ,(if datum
                `(error ,datum ,@arguments)
                `(error "The assertion ~S failed." ',test-form))
         (continue ()
           :report (lambda (,stream)
                     (format ,stream ,(if places
                                          "Retry the assertion after setting new values."
                                          "Retry the assertion.")))
           ,@(mapcar (lambda (place)
                       `(setf ,place (car (%prompt-for-value))))
                     places))))))

;; The printer and reader variables the standard names, each bound to
;; what the standard says it holds, so what a form prints does not depend
;; on what the program had set.
(defmacro with-standard-io-syntax (&body body)
  `(let ((*package* (find-package "COMMON-LISP-USER"))
         (*print-array* t)
         (*print-base* 10)
         (*print-case* :upcase)
         (*print-circle* nil)
         (*print-escape* t)
         (*print-gensym* t)
         (*print-length* nil)
         (*print-level* nil)
         (*print-lines* nil)
         (*print-miser-width* nil)
         (*print-pprint-dispatch* (copy-pprint-dispatch nil))
         (*print-pretty* nil)
         (*print-radix* nil)
         (*print-readably* t)
         (*print-right-margin* nil)
         (*read-base* 10)
         (*read-default-float-format* 'single-float)
         (*read-eval* t)
         (*read-suppress* nil)
         (*readtable* (copy-readtable nil)))
     ,@body))

(defvar *load-print* nil)
(defvar *load-verbose* nil)
(defvar *load-pathname* nil)
(defvar *load-truename* nil)
(defvar *compile-print* nil)
(defvar *compile-verbose* nil)
(defvar *compile-file-pathname* nil)
(defvar *compile-file-truename* nil)
(defvar *modules* nil)

;; `time` reports how long its form took on *trace-output*, after the
;; form's values are in hand.
(defmacro time (form)
  (let ((start (gensym "START")))
    `(let ((,start (get-internal-real-time)))
       (multiple-value-prog1 ,form
         (format *trace-output* "~&; Evaluation took ~,6F seconds of real time~%"
                 (/ (- (get-internal-real-time) ,start)
                    (float internal-time-units-per-second)))))))

;; `step` evaluates its form; there is no single stepper.
(defmacro step (form) form)

(defmacro with-compilation-unit ((&rest options) &body body)
  (declare (ignore options))
  `(progn ,@body))

;; `trace` wraps each named global function so each call and its values
;; are written to *trace-output*; `untrace` puts the function back. Each
;; returns the names, and with none given, those being traced.
(defvar *%traced* nil)

(defun %trace-function (name)
  (unless (assoc name *%traced* :test #'equal)
    (let ((original (fdefinition name)))
      (push (cons name original) *%traced*)
      (setf (fdefinition name)
            (lambda (&rest args)
              (format *trace-output* "~&; ~S called with ~S~%" name args)
              (let ((values (multiple-value-list (apply original args))))
                (format *trace-output* "~&; ~S returned ~{~S~^ ~}~%" name values)
                (values-list values))))))
  name)

(defun %untraced-fdefinition (name)
  (let ((entry (assoc name *%traced* :test #'equal)))
    (if entry (cdr entry) (fdefinition name))))

(defun %untrace-function (name)
  (let ((entry (assoc name *%traced* :test #'equal)))
    (when entry
      (setf (fdefinition name) (cdr entry))
      (setq *%traced* (remove entry *%traced*))))
  name)

(defmacro trace (&rest names)
  (if names
      `(mapcar #'%trace-function ',names)
      '(mapcar #'car *%traced*)))

(defmacro untrace (&rest names)
  (if names
      `(mapcar #'%untrace-function ',names)
      '(mapcar #'%untrace-function (mapcar #'car *%traced*))))

(export '(sleep psetf rotatef shiftf multiple-value-setq with-standard-io-syntax formatter assert compile proclaim
          disassemble define-symbol-macro
          write write-to-string
          lambda-list-keywords call-arguments-limit lambda-parameters-limit
          multiple-values-limit
          when unless cond and or prog1 prog2 case ecase ccase
          typecase etypecase ctypecase
          get-setf-expansion setf defsetf define-setf-expander
          push pop pushnew incf decf
          defstruct otherwise nth-value locally handler-bind handler-case identity
          with-hash-table-iterator with-open-file
          with-input-from-string with-output-to-string
          do-symbols do-external-symbols do-all-symbols defpackage
          deftype check-type pprint-logical-block))

(in-package "COMMON-LISP-USER")
