;;; Symbols, packages as collections of symbols, and the binding forms
;;; built on block, let and tagbody.

(in-package "COMMON-LISP")

(defun set (symbol value)
  (setf (symbol-value symbol) value))

(defun remprop (symbol indicator)
  (let ((plist (symbol-plist symbol)))
    (cond ((null plist) nil)
          ((eq (car plist) indicator)
           (setf (symbol-plist symbol) (cddr plist))
           t)
          (t (do ((tail plist (cddr tail)))
                 ((null (cddr tail)) nil)
               (when (eq (caddr tail) indicator)
                 (setf (cddr tail) (cddddr tail))
                 (return t)))))))

(defun copy-symbol (symbol &optional copy-properties)
  (check-type symbol symbol)
  (let ((copy (make-symbol (symbol-name symbol))))
    (when copy-properties
      (when (boundp symbol) (setf (symbol-value copy) (symbol-value symbol)))
      (when (fboundp symbol) (setf (symbol-function copy) (symbol-function symbol)))
      (setf (symbol-plist copy) (copy-list (symbol-plist symbol))))
    copy))

(defmacro prog (bindings &body body)
  `(block nil
     (let ,bindings
       ,@(%leading-declares body)
       (tagbody ,@(%strip-declares body)))))

(defmacro prog* (bindings &body body)
  `(block nil
     (let* ,bindings
       ,@(%leading-declares body)
       (tagbody ,@(%strip-declares body)))))

;;; --- packages ---

(define-condition %simple-package-error (simple-error package-error) ())

(defun %package-conflict (package report control &rest arguments)
  "Signal a package-error with a continue restart that REPORT describes,
and return nil when it is taken."
  (restart-case (error '%simple-package-error :package package
                       :format-control control :format-arguments arguments)
    (continue ()
      :report (lambda (stream) (write-string report stream))
      nil)))

(defun %the-package (designator)
  (or (find-package designator)
      (error 'package-error :package designator)))

(defun make-package (name &key nicknames (use nil))
  (let ((existing (find-package (string name))))
    (when existing
      (%package-conflict existing "Return the existing package."
                         "A package named ~A already exists." (string name))
      (return-from make-package existing)))
  (let ((kept nil))
    (dolist (nickname nicknames)
      (if (find-package (string nickname))
          (%package-conflict (find-package (string nickname)) "Leave the nickname out."
                             "A package named ~A already exists." (string nickname))
          (push nickname kept)))
    (%make-package name :nicknames (nreverse kept) :use use)))

(defun delete-package (package)
  (let ((found (find-package package)))
    (cond ((null found)
           (%package-conflict package "Return NIL."
                              "There is no package named ~A." package)
           nil)
          ((null (package-name found)) nil)
          (t
           (when (package-used-by-list found)
             (%package-conflict found "Have the packages that use it stop using it, and delete it."
                                "~A is used by ~{~A~^, ~}." (package-name found)
                                (mapcar #'package-name (package-used-by-list found)))
             (dolist (user (package-used-by-list found))
               (unuse-package found user)))
           (%delete-package found)))))

(defun import (symbols &optional (package *package*))
  (let ((package (%the-package package)))
    (dolist (symbol (if (listp symbols) symbols (list symbols)))
      (multiple-value-bind (found status) (find-symbol (symbol-name symbol) package)
        (if (and status (not (eq found symbol)))
            (%package-conflict package "Leave the symbol out."
                               "Importing ~S into ~A conflicts with ~S."
                               symbol (package-name package) found)
            (%import (list symbol) package)))))
  t)

(defvar *%package-documentation* (make-hash-table :test 'eq))

(defmethod documentation ((x package) doc-type)
  (declare (ignore doc-type))
  (values (gethash x *%package-documentation*)))
(defmethod (setf documentation) (new-value (x package) doc-type)
  (declare (ignore doc-type))
  (setf (gethash x *%package-documentation*) new-value))

(defun %defpackage-names (option)
  (mapcar #'string (cdr option)))

(defun %defpackage-check-disjoint (&rest name-lists)
  "A program-error when a name appears in more than one of NAME-LISTS."
  (do ((lists name-lists (cdr lists)))
      ((null lists))
    (dolist (other (cdr lists))
      (when (intersection (car lists) other :test #'string=)
        (error 'program-error)))))

(defmacro defpackage (name &rest options)
  (let ((nicknames nil) (documentation nil) (use nil) (shadows nil)
        (shadowing-imports nil) (imports nil) (interns nil) (exports nil)
        (seen nil))
    (dolist (option options)
      (unless (consp option) (error 'program-error))
      (let ((key (car option)))
        (when (and (member key '(:size :documentation)) (member key seen))
          (error 'program-error))
        (push key seen)
        (case key
          (:nicknames (setq nicknames (append nicknames (%defpackage-names option))))
          (:documentation (setq documentation (cadr option)))
          (:size nil)
          (:use (setq use (append use (%defpackage-names option))))
          (:shadow (setq shadows (append shadows (%defpackage-names option))))
          (:shadowing-import-from
           (setq shadowing-imports
                 (append shadowing-imports (list (%defpackage-names option)))))
          (:import-from
           (setq imports (append imports (list (%defpackage-names option)))))
          (:intern (setq interns (append interns (%defpackage-names option))))
          (:export (setq exports (append exports (%defpackage-names option))))
          (t (error 'program-error)))))
    (%defpackage-check-disjoint shadows (mapcan #'cdr (copy-tree shadowing-imports))
                                (mapcan #'cdr (copy-tree imports)) interns)
    (%defpackage-check-disjoint interns exports)
    `(%define-package ,(string name) ',nicknames ',documentation ',use ',shadows
                      ',shadowing-imports ',imports ',interns ',exports)))

(defun %defpackage-symbol (from name)
  "The symbol NAME names in FROM, and whether there is one, which after a
continued error there is not."
  (multiple-value-bind (symbol status) (find-symbol name from)
    (if status
        (values symbol t)
        (progn
          (%package-conflict (%the-package from) "Leave the symbol out."
                             "There is no symbol named ~A in ~A." name from)
          (values nil nil)))))

(defun %define-package (name nicknames documentation use shadows
                        shadowing-imports imports interns exports)
  "Carry out a defpackage in the order CLHS gives: shadow and
shadowing-import, use, import and intern, export."
  (let ((package (find-package name)))
    (if package
        (%add-nicknames nicknames package)
        (setq package (make-package name :nicknames nicknames :use nil)))
    (when documentation (setf (documentation package t) documentation))
    (shadow shadows package)
    (dolist (entry shadowing-imports)
      (dolist (symbol-name (cdr entry))
        (multiple-value-bind (symbol found) (%defpackage-symbol (car entry) symbol-name)
          (when found (shadowing-import (list symbol) package)))))
    (use-package use package)
    (dolist (entry imports)
      (dolist (symbol-name (cdr entry))
        (multiple-value-bind (symbol found) (%defpackage-symbol (car entry) symbol-name)
          (when found (import (list symbol) package)))))
    (dolist (symbol-name interns) (intern symbol-name package))
    (dolist (symbol-name exports) (export (list (intern symbol-name package)) package))
    package))

(defun find-all-symbols (string)
  (let ((name (string string))
        (found nil))
    (dolist (package (list-all-packages) found)
      (multiple-value-bind (symbol status) (find-symbol name package)
        (when (and status (not (eq status :inherited)))
          (pushnew symbol found))))))

;; Each entry is (symbol status package), gathered when the iterator is
;; made, and the box holds the ones not handed out yet.
(defun %package-iterator-entries (packages symbol-types)
  (let ((entries nil))
    (dolist (designator (if (listp packages) packages (list packages)))
      (let ((package (or (find-package designator)
                         (error 'package-error :package designator))))
        (do-symbols (symbol package)
          (multiple-value-bind (found status) (find-symbol (symbol-name symbol) package)
            (when (and (eq found symbol) (member status symbol-types))
              (pushnew (list symbol status package) entries :test #'equal))))))
    (list (nreverse entries))))

(defun %package-iterator-next (box)
  (let ((entry (pop (car box))))
    (if entry
        (values t (first entry) (second entry) (third entry))
        nil)))

(defmacro with-package-iterator ((name package-list &rest symbol-types) &body body)
  (when (null symbol-types)
    (error 'program-error))
  (dolist (type symbol-types)
    (unless (member type '(:internal :external :inherited))
      (error 'program-error)))
  (let ((box (gensym "ENTRIES")))
    `(let ((,box (%package-iterator-entries ,package-list ',symbol-types)))
       (macrolet ((,name () '(%package-iterator-next ,box)))
         ,@body))))

(defmacro define-modify-macro (name lambda-list function &optional documentation)
  (let ((place (gensym "PLACE"))
        (environment (gensym "ENVIRONMENT"))
        (temps (gensym "TEMPS"))
        (forms (gensym "FORMS"))
        (stores (gensym "STORES"))
        (store-form (gensym "STORE-FORM"))
        (access-form (gensym "ACCESS-FORM"))
        (arguments nil)
        (rest nil))
    (do ((tail lambda-list (cdr tail)))
        ((null tail))
      (let ((item (car tail)))
        (cond ((eq item '&optional))
              ((eq item '&rest) (setq rest (cadr tail)) (setq tail (cdr tail)))
              (t (push (if (consp item) (car item) item) arguments)))))
    `(defmacro ,name (,place ,@lambda-list &environment ,environment)
       ,@(when documentation (list documentation))
       (multiple-value-bind (,temps ,forms ,stores ,store-form ,access-form)
           (get-setf-expansion ,place ,environment)
         (list 'let* (mapcar #'list ,temps ,forms)
               (list 'multiple-value-bind ,stores
                     (append (list ',function ,access-form) (list ,@(nreverse arguments)) ,rest)
                     ,store-form))))))

(in-package "COMMON-LISP-USER")
