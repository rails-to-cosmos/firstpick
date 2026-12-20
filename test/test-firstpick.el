;;; test-firstpick.el --- Tests for firstpick -*- lexical-binding: t; -*-

;;; Commentary:
;; Drive real minibuffers with keyboard macros, including in batch Emacs.

;;; Code:

(require 'ert)
(require 'cl-lib)
(require 'firstpick)
(require 'firstpick-test-helpers)
(require 'icomplete)

(defconst firstpick-test--source
  (expand-file-name "../firstpick.el" (file-name-directory load-file-name)))

(ert-deftest firstpick-core-is-frontend-independent ()
  (with-temp-buffer
    (insert-file-contents firstpick-test--source)
    (should-not (re-search-forward
                 (regexp-opt '("vertico" "icomplete" "fido" "ivy" "helm") 'words)
                 nil t))))

(cl-defun firstpick-test--choose (source &key (generation 1) (context major-mode)
                                          initial choice)
  "Inspect SOURCE at GENERATION in CONTEXT with INITIAL and accept CHOICE.
Return the candidates offered before the provider runs.  Quit if CHOICE is nil."
  (let (offered)
    (cl-letf (((symbol-function 'completing-read)
               (lambda (_prompt table &rest _)
                 (setq offered (all-completions "" table))
                 (unless choice (signal 'quit nil))
                 (should (test-completion choice table))
                 choice)))
      (condition-case nil
          (should (equal choice (firstpick-read "Pick: " source generation #'ignore
                                                :initial initial :context context)))
        (quit (should-not choice))))
    offered))

(ert-deftest firstpick-learns-only-accepted-choices-in-context ()
  (let ((source (make-symbol "source"))
        (items '("red" "green" "blue")))
    (firstpick-test--choose source :context 'a :initial items :choice "green")
    (firstpick-test--choose source :context 'b :initial items :choice "blue")
    (should (equal (firstpick-test--choose source :context 'a :initial items)
                   '("green" "blue" "red")))
    (should (equal (firstpick-test--choose source :context 'b)
                   '("blue" "green")))
    (should-not (firstpick-test--choose (make-symbol "other")))
    (should-not (firstpick-test--choose source :generation 2))))

(ert-deftest firstpick-first-page-work-contract ()
  (let* ((firstpick-cache-size 100)
         (source (make-symbol "source"))
         (large (mapcar #'number-to-string (number-sequence 1 20000)))
         (snapshot (copy-sequence large))
         (page (take firstpick-cache-size large)))
    (cl-labels ((measure (initial)
                  (let* ((before (car (memory-use-counts)))
                         (offered (firstpick-test--choose source :initial initial))
                         (conses (- (car (memory-use-counts)) before)))
                    (should (equal offered page))
                    conses)))
      ;; A dotted tail catches even a length scan that allocates nothing.
      (measure (append page 'unread))
      (let ((baseline (measure page)))
        (should (< (measure large) (+ baseline 1000))))
      (should (equal large snapshot)))))

(ert-deftest firstpick-delivery-work-contract ()
  (let* ((labels (mapcar #'number-to-string (number-sequence 1 1024)))
         (results (append labels labels labels labels))
         (test (make-symbol "counted-equal"))
         (make-table (symbol-function 'make-hash-table))
         (probes 0) deliver)
    (define-hash-table-test test #'equal
      (lambda (key) (cl-incf probes) (sxhash-equal key)))
    (firstpick-test--session
     (make-symbol "source") (lambda (done) (setq deliver done) nil)
     (lambda (start)
       (funcall start)
       (cl-letf (((symbol-function 'make-hash-table)
                  (lambda (&rest args)
                    (when (eq (plist-get args :test) 'equal)
                      (setq args (plist-put args :test test)))
                    (apply make-table args))))
         (funcall deliver results))
       ;; The seed occurs on the page and in INITIAL, with one distinct insert.
       (should (<= (length results) probes (+ 3 (length results) (length labels))))
       (should (equal (all-completions "" minibuffer-completion-table)
                      (cons "seed" labels)))
       (insert "seed")
       (exit-minibuffer)))))

(ert-deftest firstpick-bounds-recent-choices ()
  (should (= firstpick-cache-size 100))
  (let ((source (make-symbol "source"))
        (firstpick-cache-size 2))
    (dolist (item '("a" "b" "a"))
      (firstpick-test--choose source :initial (list item) :choice item))
    (firstpick-test--session
     source (lambda (done) (funcall done '("c")))
     (lambda (start)
       (funcall start)
       (insert "c")
       (exit-minibuffer)))
    (should (equal (firstpick-test--choose source) '("c" "a")))))

(ert-deftest firstpick-bounds-the-first-page-and-restores-overflow ()
  (let ((source (make-symbol "source"))
        (firstpick-cache-size 2))
    (firstpick-test--choose source :initial '("chosen") :choice "chosen")
    (firstpick-test--session
     source (lambda (done) (funcall done '("full")))
     (lambda (start)
       (should (equal (all-completions "" minibuffer-completion-table)
                      '("chosen" "a")))
       (funcall start)
       (should (equal (all-completions "" minibuffer-completion-table)
                      '("chosen" "a" "b" "c" "full")))
       (insert "c")
       (minibuffer-complete-and-exit))
     '("a" "b" "c"))))

(ert-deftest firstpick-expands-the-live-completion-table ()
  (let ((source (make-symbol "source")) (origin (window-buffer)) deliver)
    (should
     (equal "later"
            (firstpick-test--session
             source (lambda (done)
                      (should (eq (current-buffer) origin))
                      (setq deliver done)
                      nil)
             (lambda (start)
               (should-not deliver)
               (should (equal (all-completions "" minibuffer-completion-table)
                              '("seed")))
               (insert "lat")
               (funcall start)
               (funcall deliver '("seed" "later" "last"))
               (funcall deliver '("duplicate callback"))
               (should (equal (all-completions "" minibuffer-completion-table)
                              '("seed" "later" "last")))
               (should (equal (minibuffer-contents) "lat"))
               (minibuffer-complete-and-exit)))))
    (should (equal (firstpick-test--choose source) '("later")))))

(ert-deftest firstpick-notifies-after-invalidating-cached-matches ()
  (firstpick-test--session
   (make-symbol "source") (lambda (done) (funcall done '("zebra")))
   (lambda (start)
     (let (updates)
       (should (equal (car (completion-all-sorted-completions)) "seed"))
       (add-hook 'firstpick-after-update-hook
                 (lambda () (push (cadr (completion-all-sorted-completions)) updates))
                 nil t)
       (funcall start)
       (should (equal updates '("zebra"))))
     (insert "seed")
     (exit-minibuffer))))

(defun firstpick-test--track-icomplete-selection ()
  "Remember the selected label and restore it for the same query."
  (let (input label)
    (add-hook 'post-command-hook
              (lambda ()
                (setq input (minibuffer-contents-no-properties)
                      label (car (completion-all-sorted-completions))))
              90 t)
    (add-hook 'firstpick-after-update-hook
              (lambda ()
                (when (and label (equal input (minibuffer-contents-no-properties)))
                  (cl-loop repeat (safe-length (completion-all-sorted-completions))
                           until (equal label (car (completion-all-sorted-completions)))
                           do (icomplete-forward-completions)))
                (icomplete-post-command-hook))
              nil t)))

(ert-deftest firstpick-caller-can-refresh-visible-icomplete-matches ()
  (dolist (query '(nil t))
    (let (deliver choice)
      (setq choice
            (firstpick-test--session
             (make-symbol "source")
             (lambda (&rest args) (setq deliver (car (last args))) nil)
             (lambda (start)
               ;; Icomplete suppresses its display during keyboard macros.
               (let ((executing-kbd-macro nil)
                     (icomplete-mode t)
                     (icomplete-with-completion-tables t)
                     (icomplete-show-matches-on-no-input t)
                     (icomplete-max-delay-chars -1))
                 (icomplete-minibuffer-setup)
                 (firstpick-test--track-icomplete-selection)
                 (icomplete-exhibit)
                 (funcall start)
                 (icomplete-forward-completions)
                 (run-hooks 'post-command-hook)
                 (should (equal (car (completion-all-sorted-completions)) "bravo"))
                 (funcall deliver '("alpha" "bravo" "charlie"))
                 (should (string-match-p
                          "charlie" (overlay-get icomplete-overlay 'after-string)))
                 (should (equal (car (completion-all-sorted-completions)) "bravo"))
                 (icomplete-force-complete-and-exit)))
             '("alpha" "bravo") :query query))
      (should (equal choice "bravo")))))

(ert-deftest firstpick-rejects-stale-replies-and-choices-in-an-open-prompt ()
  (dolist (query '(nil t))
    (let ((source (make-symbol "source")) deliver updated)
      (should-error
       (firstpick-test--session
        source (lambda (&rest args) (setq deliver (car (last args))) nil)
        (lambda (start)
          (funcall start)
          (firstpick-test--choose source :generation 2 :initial '("new") :choice "new")
          (add-hook 'firstpick-after-update-hook (lambda () (setq updated t)) nil t)
          (funcall deliver '("stale"))
          (should-not updated)
          (should (equal (all-completions "" minibuffer-completion-table) '("seed")))
          (insert "seed")
          (exit-minibuffer)) nil :query query)
       :type 'user-error)
      (should (equal (firstpick-test--choose source :generation 2) '("new"))))))

(ert-deftest firstpick-cancels-and-ignores-late-delivery ()
  (dolist (query '(nil t))
    (let ((source (make-symbol "source")) deliver old-table (cancelled 0))
      (firstpick-test--choose source :initial '("prior") :choice "prior")
      (condition-case nil
          (progn
            (firstpick-test--session
             source
             (lambda (&rest args)
               (setq deliver (car (last args)))
               (lambda () (cl-incf cancelled)))
             (lambda (start)
               (setq old-table minibuffer-completion-table)
               (funcall start)
               (abort-recursive-edit)) nil :query query)
            (ert-fail "Expected quit"))
        (quit nil))
      (should (= cancelled 1))
      (funcall deliver '("late"))
      (should-not (test-completion "late" old-table))
      (should (equal (firstpick-test--choose source) '("prior"))))))

(ert-deftest firstpick-query-accepts-an-off-page-match-after-repeated-input ()
  (let ((source (make-symbol "source")) (firstpick-cache-size 2)
        requests cancelled)
    (firstpick-test--session
     source
     (lambda (query done)
       (push (cons query done) requests)
       (lambda () (push query cancelled)))
     (lambda (start)
       (funcall start)
       (funcall (cdar requests) '("alpha" "extra"))
       (should (equal (all-completions "" minibuffer-completion-table)
                      '("alpha" "beta" "extra")))
       (insert "ze")
       (run-hooks 'post-command-hook)
       (should (= (length requests) 1))
       (should-not (test-completion "extra" minibuffer-completion-table))
       (funcall start)
       (insert "b")
       (run-hooks 'post-command-hook)
       (funcall start)
       (delete-char -1)
       (run-hooks 'post-command-hook)
       (funcall start)
       (should (equal (mapcar #'car requests) '("ze" "zeb" "ze" "")))
       (funcall (cdr (nth 2 requests)) '("zero"))
       (should (equal (all-completions "" minibuffer-completion-table)
                      '("alpha" "beta")))
       (funcall (cdar requests) '("zebra"))
       (funcall (cdar requests) '("zero"))
       (funcall (cdr (nth 1 requests)) '("zebu"))
       (should (equal (minibuffer-contents) "ze"))
       (should (equal (all-completions "ze" minibuffer-completion-table) '("zebra")))
       (minibuffer-complete-and-exit)
       (ert-fail "Expected unique Zebra match to exit"))
     '("alpha" "beta" "overflow") :query t)
    (should (equal cancelled '("zeb" "ze")))
    (should (equal (firstpick-test--choose source) '("zebra")))))

(provide 'test-firstpick)
;;; test-firstpick.el ends here
