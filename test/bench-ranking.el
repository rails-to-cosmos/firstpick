;;; bench-ranking.el --- Replay alternative Firstpick rankings -*- lexical-binding: t; -*-

;;; Commentary:
;; Compare context recency with frequency over the same bounded history.
;; Scores model navigation and typing from a displayed first page.

;;; Code:

(require 'firstpick)
(require 'firstpick-test-helpers)
(require 'json)

(declare-function magit-status-setup-buffer "magit-status" (&optional directory))

(defconst firstpick-bench-ranking--limit 5)
(defconst firstpick-bench-ranking--items
  '("Agenda" "Notes" "Review" "Diff" "Status" "Rebase" "Commit" "Fetch" "Tasks"))

(defconst firstpick-bench-ranking--trace
  '(("repeats" (org "Notes") (org "Notes") (org "Tasks") (org "Notes")
     (org "Review") (org "Notes") (org "Tasks") (org "Notes"))
    ("switches" (magit "Status") (org "Notes") (magit "Fetch") (org "Tasks")
     (magit "Status") (org "Notes"))
    ("preference-shift" (org "Tasks") (org "Tasks") (org "Tasks") (org "Agenda")
     (org "Tasks") (org "Agenda") (org "Agenda"))
    ("cold-context" (text "Tasks") (text "Notes") (magit "Commit"))
    ("quit" (org nil) (magit nil) (org "Agenda") (magit "Commit"))))

(defun firstpick-bench-ranking--actual (choice)
  "Return the real first page before accepting CHOICE, or quitting for nil."
  (let* ((state (unless choice (gethash 'ranking firstpick--cache)))
         (history (when state (copy-tree (firstpick--source-history state))))
         page deliver)
    (condition-case err
        (let ((result (firstpick-test--session
                       'ranking (lambda (done) (setq deliver done) nil)
                       (lambda (start)
                         (setq page (all-completions "" minibuffer-completion-table))
                         (unless choice
                           (insert "Rebase")
                           (abort-recursive-edit))
                         (unless (member choice page)
                           (funcall start)
                           (funcall deliver firstpick-bench-ranking--items))
                         (insert choice)
                         (minibuffer-complete-and-exit))
                       firstpick-bench-ranking--items)))
          (unless (and choice (equal result choice))
            (error "Unexpected replay choice: %S" result)))
      (quit (when choice (signal (car err) (cdr err)))))
    (unless choice
      (let ((current (gethash 'ranking firstpick--cache)))
        (unless (equal history (and current (firstpick--source-history current)))
          (error "Quitting changed the replay history"))))
    (or page (error "Replay failed to observe the first page"))))

(defun firstpick-bench-ranking--frequency (context history)
  "Rank retained HISTORY by descending frequency within CONTEXT."
  (let* ((local (cl-loop for entry in history when (eq context (car entry)) collect entry))
         (ranked (cl-stable-sort local #'> :key #'cddr)))
    (take firstpick-bench-ranking--limit
          (delete-dups (append (mapcar #'cadr ranked) (mapcar #'cadr history)
                               firstpick-bench-ranking--items nil)))))

(defun firstpick-bench-ranking--remember (context choice history)
  "Promote CONTEXT and CHOICE in HISTORY, retaining at most the page limit.
The frequency count belongs to a retained context and choice pair."
  (let ((entry (cl-find-if (lambda (entry)
                            (and (eq (car entry) context) (equal (cadr entry) choice)))
                          history)))
    (take firstpick-bench-ranking--limit
          (cons (cons context (cons choice (1+ (or (cddr entry) 0))))
                (delq entry history)))))

(defun firstpick-bench-ranking--score (score page choice)
  "Add accepted CHOICE's position in PAGE to SCORE."
  (let ((rank (cl-position choice page :test #'equal)))
    (cl-incf (plist-get score :keys) (1+ (or rank (length choice))))
    (when rank
      (cl-incf (plist-get score :first-page-hits))
      (when (zerop rank) (cl-incf (plist-get score :top-one-hits))))))

(defun firstpick-bench-ranking--verify (rows)
  "Verify ROWS against expected first-page hits, top-one hits and keys."
  (let ((expected '(((7 1 22) (7 4 19))
                    ((4 1 20) (4 2 19))
                    ((6 3 16) (6 0 21))
                    ((2 0 12) (2 0 12))
                    ((2 2 2) (2 1 3)))))
    (dolist (row rows)
      (let ((scores (mapcar (lambda (ranker)
                              (let ((score (plist-get row ranker)))
                                (list (plist-get score :first-page-hits)
                                      (plist-get score :top-one-hits)
                                      (plist-get score :keys))))
                            '(:recency :frequency))))
        (unless (equal scores (pop expected))
          (error "Unexpected ranking scores for %s: %S" (plist-get row :scenario) scores))))
    (when expected (error "Missing ranking scenarios"))))

(defun firstpick-bench-ranking--run (buffers)
  "Replay both rankings using real mode keys from BUFFERS."
  (let ((firstpick-cache-size firstpick-bench-ranking--limit)
        (firstpick--cache (make-hash-table :test #'equal))
        history rows)
    (save-window-excursion
      (dolist (scenario firstpick-bench-ranking--trace)
        (let ((recency (list :first-page-hits 0 :top-one-hits 0 :keys 0))
              (frequency (list :first-page-hits 0 :top-one-hits 0 :keys 0))
              (accepted 0) (quits 0))
          (dolist (event (cdr scenario))
            (cl-destructuring-bind (mode choice) event
              (switch-to-buffer (alist-get mode buffers))
              (let* ((context major-mode)
                     (current (firstpick-bench-ranking--actual choice))
                     (alternative (firstpick-bench-ranking--frequency context history)))
                (unless (equal (sort (copy-sequence current) #'string<)
                               (sort (copy-sequence alternative) #'string<))
                  (error "Ranking changed first-page membership in %s" (car scenario)))
                (if choice
                    (progn
                      (cl-incf accepted)
                      (firstpick-bench-ranking--score recency current choice)
                      (firstpick-bench-ranking--score frequency alternative choice)
                      (setq history (firstpick-bench-ranking--remember context choice history)))
                  (cl-incf quits)))))
          (push (list :scenario (car scenario) :accepted accepted :quits quits
                      :recency recency :frequency frequency)
                rows))))
    (setq rows (nreverse rows))
    (firstpick-bench-ranking--verify rows)
    (vconcat rows)))

(defun firstpick-bench-ranking-run ()
  "Emit synthetic context ranking scores as JSON."
  (let ((directory (when (fboundp 'magit-status-setup-buffer)
                     (file-name-as-directory (make-temp-file "firstpick-ranking-" t))))
        (buffers (mapcar (lambda (mode) (cons mode (generate-new-buffer " *ranking*")))
                         '(org text)))
        (process-environment (cl-remove-if (lambda (entry) (string-prefix-p "GIT_" entry))
                                           process-environment)))
    (unwind-protect
        (progn
          (with-current-buffer (alist-get 'org buffers) (org-mode))
          (with-current-buffer (alist-get 'text buffers) (text-mode))
          (push (cons 'magit
                      (if directory
                          (progn
                            (setenv "GIT_CONFIG_GLOBAL" null-device)
                            (setenv "GIT_CONFIG_NOSYSTEM" "1")
                            (unless (zerop (process-file "git" nil nil nil "init" "--quiet" directory))
                              (error "Cannot initialize the disposable Magit fixture"))
                            (save-window-excursion (magit-status-setup-buffer directory)))
                        (with-current-buffer (generate-new-buffer " *ranking-magit*")
                          (setq major-mode 'magit-status-mode)
                          (current-buffer))))
                buffers)
          (princ (json-serialize
                  (list :emacs emacs-version :history-and-page-limit firstpick-bench-ranking--limit
                        :magit (if directory "actual" "simulated")
                        :key-model (concat "Accepted choices only. One forward key per row from "
                                           "first position, then RET. On a miss, type the exact "
                                           "ASCII label after delivery, then RET.")
                        :scenarios (firstpick-bench-ranking--run buffers))))
          (terpri))
      (mapc (lambda (entry) (kill-buffer (cdr entry))) buffers)
      (when directory (delete-directory directory t)))))

(provide 'bench-ranking)
;;; bench-ranking.el ends here
