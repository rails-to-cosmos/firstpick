;;; bench-firstpick.el --- Firstpick performance measurements -*- lexical-binding: t; -*-

;;; Commentary:
;; Measure bounded first-page preparation and live minibuffer delivery/search.
;; Emit one JSON document with verified candidate fingerprints and raw samples.

;;; Code:

(require 'firstpick)
(require 'json)
(require 'firstpick-test-helpers
         (expand-file-name "firstpick-test-helpers"
                           (file-name-directory (or load-file-name byte-compile-current-file))))

(defconst firstpick-bench--page-size 100)

(defun firstpick-bench--measure (operation)
  "Return OPERATION's result and elapsed and GC counters."
  (let* ((collections gcs-done)
         (gc-start gc-elapsed)
         (start (float-time))
         (result (funcall operation)))
    (cons result (list :ms (* 1000 (- (float-time) start))
                       :gc-count (- gcs-done collections)
                       :gc-ms (* 1000 (- gc-elapsed gc-start))))))

(defun firstpick-bench--minibuffer (initial candidates query choice)
  "Measure delivery of CANDIDATES to a live reader started with INITIAL.
Measure searching for QUERY and verify that the reader selects CHOICE."
  (let ((firstpick--cache (make-hash-table :test #'equal))
        deliver delivery search selection)
    (setq selection
          (firstpick-test--session
           'benchmark (lambda (done) (setq deliver done) nil)
           (lambda (start)
             (funcall start)
             (setq delivery (firstpick-bench--measure
                             (lambda () (funcall deliver candidates))))
             (insert query)
             (setq search (firstpick-bench--measure
                           (lambda ()
                             (all-completions (minibuffer-contents-no-properties)
                                              minibuffer-completion-table))))
             (setcar delivery (all-completions "" minibuffer-completion-table))
             (delete-minibuffer-contents)
             (insert choice)
             (minibuffer-complete-and-exit))
           initial))
    (unless (equal selection choice)
      (error "Benchmark minibuffer did not return the expected choice"))
    (list delivery search)))

(defun firstpick-bench--verified (workload expected sample)
  "Return SAMPLE counters after checking WORKLOAD's ordered EXPECTED results."
  (unless (equal expected (car sample))
    (error "%s changed candidates" workload))
  (cdr sample))

(defun firstpick-bench--record (workload size expected samples)
  "Return SAMPLES for WORKLOAD at SIZE and fingerprint EXPECTED."
  (list :workload workload :size size :count (length expected)
        :fingerprint (secure-hash 'sha256 (mapconcat #'identity expected "\n"))
        :samples (vconcat (nreverse samples))))

(defun firstpick-bench--size (size repeats)
  "Measure and validate REPEATS samples of every workload at SIZE."
  (let* ((candidates (cl-loop for i below size collect (format "item-%06d" i)))
         (initial (cl-subseq candidates 0 firstpick-bench--page-size))
         (matches (last candidates 10))
         (query (substring (car matches) 0 -1))
         (state (make-firstpick--source :generation 1))
         (half (/ firstpick-bench--page-size 2))
         (history (cl-loop for label in initial for i from 0
                           collect (cons (if (< i half) 'other 'here) label)))
         (warm-state (make-firstpick--source :generation 1 :history history))
         (warm-page (append (nthcdr half initial) (take half initial)))
         pages warm-pages deliveries searches)
    (dotimes (_ repeats)
      (garbage-collect)
      (push (firstpick-bench--verified
             "First page" initial
             (firstpick-bench--measure (lambda () (firstpick--seed state 'fundamental-mode candidates))))
            pages)
      (garbage-collect)
      (push (firstpick-bench--verified
             "Remembered page" warm-page
             (firstpick-bench--measure (lambda () (firstpick--seed warm-state 'here candidates))))
            warm-pages)
      (garbage-collect)
      (cl-destructuring-bind (delivery search)
          (firstpick-bench--minibuffer initial candidates query (car matches))
        (push (firstpick-bench--verified "Delivery" candidates delivery) deliveries)
        (push (firstpick-bench--verified "Prefix search" matches search) searches)))
    (list (firstpick-bench--record "first-page" size initial pages)
          (firstpick-bench--record "remembered-page" size warm-page warm-pages)
          (firstpick-bench--record "delivery" size candidates deliveries)
          (firstpick-bench--record "prefix-search" size matches searches))))

(defun firstpick-bench-run ()
  "Emit verified first-page, delivery and prefix-search timings as JSON."
  (let* ((input (or (getenv "FIRSTPICK_BENCH_SAMPLES") "7"))
         (firstpick-cache-size firstpick-bench--page-size))
    (unless (string-match-p "\\`[1-9][0-9]*\\'" input)
      (error "FIRSTPICK_BENCH_SAMPLES must be a positive integer"))
    (let* ((repeats (string-to-number input))
           (records (append (firstpick-bench--size 100 repeats)
                            (firstpick-bench--size 100000 repeats))))
      (princ (json-serialize
              (list :emacs emacs-version :page-size firstpick-bench--page-size
                    :sample-count repeats :gc-cons-threshold gc-cons-threshold
                    :gc-cons-percentage gc-cons-percentage :records (vconcat records))))
      (terpri))))

(provide 'bench-firstpick)
;;; bench-firstpick.el ends here
