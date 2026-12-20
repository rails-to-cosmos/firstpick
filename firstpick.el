;;; firstpick.el --- Lazy completion with remembered choices -*- lexical-binding: t; -*-

;; Version: 0.1.0.0.20261220.1
;; URL: https://github.com/rails-to-cosmos/firstpick
;; Package-Requires: ((emacs "29.1"))
;; Keywords: convenience

;;; Commentary:

;; Use `firstpick-read' with a stable source key and a candidate provider.
;; Recent choices can be offered before the provider finishes.

;;; Code:

(require 'cl-lib)

(defgroup firstpick nil
  "Lazy completion with session-local choices."
  :group 'minibuffer)

(defcustom firstpick-cache-size 100
  "Maximum remembered context and choice pairs and first-page candidates.
The limit applies per source.  Zero disables learning and shows INITIAL
as given to `firstpick-read'."
  :type 'natnum)

(defvar firstpick-after-update-hook nil
  "Normal hook run in the owning minibuffer after candidates expand.
Run after invalidating Emacs's completion cache.  Hook errors follow the
provider callback's calling context.")

(cl-defstruct firstpick--source generation history (active 0))

(defvar firstpick--cache (make-hash-table :test #'equal))

(defun firstpick-clear-cache ()
  "Forget session-local choices for all sources."
  (interactive)
  (clrhash firstpick--cache))

(defun firstpick--state (source generation)
  "Return the cache state for SOURCE and GENERATION."
  (let ((state (gethash source firstpick--cache)))
    (unless (and state (equal generation (firstpick--source-generation state)))
      (setq state (make-firstpick--source :generation generation))
      (puthash source state firstpick--cache))
    state))

(defun firstpick--limited (entries)
  "Copy at most `firstpick-cache-size' entries from the start of ENTRIES."
  (cl-loop for entry in entries repeat firstpick-cache-size collect entry))

(defun firstpick--unique (candidates)
  "Return CANDIDATES in first occurrence order, requiring strings."
  (let ((seen (make-hash-table :test #'equal)) unique)
    (dolist (candidate candidates)
      (cl-check-type candidate string)
      (unless (gethash candidate seen)
        (puthash candidate t seen)
        (push candidate unique)))
    (nreverse unique)))

(defun firstpick--seed (state context initial)
  "Order STATE's choices for CONTEXT before fallback choices and INITIAL."
  (let ((history (firstpick--limited (firstpick--source-history state))) local)
    (dolist (entry history)
      (when (equal context (car entry))
        (push (cdr entry) local)))
    (if (zerop firstpick-cache-size)
        (firstpick--unique initial)
      (firstpick--limited
       (firstpick--unique (append (nreverse local) (mapcar #'cdr history)
                                  (firstpick--limited initial)))))))

(defun firstpick--remember (state context choice)
  "Remember CHOICE for CONTEXT in STATE as the most recent selection."
  (let ((entry (cons context (substring-no-properties choice))))
    (setf (firstpick--source-history state)
          (firstpick--limited
           (cons entry (remove entry (firstpick--source-history state)))))))

;;;###autoload
(cl-defun firstpick-read (prompt source generation provider &key initial (context major-mode))
  "Read and remember an exact candidate for SOURCE with PROMPT.
SOURCE and GENERATION are stable `equal' keys.  Change GENERATION when
previous choices may be invalid.  CONTEXT defaults to the caller's major
mode.  Fill the first page with its recent choices, then other recent
SOURCE choices, then the optional list of strings INITIAL.

Call PROVIDER in the origin buffer when the minibuffer first becomes
idle.  It receives a callback accepting a list of strings.  Append any
remaining INITIAL candidates and then new provider candidates once per
prompt.  PROVIDER may return a no-argument function to cancel unfinished
work when the prompt exits.  Run `firstpick-after-update-hook' after
publishing candidates.  Quit propagates without learning a choice."
  (let* ((state (firstpick--state source generation))
         (origin (current-buffer))
         candidates
         (table (lambda (string predicate action)
                  (if (eq action 'metadata)
                      '(metadata (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action candidates string predicate))))
         (live t) delivered buffer timer cancel)
    (cl-incf (firstpick--source-active state))
    (cl-labels
        ((current-p ()
           (and live (eq state (gethash source firstpick--cache))))
         (deliver (results)
           (when (and (current-p) (not delivered) (buffer-live-p buffer))
             (setq candidates (firstpick--unique (append candidates initial results))
                   delivered t)
             (with-current-buffer buffer
               (completion--flush-all-sorted-completions)
               (run-hooks 'firstpick-after-update-hook))))
         (start ()
           (setq timer nil)
           (when (and (current-p) (buffer-live-p buffer) (buffer-live-p origin))
             (condition-case err
                 (with-current-buffer origin
                   (setq cancel (funcall provider #'deliver)))
               (error (message "Firstpick provider failed: %s" (error-message-string err))))))
         (setup ()
           (when (eq minibuffer-completion-table table)
             (setq buffer (current-buffer)
                   timer (run-with-idle-timer 0 nil #'start)))))
      (unwind-protect
          (progn
            (setq candidates (firstpick--seed state context initial))
            (let ((choice (minibuffer-with-setup-hook #'setup
                            (completing-read prompt table nil t))))
              (unless (current-p)
                (user-error "Firstpick source changed during selection"))
              (unless (member choice candidates)
                (user-error "Choose an exact Firstpick candidate"))
              (firstpick--remember state context choice)
              choice))
        (setq live nil)
        (when timer (cancel-timer timer))
        (when (and (not delivered) (functionp cancel))
          (ignore-errors (funcall cancel)))
        (when (and (zerop (cl-decf (firstpick--source-active state)))
                   (null (firstpick--source-history state))
                   (eq state (gethash source firstpick--cache)))
          (remhash source firstpick--cache))))))

(provide 'firstpick)
;;; firstpick.el ends here
