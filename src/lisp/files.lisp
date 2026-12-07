;;;; Files and directories.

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

(defmacro %signaling-file-error ((pathname) &body body)
  `(handler-case (progn ,@body)
     (file-error () (error 'file-error :pathname ,pathname))))

(defun delete-file (filespec)
  (let ((name (namestring (truename filespec))))
    (%signaling-file-error (filespec) (%delete-file name))))

(defun rename-file (file new-name)
  (let* ((old (truename file))
         (new (merge-pathnames new-name file)))
    (%signaling-file-error (file) (%rename-file (namestring old) (namestring new)))
    (values new old (truename new))))

(defun ensure-directories-exist (pathspec &key verbose)
  (declare (ignore verbose))
  (when (wild-pathname-p pathspec)
    (error 'file-error :pathname pathspec))
  (let ((dir (directory-namestring pathspec)))
    (values pathspec
            (if (string= dir "")
                nil
                (%signaling-file-error (pathspec) (%create-directories dir))))))

;;; `*` in a name stands for any run of characters.
(defun %glob-match-p (pattern text)
  (labels ((walk (p s)
             (cond ((= p (length pattern)) (= s (length text)))
                   ((char= (char pattern p) #\*)
                    (loop for rest from s to (length text)
                            thereis (walk (1+ p) rest)))
                   (t (and (< s (length text))
                           (char= (char pattern p) (char text s))
                           (walk (1+ p) (1+ s)))))))
    (walk 0 0)))

(defun %component-match-p (pattern component)
  (cond ((member pattern '(:wild nil)) (or (eq pattern :wild) (null component)))
        ((and (stringp pattern) (stringp component)) (%glob-match-p pattern component))
        (t (equal pattern component))))

(defun %wild-component-p (component)
  (or (member component '(:wild :wild-inferiors))
      (and (stringp component) (find #\* component))))

(defun %subdirectories (base)
  (loop for entry in (%directory-entries base)
        when (char= (char entry (1- (length entry))) #\/)
          collect (concatenate 'string base entry)))

(defun %all-subdirectories (base)
  (cons base (loop for sub in (%subdirectories base)
                   append (%all-subdirectories sub))))

(defun %expand-directory (segments)
  (let ((bases (list (if (eq (first segments) :absolute) "/" ""))))
    (dolist (segment (rest segments) bases)
      (setf bases
            (loop for base in bases
                  append (cond ((eq segment :wild-inferiors) (%all-subdirectories base))
                               ((%wild-component-p segment)
                                (remove-if-not
                                 (lambda (sub)
                                   (%glob-match-p (if (stringp segment) segment "*")
                                                  (string-right-trim "/" (subseq sub (length base)))))
                                 (%subdirectories base)))
                               ((member segment '(:up :back)) (list (concatenate 'string base "../")))
                               (t (list (concatenate 'string base segment "/")))))))))

(defun %unresolvable-directory-p (segments)
  "Whether a directory list goes up from the root or from a wildcard run,
which names no directory to list."
  (loop for (before after) on segments
          thereis (and (member after '(:up :back))
                       (member before '(:absolute :wild-inferiors)))))

(defun directory (pathspec &key)
  (let* ((pattern (pathname pathspec))
         (name (pathname-name pattern))
         (type (pathname-type pattern))
         (found '()))
    (when (%unresolvable-directory-p (pathname-directory pattern))
      (error 'file-error :pathname pathspec))
    (dolist (base (%expand-directory (or (pathname-directory pattern) '(:relative))))
      (cond ((and (null name) (null type))
             (let ((dir (probe-file (if (string= base "") "./" base))))
               (when dir (push dir found))))
            ((or (%wild-component-p name) (%wild-component-p type))
             (dolist (entry (ignore-errors (%directory-entries base)))
               (unless (char= (char entry (1- (length entry))) #\/)
                 (let ((file (pathname entry)))
                   (when (and (%component-match-p name (pathname-name file))
                              (%component-match-p type (pathname-type file)))
                     (push (truename (concatenate 'string base entry)) found))))))
            (t (let ((file (probe-file (concatenate 'string base (file-namestring pattern)))))
                 (when file (push file found))))))
    (sort (remove-duplicates found :test #'equal :key #'namestring) #'string< :key #'namestring)))

;; The directory named by HOME.
(defun user-homedir-pathname (&optional host)
  (declare (ignore host))
  (let ((home (%getenv "HOME")))
    (and home
         (pathname (if (and (> (length home) 0)
                            (char= (char home (1- (length home))) #\/))
                       home
                       (concatenate 'string home "/"))))))

;; There are no hosts but logical ones, which a namestring names first.
(defun host-namestring (pathname)
  (let ((host (pathname-host (pathname pathname))))
    (if (stringp host) host "")))

;; The shortest namestring that merges with DEFAULTS back into PATHNAME:
;; relative to the defaults' directory when it lies inside it.
(defun enough-namestring (pathname &optional (defaults *default-pathname-defaults*))
  (let* ((path (pathname pathname))
         (directory (pathname-directory path))
         (base (pathname-directory (pathname defaults)))
         (depth (length base)))
    (if (and (eq (first directory) :absolute)
             (eq (first base) :absolute)
             (equal (pathname-host path) (pathname-host defaults))
             (<= depth (length directory))
             (equal base (subseq directory 0 depth)))
        (namestring (make-pathname :directory (and (< depth (length directory))
                                                   (cons :relative (nthcdr depth directory)))
                                   :name (pathname-name path)
                                   :type (pathname-type path)))
        (namestring path))))

;; Who wrote a file is not recorded, so there is no author to give, but
;; the file has to exist.
(defun file-author (pathspec)
  (truename pathspec)
  nil)

(defun compile-file-pathname (input-file &key output-file &allow-other-keys)
  (let ((compiled (%compile-file-pathname input-file)))
    (if output-file
        (let ((output (pathname output-file)))
          (merge-pathnames output
                           (if (pathname-directory output)
                               (make-pathname :directory nil :defaults compiled)
                               compiled)))
        compiled)))

(defun compile-file (input-file &key output-file (verbose *compile-verbose*)
                                     (print *compile-print*) external-format)
  (declare (ignore print external-format))
  (let* ((pathname (merge-pathnames input-file))
         (truename (truename pathname))
         (output (translate-logical-pathname
                  (compile-file-pathname pathname :output-file output-file)))
         (warnings-p nil)
         (failure-p nil))
    (when verbose
      (format t "~&; Compiling ~A~%" (namestring truename)))
    (handler-bind (((or error warning)
                     (lambda (condition)
                       (setq warnings-p t)
                       (unless (typep condition 'style-warning)
                         (setq failure-p t)))))
      (let ((*readtable* *readtable*)
            (*package* *package*)
            (*compile-file-pathname* pathname)
            (*compile-file-truename* truename))
        (%compile-file (namestring truename) (namestring output))))
    (values (truename output) warnings-p failure-p)))

(defun %load-stream (stream print)
  (let ((eof (list nil)))
    (loop
      (let ((form (read stream nil eof)))
        (when (eq form eof)
          (return t))
        (let ((values (multiple-value-list (eval form))))
          (when print
            (format t "~&~{~S~^ ~}~%" values)))))))

(defun load (filespec &key (verbose *load-verbose*) (print *load-print*)
                           (if-does-not-exist t) external-format)
  (declare (ignore external-format))
  (let ((*readtable* *readtable*)
        (*package* *package*))
    (if (and (streamp filespec) (not (typep filespec 'file-stream)))
        (progn
          (when verbose
            (format t "~&; Loading ~A~%" filespec))
          (%load-stream filespec print))
        (let* ((pathname (merge-pathnames filespec))
               (file (%resolve-load-path
                      (namestring (translate-logical-pathname pathname)))))
          (cond (file
                 (when verbose
                   (format t "~&; Loading ~A~%" file))
                 (let ((*load-pathname* pathname)
                       (*load-truename* (truename file)))
                   (%load-file file print)))
                (if-does-not-exist
                 (error 'file-error :pathname pathname))
                (t nil))))))

(export '(open delete-file rename-file ensure-directories-exist directory))

(in-package "COMMON-LISP-USER")
