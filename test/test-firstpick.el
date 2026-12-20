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

(ert-deftest firstpick-caller-can-refresh-visible-icomplete-matches ()
  (firstpick-test--session
   (make-symbol "source") (lambda (done) (funcall done '("zebra")))
   (lambda (start)
     ;; Icomplete normally suppresses its display during keyboard macros.
     (let ((executing-kbd-macro nil)
           (icomplete-mode t)
           (icomplete-with-completion-tables t)
           (icomplete-show-matches-on-no-input t)
           (icomplete-max-delay-chars -1))
       (icomplete-minibuffer-setup)
       (add-hook 'firstpick-after-update-hook #'icomplete-post-command-hook nil t)
       (icomplete-exhibit)
       (should (string-match-p "seed" (overlay-get icomplete-overlay 'after-string)))
       (funcall start)
       (should (string-match-p "zebra" (overlay-get icomplete-overlay 'after-string))))
     (insert "seed")
     (exit-minibuffer))))

(ert-deftest firstpick-cancels-and-ignores-late-delivery ()
  (let ((source (make-symbol "source")) deliver old-table (cancelled 0))
    (firstpick-test--choose source :initial '("prior") :choice "prior")
    (condition-case nil
        (progn
          (firstpick-test--session
           source
           (lambda (done)
             (setq deliver done)
             (lambda () (cl-incf cancelled)))
           (lambda (start)
             (setq old-table minibuffer-completion-table)
             (funcall start)
             (abort-recursive-edit)))
          (ert-fail "Expected quit"))
      (quit nil))
    (should (= cancelled 1))
    (funcall deliver '("late"))
    (should-not (test-completion "late" old-table))
    (should (equal (firstpick-test--choose source) '("prior")))))

(provide 'test-firstpick)
;;; test-firstpick.el ends here
