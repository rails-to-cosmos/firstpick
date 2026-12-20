;;; bench-wasm.el --- Compare Lisp completion with a packed WASM index -*- lexical-binding: t; -*-

;;; Commentary:
;; Run with an installed or built wasm-runtime on `load-path'.

;;; Code:

(require 'cl-lib)
(require 'json)
(require 'wasm-runtime)

(defconst firstpick-bench-wasm--module
  (expand-file-name "bench-wasm.wat" (file-name-directory (or load-file-name buffer-file-name))))
(defconst firstpick-bench-wasm--row-bytes 16)
(defconst firstpick-bench-wasm--ids-per-call 24)
(defconst firstpick-bench-wasm--replace-count 16)

(defun firstpick-bench-wasm--encode (labels)
  "Encode ASCII LABELS as zero-padded rows for the guest memory."
  (encode-coding-string
   (mapconcat (lambda (label)
                (concat label (make-string (- firstpick-bench-wasm--row-bytes (length label)) 0)))
              labels "")
   'us-ascii))

(defun firstpick-bench-wasm--query (core labels prefix)
  "Search CORE for PREFIX and translate packed IDs to ordered LABELS."
  (let ((count (wasm-call core "scan" (encode-coding-string prefix 'us-ascii))) hits)
    (cl-loop for offset from 0 below count by firstpick-bench-wasm--ids-per-call do
             (dolist (packed (wasm-call core "read_ids" offset))
               (dotimes (_ 3)
                 (let ((id (logand packed #xffff)))
                   (unless (zerop id) (push (aref labels (1- id)) hits)))
                 (setq packed (ash packed -16)))))
    (unless (= count (length hits))
      (error "WASM scan reported %d results, decoded %d IDs" count (length hits)))
    (nreverse hits)))

(defun firstpick-bench-wasm--time (operation)
  "Return OPERATION's result and timed elapsed and GC counters."
  (garbage-collect)
  (let* ((gcs gcs-done) (gc-start gc-elapsed) (start (float-time))
         (result (funcall operation)))
    (cons result (list :ms (* 1000 (- (float-time) start))
                       :gc-count (- gcs-done gcs)
                       :gc-ms (* 1000 (- gc-elapsed gc-start))))))

(defun firstpick-bench-wasm--trial (labels replacements reverse-order)
  "Compare one persistent-index run with LABELS and REPLACEMENTS.
Measure the WASM arm first when REVERSE-ORDER is non-nil."
  (let ((start (- (length labels) (length replacements)))
        (load-start (float-time)) lisp-table ids records)
    (wasm-let ((core firstpick-bench-wasm--module))
      (let ((load-ms (* 1000 (- (float-time) load-start))))
        (cl-labels
            ((pair (workload lisp-operation wasm-operation &optional count)
               (let (lisp wasm fingerprint)
                 (if reverse-order
                     (setq wasm (firstpick-bench-wasm--time wasm-operation)
                           lisp (firstpick-bench-wasm--time lisp-operation))
                   (setq lisp (firstpick-bench-wasm--time lisp-operation)
                         wasm (firstpick-bench-wasm--time wasm-operation)))
                 (when count
                   (unless (and (= count (length (car lisp))) (equal (car lisp) (car wasm)))
                     (error "%s changed the count or order of eligible labels" workload))
                   (setq fingerprint (secure-hash 'sha256 (mapconcat #'identity (car lisp) "\n"))))
                 (push (list :workload workload :count count :fingerprint fingerprint
                             :lisp (cdr lisp) :wasm (cdr wasm))
                       records)))
             (query (workload prefix count)
               (pair workload (lambda () (all-completions prefix lisp-table))
                     (lambda () (firstpick-bench-wasm--query core ids prefix)) count)))
          (pair "build" (lambda () (setq lisp-table (copy-sequence labels)))
                (lambda ()
                  (setq ids (vconcat labels))
                  (wasm-call core "build" (firstpick-bench-wasm--encode labels))))
          (query "broad" "Item-" (length labels))
          (query "selective" "Item-0000" 100)
          (query "miss" "Absent-" 0)
          (pair "replace" (lambda ()
                            (let ((tail (nthcdr start lisp-table)))
                              (dolist (label replacements) (setcar tail label) (pop tail))))
                (lambda ()
                  (wasm-call core "replace" (firstpick-bench-wasm--encode replacements) start)
                  (cl-loop for i from start for label in replacements do (aset ids i label))))
          (query "replaced" "Edit-" (length replacements))
          (query "old-after-replace" "Item-" start))
        (cons load-ms (nreverse records))))))

(defun firstpick-bench-wasm--median (values)
  "Return the median of numeric VALUES."
  (let* ((sorted (sort values #'<)) (length (length sorted)))
    (/ (+ (nth (/ (1- length) 2) sorted) (nth (/ length 2) sorted)) 2.0)))

(defun firstpick-bench-wasm--summarize (records)
  "Aggregate paired RECORDS for one workload and verify their fingerprints."
  (let ((first (car records)) summary)
    (dolist (record records)
      (unless (equal (plist-get record :fingerprint) (plist-get first :fingerprint))
        (error "Inconsistent result across trials")))
    (dolist (arm '(:lisp :wasm))
      (let ((samples (mapcar (lambda (record) (plist-get record arm)) records)))
        (setq summary
              (plist-put summary arm
                         (list :median-ms (firstpick-bench-wasm--median
                                           (mapcar (lambda (sample) (plist-get sample :ms)) samples))
                               :samples (vconcat samples))))))
    (append (list :workload (plist-get first :workload)
                  :count (or (plist-get first :count) :null)
                  :fingerprint (or (plist-get first :fingerprint) :null))
            summary)))

(defun firstpick-bench-wasm--parameter (key default minimum maximum)
  "Read decimal KEY or DEFAULT, bounded by MINIMUM and MAXIMUM."
  (let* ((text (or (getenv key) default)) (value (string-to-number text)))
    (unless (and (string-match-p "\\`[1-9][0-9]*\\'" text) (<= minimum value maximum))
      (error "%s must be between %d and %d" key minimum maximum))
    value))

(defun firstpick-bench-wasm-run ()
  "Emit repeatable WASM and Lisp index measurements as JSON."
  (let* ((size (firstpick-bench-wasm--parameter "FIRSTPICK_WASM_SIZE" "5482" 100 65535))
         (samples (firstpick-bench-wasm--parameter "FIRSTPICK_WASM_SAMPLES" "6" 1 100))
         (labels (cl-loop for i below size collect (format "Item-%06d" i)))
         (edits (cl-loop for i below firstpick-bench-wasm--replace-count collect (format "Edit-%06d" i)))
         (completion-ignore-case nil) (completion-regexp-list nil)
         trials loads)
    (dotimes (i samples)
      (pcase-let ((`(,load-ms . ,records) (firstpick-bench-wasm--trial labels edits (cl-oddp i))))
        (push load-ms loads)
        (push records trials)))
    (princ (json-serialize
            (list :emacs emacs-version :size size :samples samples :replacement-count (length edits)
                  :ids-per-call firstpick-bench-wasm--ids-per-call :module-load-ms (vconcat (nreverse loads))
                  :records (vconcat (apply #'cl-mapcar
                                           (lambda (&rest rows) (firstpick-bench-wasm--summarize rows))
                                           (nreverse trials))))))
    (terpri)))

(provide 'bench-wasm)
;;; bench-wasm.el ends here
