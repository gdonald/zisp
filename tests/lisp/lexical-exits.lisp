;; Every form here must evaluate to T.
;;
;; `return-from` and `go` reach only a block or tag written around them.
;; One established by the caller of a function is not in its scope.

(eq (handler-case (flet ((leave () (return-from nil 2)))
                    (block nil (leave) 3))
      (control-error () :control-error))
    :control-error)
(eq (handler-case (let ((x 1))
                    (flet ((leave () (return-from nil x)))
                      (block nil (leave) 3)))
      (control-error () :control-error))
    :control-error)
(eq (handler-case (flet ((jump () (go done)))
                    (tagbody (jump) done)
                    :ran)
      (control-error () :control-error))
    :control-error)
(eql (block outer (flet ((leave () (return-from outer 7))) (leave) 8)) 7)
(eql (let ((n 0)) (tagbody top (incf n) (when (< n 3) (go top))) n) 3)
(eql (block nil (flet ((leave () (return-from nil 4))) (block nil (leave) 5)) 6) 4)

;; A handler that returns from a block it is not inside signals
;; `control-error` once, to the handlers outside its own.
(eq (handler-case (handler-bind ((error (lambda (c) (declare (ignore c)) (return-from nil 1))))
                    (block nil (error "stock count missing")))
      (control-error () :control-error))
    :control-error)
(eql (block nil
       (handler-bind ((error (lambda (c) (declare (ignore c)) (return-from nil 1))))
         (error "stock count missing")))
     1)
