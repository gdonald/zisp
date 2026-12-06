;;;; Reading and writing whole sequences.

(in-package "COMMON-LISP")

(defun %open-element-type (type)
  "The element type a file holds TYPE in: a character type, or the
smallest (unsigned-byte n) or (signed-byte n) that TYPE is a subtype of."
  (cond ((member type '(character base-char :default)) type)
        ((member type '(unsigned-byte signed-byte)) (list type 8))
        ((and (consp type) (member (car type) '(unsigned-byte signed-byte))) type)
        ((subtypep type 'character) 'character)
        ((subtypep type 'integer)
         (loop for bits from 1 to 4096
               when (subtypep type (list 'unsigned-byte bits)) return (list 'unsigned-byte bits)
               when (subtypep type (list 'signed-byte bits)) return (list 'signed-byte bits)
               finally (error 'type-error :datum type :expected-type '(signed-byte 4096))))
        (t (error 'type-error :datum type :expected-type '(or (member character :default) integer)))))

(defun open (filespec &rest options &key (element-type 'character element-type-p) &allow-other-keys)
  (if element-type-p
      (apply #'%open filespec :element-type (%open-element-type element-type) options)
      (apply #'%open filespec options)))

(defun %character-stream-p (stream)
  (subtypep (stream-element-type stream) 'character))

(defun %check-sequence-bounds (start end)
  (unless (and (integerp start) (>= start 0))
    (error 'type-error :datum start :expected-type 'unsigned-byte))
  (unless (or (null end) (and (integerp end) (>= end 0)))
    (error 'type-error :datum end :expected-type '(or null unsigned-byte))))

(defun read-sequence (sequence stream &key (start 0) end)
  (%check-sequence-bounds start end)
  (let ((end (or end (length sequence)))
        (characters (%character-stream-p stream)))
    (do ((index start (1+ index)))
        ((>= index end) index)
      (let ((item (if characters (read-char stream nil :eof) (read-byte stream nil :eof))))
        (when (eq item :eof) (return index))
        (setf (elt sequence index) item)))))

(defun write-sequence (sequence stream &key (start 0) end)
  (%check-sequence-bounds start end)
  (let ((items (subseq sequence start end)))
    (if (%character-stream-p stream)
        (map nil (lambda (c) (write-char c stream)) items)
        (map nil (lambda (b) (write-byte b stream)) items))
    sequence))

(export '(open read-sequence write-sequence))

(in-package "COMMON-LISP-USER")
