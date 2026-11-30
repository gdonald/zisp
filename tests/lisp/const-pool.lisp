;; Every form here must evaluate to T.
;;
;; Each compiled function carries its own constant pool. Inside one
;; function, constants that are eql share an entry, and two literals that
;; are only equal keep their own, so each stays the object the source
;; held. Two functions never share one.

(progn
  (defun const-pool-first () '(1 2 3))
  (defun const-pool-second () '(1 2 3))
  (defun const-pool-twice () (list '(1 2 3) '(1 2 3)))
  (compile 'const-pool-first)
  (compile 'const-pool-second)
  (compile 'const-pool-twice)
  t)

(let ((listing (with-output-to-string (*standard-output*) (disassemble 'const-pool-first))))
  (and (search "Constants:" listing)
       (search "(1 2 3)" listing :start2 (search "Constants:" listing))
       t))

(let ((first-pool (cl::%function-constants #'const-pool-first))
      (second-pool (cl::%function-constants #'const-pool-second)))
  (and (equal first-pool '((1 2 3)))
       (equal second-pool '((1 2 3)))
       (not (eq (car first-pool) (car second-pool)))))

(equal (cl::%function-constants #'const-pool-twice) '((1 2 3) (1 2 3) list))

(let ((made (const-pool-twice)))
  (not (eq (first made) (second made))))

(progn
  (defun const-pool-same-symbol () (list 'repeated 'repeated))
  (compile 'const-pool-same-symbol)
  (equal (cl::%function-constants #'const-pool-same-symbol) '(repeated list)))

(let ((result t))
  (with-output-to-string (*standard-output*)
    (setq result (disassemble '(lambda (x) (* x x)))))
  (null result))
