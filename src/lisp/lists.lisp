;; Conses, lists, plists, alists and the set operations over them, plus the
;; sequence predicates that take a test/key pair.

(in-package "COMMON-LISP")

(defun %key-of (key element)
  (if key (funcall key element) element))

(defun %test-satisfied (item element test test-not key)
  (let ((value (%key-of key element)))
    (if test-not
        (not (funcall test-not item value))
        (funcall (or test #'eql) item value))))

(defun %check-list (object)
  (unless (listp object)
    (error 'type-error :datum object :expected-type 'list)))

(defun %check-count (object)
  (unless (typep object 'unsigned-byte)
    (error 'type-error :datum object :expected-type 'unsigned-byte)))

(defun %check-alist-entry (entry)
  (unless (listp entry)
    (error 'type-error :datum entry :expected-type 'list)))

(defun rest (list) (cdr list))

(defun copy-list (list)
  (if (atom list)
      list
      (let ((head (cons (car list) nil)))
        (let ((tail head)
              (remaining (cdr list)))
          (tagbody
             next
             (when (atom remaining)
               (rplacd tail remaining)
               (go done))
             (let ((cell (cons (car remaining) nil)))
               (rplacd tail cell)
               (setq tail cell))
             (setq remaining (cdr remaining))
             (go next)
             done)
          head))))

(defun copy-tree (tree)
  (if (consp tree)
      (cons (copy-tree (car tree)) (copy-tree (cdr tree)))
      tree))

(defun copy-alist (alist)
  (mapcar (lambda (entry) (if (consp entry) (cons (car entry) (cdr entry)) entry))
          alist))

(defun list-length (list)
  (do ((slow list (cdr slow))
       (fast list (cddr fast))
       (count 0 (+ count 2)))
      (nil)
    (when (endp fast) (return count))
    (when (endp (cdr fast)) (return (1+ count)))
    (when (and (eq slow fast) (> count 0)) (return nil))))

(defun %cons-count (list)
  (let ((length 0))
    (do ((walk list (cdr walk)))
        ((atom walk) length)
      (setq length (1+ length)))))

(defun last (list &optional (n 1))
  (%check-list list)
  (%check-count n)
  (let ((length (%cons-count list)))
    (nthcdr (if (< n length) (- length n) 0) list)))

(defun butlast (list &optional (n 1))
  (%check-list list)
  (%check-count n)
  (let ((result nil))
    (do ((walk list (cdr walk))
         (remaining (- (%cons-count list) n) (1- remaining)))
        ((<= remaining 0) (nreverse result))
      (setq result (cons (car walk) result)))))

(defun nbutlast (list &optional (n 1))
  (%check-list list)
  (%check-count n)
  (let ((kept (- (%cons-count list) n)))
    (if (<= kept 0)
        nil
        (progn (rplacd (nthcdr (1- kept) list) nil) list))))

(defun make-list (size &key initial-element)
  (%check-count size)
  (let ((result nil))
    (dotimes (index size result)
      (setq result (cons initial-element result)))))

(defun nconc (&rest lists)
  (let ((result nil)
        (tail nil))
    (dolist (list lists result)
      (unless (null list)
        (if (null result)
            (setq result list)
            (rplacd (last tail) list))
        (setq tail list)))))

(defun revappend (list tail)
  (dolist (element list tail)
    (setq tail (cons element tail))))

(defun nreconc (list tail)
  (revappend list tail))

(defun ldiff (list sublist)
  (%check-list list)
  (let ((result nil))
    (do ((walk list (cdr walk)))
        ((or (atom walk) (eql walk sublist))
         (if (eql walk sublist)
             (nreverse result)
             (nreconc result walk)))
      (setq result (cons (car walk) result)))))

(defun tailp (object list)
  (do ((walk list (cdr walk)))
      ((atom walk) (eql walk object))
    (when (eql walk object) (return t))))

(defun getf (plist indicator &optional default)
  (do ((walk plist (cddr walk)))
      ((null walk) default)
    (when (eq (car walk) indicator) (return (cadr walk)))))

(defun %putf (plist indicator value)
  "PLIST with INDICATOR's entry set to VALUE: changed in place where it has
one, and with the entry added at the front where it does not."
  (do ((walk plist (cddr walk)))
      ((null walk) (list* indicator value plist))
    (when (eq (car walk) indicator)
      (rplaca (cdr walk) value)
      (return plist))))

(define-setf-expander getf (place indicator &optional default &environment environment)
  (multiple-value-bind (temps vals stores store-form access-form)
      (get-setf-expansion place environment)
    (let ((indicator-temp (gensym "INDICATOR"))
          (default-temp (gensym "DEFAULT"))
          (store (gensym "NEW")))
      (values (append temps (list indicator-temp default-temp))
              (append vals (list indicator default))
              (list store)
              `(let ((,(car stores) (%putf ,access-form ,indicator-temp ,store)))
                 ,store-form
                 ,store)
              `(getf ,access-form ,indicator-temp ,default-temp)))))

(defun get-properties (plist indicators)
  (do ((walk plist (cddr walk)))
      ((null walk) (values nil nil nil))
    (when (member (car walk) indicators :test #'eq)
      (return (values (car walk) (cadr walk) walk)))))

(defun %remf-plist (plist indicator)
  (cond ((null plist) nil)
        ((eq (car plist) indicator) (cddr plist))
        (t (cons (car plist)
                 (cons (cadr plist) (%remf-plist (cddr plist) indicator))))))

(defmacro remf (place indicator &environment environment)
  (multiple-value-bind (temps vals stores store-form access-form)
      (get-setf-expansion place environment)
    (let ((key (gensym "KEY"))
          (old (gensym "OLD")))
      `(let* (,@(mapcar #'list temps vals)
              (,key ,indicator)
              (,old ,access-form))
         (if (eq (getf ,old ,key %remf-missing) %remf-missing)
             nil
             (let ((,(car stores) (%remf-plist ,old ,key)))
               ,store-form
               t))))))

(defvar %remf-missing (list :missing))

(defun acons (key datum alist)
  (cons (cons key datum) alist))

(defun pairlis (keys data &optional alist)
  (do ((remaining-keys keys (cdr remaining-keys))
       (remaining-data data (cdr remaining-data)))
      ((null remaining-keys) alist)
    (setq alist (acons (car remaining-keys) (car remaining-data) alist))))

(defun member-if (predicate list &key key)
  (do ((walk list (cdr walk)))
      ((endp walk) nil)
    (when (funcall predicate (%key-of key (car walk))) (return walk))))

(defun member-if-not (predicate list &key key)
  (member-if (lambda (element) (not (funcall predicate element))) list :key key))

(defun %find-entry (alist accessor predicate)
  (do ((walk alist (cdr walk)))
      ((endp walk) nil)
    (let ((entry (car walk)))
      (%check-alist-entry entry)
      (when (and entry (funcall predicate (funcall accessor entry)))
        (return entry)))))

(defun assoc-if (predicate alist &key key)
  (%find-entry alist #'car (lambda (value) (funcall predicate (%key-of key value)))))

(defun assoc-if-not (predicate alist &key key)
  (assoc-if (lambda (element) (not (funcall predicate element))) alist :key key))

(defun rassoc (item alist &key test test-not key)
  (%find-entry alist #'cdr (lambda (value) (%test-satisfied item value test test-not key))))

(defun rassoc-if (predicate alist &key key)
  (%find-entry alist #'cdr (lambda (value) (funcall predicate (%key-of key value)))))

(defun rassoc-if-not (predicate alist &key key)
  (rassoc-if (lambda (element) (not (funcall predicate element))) alist :key key))

(defun adjoin (item list &key test test-not key)
  (%check-list list)
  (let ((probe (%key-of key item)))
    (if (cond (test (member probe list :test test :key key))
              (test-not (member probe list :test-not test-not :key key))
              (t (member probe list :key key)))
        list
        (cons item list))))

(defun %member-under (item list test test-not key)
  (dolist (element list nil)
    (when (%test-satisfied (%key-of key item) element test test-not key)
      (return t))))

(defun %member-from-second (element list test test-not key)
  "Whether ELEMENT of the second list matches an element of LIST, the
first, with the test given its arguments in the order of the lists."
  (let ((element-key (%key-of key element)))
    (dolist (first-element list nil)
      (let ((first-key (%key-of key first-element)))
        (when (if test-not
                  (not (funcall test-not first-key element-key))
                  (funcall (or test #'eql) first-key element-key))
          (return t))))))

(defun %check-lists (list1 list2)
  (%check-list list1)
  (%check-list list2))

(defun union (list1 list2 &key test test-not key)
  (%check-lists list1 list2)
  (let ((result list2))
    (dolist (element list1 result)
      (unless (%member-under element list2 test test-not key)
        (setq result (cons element result))))))

(defun nunion (list1 list2 &key test test-not key)
  (union list1 list2 :test test :test-not test-not :key key))

(defun intersection (list1 list2 &key test test-not key)
  (%check-lists list1 list2)
  (let ((result nil))
    (dolist (element list1 result)
      (when (%member-under element list2 test test-not key)
        (setq result (cons element result))))))

(defun nintersection (list1 list2 &key test test-not key)
  (intersection list1 list2 :test test :test-not test-not :key key))

(defun set-difference (list1 list2 &key test test-not key)
  (%check-lists list1 list2)
  (let ((result nil))
    (dolist (element list1 result)
      (unless (%member-under element list2 test test-not key)
        (setq result (cons element result))))))

(defun nset-difference (list1 list2 &key test test-not key)
  (set-difference list1 list2 :test test :test-not test-not :key key))

(defun set-exclusive-or (list1 list2 &key test test-not key)
  (%check-lists list1 list2)
  (let ((result nil))
    (dolist (element list1)
      (unless (%member-under element list2 test test-not key)
        (setq result (cons element result))))
    (dolist (element list2 result)
      (unless (%member-from-second element list1 test test-not key)
        (setq result (cons element result))))))

(defun nset-exclusive-or (list1 list2 &key test test-not key)
  (set-exclusive-or list1 list2 :test test :test-not test-not :key key))

(defun subsetp (list1 list2 &key test test-not key)
  (%check-lists list1 list2)
  (dolist (element list1 t)
    (unless (%member-under element list2 test test-not key)
      (return nil))))

(defun maplist (function list &rest more-lists)
  (let ((result nil)
        (walks (cons list more-lists)))
    (tagbody
       next
       (when (%some-atom walks) (go done))
       (setq result (cons (apply function walks) result))
       (setq walks (mapcar #'cdr walks))
       (go next)
       done)
    (nreverse result)))

(defun mapl (function list &rest more-lists)
  (apply #'maplist function list more-lists)
  list)

(defun mapcon (function list &rest more-lists)
  (apply #'nconc (apply #'maplist function list more-lists)))

(defun %some-atom (lists)
  (dolist (list lists nil)
    (when (endp list) (return t))))

(defun tree-equal (tree1 tree2 &key test test-not)
  (if (or (consp tree1) (consp tree2))
      (and (consp tree1)
           (consp tree2)
           (tree-equal (car tree1) (car tree2) :test test :test-not test-not)
           (tree-equal (cdr tree1) (cdr tree2) :test test :test-not test-not))
      (if (%test-satisfied tree1 tree2 test test-not nil) t nil)))

(defun subst (new old tree &key test test-not key)
  (cond ((%test-satisfied old tree test test-not key) new)
        ((consp tree)
         (cons (subst new old (car tree) :test test :test-not test-not :key key)
               (subst new old (cdr tree) :test test :test-not test-not :key key)))
        (t tree)))

(defun nsubst-if (new predicate tree &key key)
  (cond ((funcall predicate (%key-of key tree)) new)
        ((consp tree)
         (setf (car tree) (nsubst-if new predicate (car tree) :key key)
               (cdr tree) (nsubst-if new predicate (cdr tree) :key key))
         tree)
        (t tree)))

(defun nsubst-if-not (new predicate tree &key key)
  (nsubst-if new (lambda (element) (not (funcall predicate element))) tree :key key))

(defun nsubst (new old tree &key test test-not key)
  (nsubst-if new (lambda (element) (%test-satisfied old element test test-not nil)) tree :key key))

(defun subst-if (new predicate tree &key key)
  (cond ((funcall predicate (%key-of key tree)) new)
        ((consp tree)
         (cons (subst-if new predicate (car tree) :key key)
               (subst-if new predicate (cdr tree) :key key)))
        (t tree)))

(defun subst-if-not (new predicate tree &key key)
  (subst-if new (lambda (element) (not (funcall predicate element))) tree :key key))

(defun %sublis-hit (alist value test test-not)
  (dolist (entry alist nil)
    (when (and (consp entry)
               (if test-not
                   (not (funcall test-not value (car entry)))
                   (funcall (or test #'eql) value (car entry))))
      (return entry))))

(defun sublis (alist tree &key test test-not key)
  (let ((hit (%sublis-hit alist (%key-of key tree) test test-not)))
    (cond (hit (cdr hit))
          ((consp tree)
           (cons (sublis alist (car tree) :test test :test-not test-not :key key)
                 (sublis alist (cdr tree) :test test :test-not test-not :key key)))
          (t tree))))

(defun nsublis (alist tree &key test test-not key)
  (sublis alist tree :test test :test-not test-not :key key))

(defun %as-list (sequence)
  (if (listp sequence) sequence (coerce sequence 'list)))

(defun %check-function-designator (object)
  (unless (or (functionp object) (symbolp object))
    (error 'type-error :datum object :expected-type '(or function symbol))))

(defun %mapping-sequences (predicate sequences)
  "The sequences a mapping predicate like `some` walks, as lists, after
checking the predicate is a function designator and each one a sequence."
  (%check-function-designator predicate)
  (mapcar (lambda (sequence)
            (unless (typep sequence 'sequence)
              (error 'type-error :datum sequence :expected-type 'sequence))
            (when (and (consp sequence) (cdr (last sequence)))
              (error 'type-error :datum (cdr (last sequence)) :expected-type 'list))
            (%as-list sequence))
          sequences))

(defun some (predicate sequence &rest more-sequences)
  (let ((walks (%mapping-sequences predicate (cons sequence more-sequences)))
        (result nil))
    (tagbody
       next
       (when (%some-atom walks) (go done))
       (setq result (apply predicate (mapcar #'car walks)))
       (when result (go done))
       (setq walks (mapcar #'cdr walks))
       (go next)
       done)
    result))

(defun every (predicate sequence &rest more-sequences)
  (%check-function-designator predicate)
  (not (apply #'some
              (lambda (&rest arguments) (not (apply predicate arguments)))
              sequence more-sequences)))

(defun notany (predicate sequence &rest more-sequences)
  (not (apply #'some predicate sequence more-sequences)))

(defun notevery (predicate sequence &rest more-sequences)
  (not (apply #'every predicate sequence more-sequences)))

(defun remove-duplicates (sequence &key test test-not key from-end (start 0) end)
  (let ((elements (%as-list (subseq sequence start end)))
        (kept nil))
    (do ((walk elements (cdr walk)))
        ((endp walk))
      (unless (%member-under (car walk) (if from-end kept (cdr walk))
                             test test-not key)
        (setq kept (cons (car walk) kept))))
    (let ((result (append (%as-list (subseq sequence 0 start))
                          (nreverse kept)
                          (if end (%as-list (subseq sequence end)) nil))))
      (cond ((listp sequence) result)
            ((stringp sequence) (coerce result 'string))
            (t (coerce result 'vector))))))

(defun delete-duplicates (sequence &key test test-not key from-end (start 0) end)
  (remove-duplicates sequence :test test :test-not test-not :key key
                     :from-end from-end :start start :end end))

(export '(rest copy-list copy-tree copy-alist list-length last butlast nbutlast
          make-list nconc revappend nreconc ldiff tailp getf get-properties remf
          acons pairlis member-if member-if-not assoc-if assoc-if-not
          rassoc rassoc-if rassoc-if-not adjoin
          union nunion intersection nintersection set-difference nset-difference
          set-exclusive-or nset-exclusive-or subsetp
          maplist mapl mapcon tree-equal subst nsubst subst-if subst-if-not
          sublis nsublis some every notany notevery
          remove-duplicates delete-duplicates))

(in-package "COMMON-LISP-USER")
