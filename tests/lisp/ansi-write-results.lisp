;; Write the result of every test rt ran to the file
;; cl-user::*ansi-results-file* names, one "NAME pass" or "NAME fail"
;; line per test, in the order the suite defines them.

(let ((results (make-hash-table :test 'eq))
      (*package* (find-package "CL-TEST"))
      (*print-case* :upcase))
  (dolist (name regression-test::*passed-tests*) (setf (gethash name results) "pass"))
  (dolist (name regression-test::*failed-tests*) (setf (gethash name results) "fail"))
  (with-open-file (out cl-user::*ansi-results-file* :direction :output
                                                     :if-exists :supersede)
    (dolist (entry (cdr regression-test::*entries*))
      (let ((result (gethash (regression-test::name entry) results)))
        (when result
          (format out "~S ~A~%" (regression-test::name entry) result))))))
