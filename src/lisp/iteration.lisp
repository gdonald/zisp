;; Iteration macros, loaded after the boot prelude: psetq and the do family.
;; They expand into block / tagbody / go, so nothing here needs a native
;; iteration primitive.

(in-package "COMMON-LISP")

(defun %pairs (plist)
  (if (null plist)
      nil
      (cons (list (car plist) (cadr plist)) (%pairs (cddr plist)))))

(defun %leading-declares (body)
  (if (and (consp (car body)) (eq (caar body) 'declare))
      (cons (car body) (%leading-declares (cdr body)))
      nil))

(defun %strip-declares (body)
  (if (and (consp (car body)) (eq (caar body) 'declare))
      (%strip-declares (cdr body))
      body))

(defmacro psetq (&environment env &rest pairs)
  (if (%assigns-symbol-macro-p pairs env)
      `(psetf ,@pairs)
      (%psetq-variables pairs)))

(defun %assigns-symbol-macro-p (pairs env)
  (and pairs
       (or (nth-value 1 (macroexpand-1 (car pairs) env))
           (%assigns-symbol-macro-p (cddr pairs) env))))

(defun %psetq-variables (pairs)
  (let* ((assignments (%pairs pairs))
         (temps (mapcar (lambda (assignment) (gensym)) assignments)))
    `(let ,(mapcar #'list temps (mapcar #'cadr assignments))
       ,@(mapcar (lambda (assignment temp) (list 'setq (car assignment) temp))
                 assignments temps)
       nil)))

(defun %do-binding (spec)
  (if (symbolp spec)
      (list spec nil)
      (list (car spec) (cadr spec))))

(defun %do-steps (specs)
  (if (null specs)
      nil
      (let ((spec (car specs))
            (rest (%do-steps (cdr specs))))
        (if (and (consp spec) (cddr spec))
            (cons (car spec) (cons (caddr spec) rest))
            rest))))

(defun %expand-do (varlist endlist body binder setter)
  (let ((top (gensym "TOP"))
        (steps (%do-steps varlist)))
    `(block nil
       (,binder ,(mapcar #'%do-binding varlist)
         ,@(%leading-declares body)
         (tagbody
            ,top
            (if ,(car endlist) (return (progn ,@(cdr endlist))))
            ,@(%strip-declares body)
            ,@(if steps (list (cons setter steps)) nil)
            (go ,top))))))

(defmacro do (varlist endlist &body body)
  (%expand-do varlist endlist body 'let 'psetq))

(defmacro do* (varlist endlist &body body)
  (%expand-do varlist endlist body 'let* 'setq))

(defmacro dolist ((var list &optional result) &body body)
  (let ((remaining (gensym "REST"))
        (top (gensym "TOP"))
        (done (gensym "DONE")))
    `(block nil
       (let ((,remaining ,list) (,var nil))
         ,@(%leading-declares body)
         (tagbody
            ,top
            (if (endp ,remaining) (go ,done))
            (setq ,var (car ,remaining))
            ,@(%strip-declares body)
            (setq ,remaining (cdr ,remaining))
            (go ,top)
            ,done
            (setq ,var nil))
         ,result))))

(defmacro dotimes ((var count &optional result) &body body)
  (let ((limit (gensym "LIMIT"))
        (top (gensym "TOP"))
        (done (gensym "DONE")))
    `(block nil
       (let ((,limit ,count) (,var 0))
         ,@(%leading-declares body)
         (tagbody
            ,top
            (if (>= ,var ,limit) (go ,done))
            ,@(%strip-declares body)
            (setq ,var (1+ ,var))
            (go ,top)
            ,done)
         ,result))))

(export '(psetq do do* dolist dotimes))

(defmacro ext::dohash ((key value table &optional result) &body body)
  "Run BODY once for each entry of TABLE with KEY and VALUE bound to it,
inside a block named nil, and return RESULT."
  `(block nil
     (maphash (lambda (,key ,value)
                (declare (ignorable ,key ,value))
                ,@body)
              ,table)
     (let ((,key nil) (,value nil))
       (declare (ignorable ,key ,value))
       ,result)))

(export 'ext::dohash "EXTENSIONS")

(in-package "COMMON-LISP-USER")
