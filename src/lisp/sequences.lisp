;; Sequence operations that work through length / elt / (setf elt), so one
;; definition covers lists, vectors and strings.

(in-package "COMMON-LISP")

(defun %seq-end (sequence end)
  (if end end (length sequence)))

(defun replace (target source &key (start1 0) end1 (start2 0) end2)
  (let* ((count (min (- (%seq-end target end1) start1)
                     (- (%seq-end source end2) start2))))
    (if (and (eq target source) (> start1 start2))
        (do ((index (1- count) (1- index)))
            ((< index 0) target)
          (setf (elt target (+ start1 index)) (elt source (+ start2 index))))
        (do ((index 0 (1+ index)))
            ((>= index count) target)
          (setf (elt target (+ start1 index)) (elt source (+ start2 index)))))))

(defun %check-bounds (sequence start end)
  (let ((length (length sequence)))
    (unless (and (integerp start) (<= 0 start length))
      (error 'type-error :datum start :expected-type `(integer 0 ,length)))
    (unless (or (null end) (and (integerp end) (<= start end length)))
      (error 'type-error :datum end :expected-type `(or null (integer ,start ,length))))))

(defun fill (sequence item &key (start 0) end)
  (%check-bounds sequence start end)
  (do ((index start (1+ index))
       (finish (%seq-end sequence end)))
      ((>= index finish) sequence)
    (setf (elt sequence index) item)))

(defun %vector-element-type (type)
  "The element type the vectors of TYPE are made with, or :unknown when
TYPE does not name one."
  (let ((head (if (consp type) (car type) type))
        (arguments (if (consp type) (cdr type) nil)))
    (cond ((eq head 'simple-vector) t)
          ((member head '(bit-vector simple-bit-vector)) 'bit)
          ((member head '(string simple-string)) 'character)
          ((member head '(base-string simple-base-string)) 'base-char)
          ((member head '(vector array simple-array))
           (if (or (null arguments) (eq (car arguments) '*)) t (car arguments)))
          ((eq head 'or)
           (let ((element-types
                   (mapcar (lambda (part)
                             (let ((element-type (%vector-element-type part)))
                               (if (eq element-type :unknown)
                                   :unknown
                                   (upgraded-array-element-type element-type))))
                           arguments)))
             (if (and element-types
                      (not (member :unknown element-types))
                      (every (lambda (element-type) (equal element-type (car element-types)))
                             element-types))
                 (car element-types)
                 :unknown)))
          ((eq head 'and)
           (dolist (part arguments :unknown)
             (let ((element-type (%vector-element-type part)))
               (unless (eq element-type :unknown) (return element-type)))))
          ((and (symbolp head) (get head '%deftype-expander))
           (%vector-element-type (funcall (get head '%deftype-expander) arguments)))
          (t :unknown))))

(defun %sequence-of-type (type elements &optional (length (length elements)) (contents-p t))
  "A sequence of TYPE, which may be a class, LENGTH long and holding the
list ELEMENTS when CONTENTS-P is true."
  (let* ((type (if (typep type 'class) (class-name type) type))
         (result
           (cond ((subtypep type 'list)
                  (if contents-p elements (make-list length)))
                 ((subtypep type 'vector)
                  (let ((element-type (%vector-element-type type)))
                    (when (eq element-type :unknown)
                      (error 'type-error :datum type :expected-type '(satisfies %vector-element-type)))
                    (setq element-type (upgraded-array-element-type element-type))
                    (if contents-p
                        (make-array length :element-type element-type :initial-contents elements)
                        (make-array length :element-type element-type))))
                 (t (error 'type-error :datum type :expected-type 'sequence)))))
    (unless (typep result type)
      (error 'type-error :datum result :expected-type type))
    result))

(defun make-sequence (type size &key (initial-element nil initial-element-p))
  (%check-count size)
  (%sequence-of-type type (and initial-element-p (make-list size :initial-element initial-element))
                     size initial-element-p))

(defun map-into (result-sequence function &rest sequences)
  (dolist (sequence (cons result-sequence sequences))
    (unless (typep sequence 'sequence)
      (error 'type-error :datum sequence :expected-type 'sequence)))
  (let ((count (if (listp result-sequence)
                   (length result-sequence)
                   (array-dimension result-sequence 0)))
        (walks (copy-list sequences))
        (target result-sequence))
    (dolist (sequence sequences)
      (setq count (min count (length sequence))))
    (dotimes (index count)
      (let ((arguments nil))
        (do ((walk walks (cdr walk)))
            ((null walk))
          (let ((sequence (car walk)))
            (if (listp sequence)
                (progn (setq arguments (cons (car sequence) arguments))
                       (setf (car walk) (cdr sequence)))
                (setq arguments (cons (aref sequence index) arguments)))))
        (let ((value (apply function (nreverse arguments))))
          (if (listp result-sequence)
              (progn (setf (car target) value)
                     (setq target (cdr target)))
              (setf (aref result-sequence index) value)))))
    (when (and (vectorp result-sequence) (array-has-fill-pointer-p result-sequence))
      (setf (fill-pointer result-sequence) count))
    result-sequence))

(defun substitute-if (new predicate sequence &key key (start 0) end count from-end)
  (let ((result (copy-seq sequence))
        (remaining (or count (length sequence))))
    (if from-end
        (do ((index (1- (%seq-end sequence end)) (1- index)))
            ((or (< index start) (<= remaining 0)) result)
          (when (funcall predicate (if key (funcall key (elt sequence index)) (elt sequence index)))
            (setf (elt result index) new)
            (setq remaining (1- remaining))))
        (do ((index start (1+ index))
             (finish (%seq-end sequence end)))
            ((or (>= index finish) (<= remaining 0)) result)
          (when (funcall predicate (if key (funcall key (elt sequence index)) (elt sequence index)))
            (setf (elt result index) new)
            (setq remaining (1- remaining)))))))

(defun substitute-if-not (new predicate sequence &key key (start 0) end count from-end)
  (substitute-if new (lambda (element) (not (funcall predicate element))) sequence
                 :key key :start start :end end :count count :from-end from-end))

(defun nsubstitute-if (new predicate sequence &key key (start 0) end count from-end)
  (replace sequence (substitute-if new predicate sequence
                                   :key key :start start :end end
                                   :count count :from-end from-end)))

(defun nsubstitute-if-not (new predicate sequence &key key (start 0) end count from-end)
  (nsubstitute-if new (lambda (element) (not (funcall predicate element))) sequence
                  :key key :start start :end end :count count :from-end from-end))

(defsetf subseq (sequence start &optional end) (new)
  `(progn (replace ,sequence ,new :start1 ,start :end1 ,end) ,new))

(defun constantly (value)
  (lambda (&rest arguments) (declare (ignore arguments)) value))

(defun complement (predicate)
  (lambda (&rest arguments) (not (apply predicate arguments))))

(defsetf readtable-case %set-readtable-case)

(export '(replace fill make-sequence map-into
          substitute-if substitute-if-not nsubstitute-if nsubstitute-if-not
          constantly complement))

(in-package "COMMON-LISP-USER")
