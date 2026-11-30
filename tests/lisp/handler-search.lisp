;; How a signal finds its handler: which one runs, in what order, what a
;; handler that declines leaves behind, and what a handler that signals
;; something else can reach.

(progn
  (define-condition search-parent (error) ())
  (define-condition search-child (search-parent) ())
  (define-condition search-other (error) ())
  (define-condition search-notice (condition) ())
  (defvar *trace* nil)
  (defun note (tag) (setq *trace* (cons tag *trace*)) nil)
  ;; The absorbing handler is outermost, so every cluster the body sets
  ;; up is offered the condition before this one unwinds.
  (defun tracing (thunk)
    (setq *trace* nil)
    (handler-case (funcall thunk) (error (c) (declare (ignore c)) nil))
    (reverse *trace*))
  t)

;; A nested `handler-bind` offers the condition to the innermost cluster
;; first, and a handler that returns lets the search carry on outward.
(equal (tracing
        (lambda ()
          (handler-bind ((search-parent (lambda (c) (declare (ignore c)) (note :outer))))
            (handler-bind ((search-parent (lambda (c) (declare (ignore c)) (note :inner))))
              (error 'search-child)))))
       '(:inner :outer))

;; Only the clusters whose type matches are offered the condition.
(equal (tracing
        (lambda ()
          (handler-bind ((search-other (lambda (c) (declare (ignore c)) (note :other))))
            (handler-bind ((search-parent (lambda (c) (declare (ignore c)) (note :parent))))
              (error 'search-child)))))
       '(:parent))

;; One cluster may bind several types, and each matching entry runs in
;; the order the cluster lists them.
(equal (tracing
        (lambda ()
          (handler-bind ((search-child (lambda (c) (declare (ignore c)) (note :child)))
                         (search-parent (lambda (c) (declare (ignore c)) (note :parent))))
            (error 'search-child))))
       '(:child :parent))

;; A handler that leaves through a non-local exit stops the search.
(equal (tracing
        (lambda ()
          (block done
            (handler-bind ((search-parent (lambda (c) (declare (ignore c)) (note :outer))))
              (handler-bind ((search-parent (lambda (c)
                                              (declare (ignore c))
                                              (note :inner)
                                              (return-from done nil))))
                (error 'search-child))))))
       '(:inner))

;; A `handler-case` inside a `handler-bind` is the more recent handler,
;; so it takes the condition and unwinds before the outer one is offered
;; it at all.
(equal (tracing
        (lambda ()
          (handler-bind ((search-parent (lambda (c) (declare (ignore c)) (note :bind))))
            (handler-case (error 'search-child)
              (search-parent (c) (declare (ignore c)) (note :case))))))
       '(:case))

;; A `handler-bind` inside a `handler-case` sees the condition first.
(equal (tracing
        (lambda ()
          (handler-case
              (handler-bind ((search-parent (lambda (c) (declare (ignore c)) (note :bind))))
                (error 'search-child))
            (search-parent (c) (declare (ignore c)) (note :case)))))
       '(:bind :case))

;; A handler that signals something else searches from where it was
;; bound, so the cluster it belongs to cannot answer its own signal.
(equal (tracing
        (lambda ()
          (handler-bind ((search-other (lambda (c) (declare (ignore c)) (note :outer-other))))
            (handler-bind ((search-parent (lambda (c)
                                            (declare (ignore c))
                                            (note :parent)
                                            (signal 'search-other)))
                           (search-other (lambda (c) (declare (ignore c)) (note :same-cluster))))
              (error 'search-child)))))
       '(:parent :outer-other))

;; The innermost `handler-case` whose clause matches is the one that runs.
(eq (handler-case
        (handler-case (error 'search-child)
          (search-other (c) (declare (ignore c)) :wrong))
      (search-parent (c) (declare (ignore c)) :outer))
    :outer)

;; A clause matches on the condition's type, not on the order the clauses
;; were written.
(eq (handler-case (error 'search-child)
      (search-other (c) (declare (ignore c)) :other)
      (search-child (c) (declare (ignore c)) :child))
    :child)

;; A failure a native raised reaches the clauses as the condition type it
;; stands for.
(eq (handler-case (car 1) (type-error (c) (declare (ignore c)) :type-error))
    :type-error)

;; `signal` returns nil where nothing handles it, and the body carries
;; on from where it signaled.
(equal (tracing (lambda () (signal 'search-notice) (note :after))) '(:after))

;; A failure a native raised is offered to `handler-bind` where it was
;; raised, as the condition type it stands for.
(eq (block found
      (handler-bind ((type-error (lambda (c) (declare (ignore c)) (return-from found :bound))))
        (car 1)))
    :bound)

;; A handler that declines a native failure leaves it to the next catcher,
;; which receives the same condition the handler saw, offered only once.
(equal (let ((seen nil))
         (list (handler-case (handler-bind ((error (lambda (c) (push c seen))))
                               (car 1))
                 (error (c) (eq c (car seen))))
               (length seen)))
       '(t 1))

;; A native failure inside a handler is offered to the clusters outside
;; that handler's own.
(equal (tracing
        (lambda ()
          (handler-bind ((type-error (lambda (c) (declare (ignore c)) (note :outer))))
            (handler-bind ((search-parent (lambda (c) (declare (ignore c)) (car 1))))
              (error 'search-child)))))
       '(:outer))

;; With no handler established, a native failure unwinds to its catcher.
(null (ignore-errors (car 1)))

;; A native type error whose raise site recorded what it rejected hands
;; that datum and the type it wanted to the condition.
(equal (handler-case (format nil "~{~A~}" 'a)
         (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
       '(a list))
(equal (handler-case (integer-length 1.5)
         (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
       '(1.5 integer))

;; One that recorded nothing leaves both unset, even right after one that
;; did.
(progn
  (ignore-errors (format nil "~{~A~}" 'a))
  (equal (handler-case (nth 2 '(a . b))
           (type-error (c) (list (type-error-datum c) (type-error-expected-type c))))
         '(nil nil)))

;; `invoke-debugger` hands the condition and the hook itself to
;; `*debugger-hook*`, which is bound to nil while it runs.
(let ((condition (make-condition 'simple-error)))
  (eq (block done
        (let ((*debugger-hook*
                (lambda (c hook)
                  (return-from done
                    (and (eq c condition) (functionp hook) (null *debugger-hook*) :hooked)))))
          (invoke-debugger condition)))
      :hooked))

;; An error nothing handles reaches `*debugger-hook*`.
(eq (block done
      (let ((*debugger-hook* (lambda (c hook) (declare (ignore hook))
                               (return-from done (and (typep c 'simple-error) :unhandled)))))
        (error "nothing handles this")))
    :unhandled)

;; A hook that returns leaves the condition to unwind.
(eq (handler-case
        (let ((*debugger-hook* (lambda (c hook) (declare (ignore c hook)) nil)))
          (invoke-debugger (make-condition 'simple-error)))
      (simple-error () :unwound))
    :unwound)
