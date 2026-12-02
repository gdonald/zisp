;; Worst-case fragmentation and coalescing in the tenured space.
;;
;; Ten thousand objects of four different sizes are allocated and every
;; other one kept, so the first collection copies five thousand survivors
;; out of the nursery and they sit side by side. Dropping every other one
;; of those puts a dead object between every pair of live ones, which is
;; the worst case for the sweep: nothing can merge. Once the rest are
;; dropped as well, every run of dead objects has to come back as a
;; single free block.
;;
;; Each top-level form is self-checking and evaluates to T.

(progn
  (defstruct gc-a x)
  (defstruct gc-b x y)
  (defstruct gc-c x y z)
  (defstruct gc-d x y z w)
  t)

(progn
  (defun gc-make (i)
    (if (= (mod i 4) 0)
        (make-gc-a :x i)
        (if (= (mod i 4) 1)
            (make-gc-b :x i :y i)
            (if (= (mod i 4) 2)
                (make-gc-c :x i :y i :z i)
                (make-gc-d :x i :y i :z i :w i)))))
  (defun gc-build (i limit kept)
    (if (< i limit)
        (gc-build (+ i 1)
                  limit
                  (if (= 0 (mod i 2))
                      (cons (gc-make i) kept)
                      (progn (gc-make i) kept)))
        kept))
  t)

(progn
  (defun room-get (key plist)
    (if (null plist)
        nil
        (if (eq (car plist) key)
            (car (cdr plist))
            (room-get key (cdr (cdr plist))))))
  (defun room-value (key) (room-get key (room)))
  t)

;; Tenure the definitions first, so none of them is promoted between two
;; survivors.
(gc)

(progn
  (defparameter *gc-survivors* (gc-build 0 10000 nil))
  (= (length *gc-survivors*) 5000))

(gc)

;; The survivors came through the copy whole.
(= (gc-c-x (car *gc-survivors*)) 9998)

;; They are tenured now, and the nursery is back to nothing.
(< (room-value :nursery-bytes) 4096)

;; Drop every other one, so a dead object sits between every pair of
;; live ones.
(progn
  (defun gc-thin (cells keep kept)
    (if (null cells)
        kept
        (gc-thin (cdr cells)
                 (not keep)
                 (if keep (cons (car cells) kept) kept))))
  (setq *gc-survivors* (gc-thin *gc-survivors* t nil))
  (= (length *gc-survivors*) 2500))

(gc)

;; Nothing could merge, so the free blocks are many.
(progn
  (defparameter *gc-interleaved-blocks* (room-value :free-blocks))
  (> *gc-interleaved-blocks* 100))

(progn (setq *gc-survivors* nil) (gc))

;; With the survivors gone, the runs between what the heap still holds
;; merge, and the free blocks are far fewer.
(<= (room-value :free-blocks) (floor *gc-interleaved-blocks* 10))

;; What is left is a handful of large blocks rather than many small
;; ones, which is what merging the runs bought.
(> (room-value :free-bytes) (* 1000 (room-value :free-blocks)))

;; The reclaimed space is handed out again rather than the heap growing.
(progn
  (defparameter *gc-regions-before* (room-value :regions))
  (defparameter *gc-survivors* (gc-build 0 10000 nil))
  (gc)
  (<= (room-value :regions) *gc-regions-before*))
