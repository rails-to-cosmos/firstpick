;;; firstpick.el --- Lazy completion with remembered choices -*- lexical-binding: t; -*-

;; Version: 0.1.0.0.20261220.5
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
  "Normal hook run in the owning minibuffer after asynchronous updates.
Run after invalidating Emacs's completion cache.  Report a listener error
or quit and skip remaining listeners for that update.  Keep the prompt
active.")

(cl-defstruct firstpick--source generation history (active 0))
(cl-defstruct firstpick--request text timer cancel delivered connection)
(cl-defstruct firstpick--table-state candidates pending-choice)
(cl-defstruct firstpick--session
  source state origin provider initial query buffer request seed table-state
  current-labels pre-edit-labels)

(defvar-local firstpick--active-session nil)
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

(defun firstpick--unique (candidates &optional seen)
  "Return strings from CANDIDATES in first occurrence order.
Record each string in the optional hash table SEEN."
  (let ((seen (or seen (make-hash-table :test #'equal))) unique)
    (dolist (candidate candidates)
      (cl-check-type candidate string)
      (unless (gethash candidate seen)
        (puthash candidate t seen)
        (push candidate unique)))
    (nreverse unique)))

(defun firstpick--seed (state context initial)
  "Order STATE's choices for CONTEXT before fallback choices and INITIAL."
  (if (zerop firstpick-cache-size)
      (firstpick--unique initial)
    (let (local fallback)
      (cl-loop for entry in (firstpick--source-history state)
               repeat firstpick-cache-size
               for label = (copy-sequence (cdr entry))
               do (if (equal context (car entry)) (push label local) (push label fallback)))
      (firstpick--limited
       (firstpick--unique (nconc (nreverse local) (nreverse fallback)
                                 (firstpick--limited initial)))))))

(defun firstpick--remember (state context choice)
  "Remember CHOICE for CONTEXT in STATE as the most recent selection."
  (let ((entry (cons context (substring-no-properties choice))))
    (setf (firstpick--source-history state)
          (firstpick--limited
           (cons entry (remove entry (firstpick--source-history state)))))))

(defun firstpick--disconnect (request)
  "Detach REQUEST from timer and provider callbacks."
  (let ((connection (firstpick--request-connection request)))
    (when connection
      (setcar connection nil)
      (setcdr connection nil)
      (setf (firstpick--request-connection request) nil))))

(defun firstpick--stop (request)
  "Stop REQUEST's timer and cancel unfinished provider work."
  (when request
    (firstpick--disconnect request)
    (let ((timer (firstpick--request-timer request))
          (cancel (firstpick--request-cancel request)))
      (setf (firstpick--request-timer request) nil
            (firstpick--request-cancel request) nil)
      (when timer (cancel-timer timer))
      (when (and (functionp cancel) (not (firstpick--request-delivered request)))
        (condition-case nil (funcall cancel)
          ((error quit) nil))))))

(defun firstpick--current-p (session)
  "Return non-nil while SESSION owns the current source generation."
  (let ((state (firstpick--session-state session)))
    (and state (eq state (gethash (firstpick--session-source session) firstpick--cache)))))

(defun firstpick--active-p (session request)
  "Return non-nil while REQUEST owns SESSION's current input."
  (let ((buffer (firstpick--session-buffer session)))
    (and (firstpick--current-p session)
         (eq request (firstpick--session-request session))
         (buffer-live-p buffer)
         (or (not (firstpick--session-query session))
             (equal (firstpick--request-text request)
                    (with-current-buffer buffer (minibuffer-contents-no-properties)))))))

(defun firstpick--refresh (session)
  "Invalidate standard completion and notify listeners in SESSION's minibuffer."
  (with-current-buffer (firstpick--session-buffer session)
    (completion--flush-all-sorted-completions)
    (condition-case err (run-hooks 'firstpick-after-update-hook)
      ((error quit) (message "Firstpick update hook failed: %s" (error-message-string err))))))

(defun firstpick--deliver (session request results)
  "Publish RESULTS if REQUEST still owns SESSION's input."
  (if (not (firstpick--active-p session request))
      (firstpick--disconnect request)
    (let* ((table (firstpick--session-table-state session))
           (query (firstpick--session-query session))
           (initial (unless query (firstpick--session-initial session)))
           (labels (when query (make-hash-table :test #'equal)))
           (candidates (firstpick--unique (append (firstpick--session-seed session) initial results)
                                          labels)))
      (setf (firstpick--table-state-candidates table) candidates
            (firstpick--table-state-pending-choice table) nil
            (firstpick--session-current-labels session) labels
            (firstpick--session-pre-edit-labels session) nil
            (firstpick--request-delivered request) t
            (firstpick--request-cancel request) nil)
      (firstpick--disconnect request)
      (firstpick--refresh session))))

(defun firstpick--reply (connection)
  "Return a provider callback for CONNECTION, a revocable request pair."
  (lambda (results)
    (when (car connection)
      (firstpick--deliver (car connection) (cdr connection) results))))

(defun firstpick--start (connection)
  "Start the provider if CONNECTION still owns the prompt."
  (when (car connection)
    (let* ((session (car connection))
           (request (cdr connection))
           (origin (firstpick--session-origin session)))
      (setf (firstpick--request-timer request) nil)
      (if (and (firstpick--active-p session request) (buffer-live-p origin))
          (condition-case err
              (with-current-buffer origin
                (let* ((provider (firstpick--session-provider session))
                       (reply (firstpick--reply connection))
                       (cancel (if (firstpick--session-query session)
                                   (funcall provider (firstpick--request-text request) reply)
                                 (funcall provider reply))))
                  (unless (firstpick--request-delivered request)
                    (setf (firstpick--request-cancel request) cancel)
                    (unless (firstpick--active-p session request) (firstpick--stop request)))))
            (error
             (firstpick--disconnect request)
             (message "Firstpick provider failed: %s" (error-message-string err))))
        (firstpick--disconnect request)))))

(defun firstpick--schedule (session text updated)
  "Supersede SESSION's request with TEXT and notify listeners if UPDATED."
  (let ((old (firstpick--session-request session))
        (request (make-firstpick--request :text text)))
    (setf (firstpick--session-request session) request)
    (firstpick--stop old)
    (when (and updated (firstpick--active-p session request)) (firstpick--refresh session))
    (when (firstpick--active-p session request)
      (let ((connection (cons session request)))
        (setf (firstpick--request-connection request) connection
              (firstpick--request-timer request)
              (run-with-idle-timer 0 nil #'firstpick--start connection))))))

(defun firstpick--input-changed (&rest _)
  "Restore the seed and schedule the current minibuffer input."
  (let ((session firstpick--active-session) (text (minibuffer-contents-no-properties)))
    (unless (equal text (firstpick--request-text (firstpick--session-request session)))
      (let* ((table (firstpick--session-table-state session))
             (seed (firstpick--session-seed session))
             (updated (not (equal (firstpick--table-state-candidates table) seed)))
             (pre-edit (or (firstpick--session-current-labels session)
                           (firstpick--session-pre-edit-labels session))))
        (setf (firstpick--session-pre-edit-labels session) pre-edit
              (firstpick--table-state-pending-choice table) (and pre-edit (gethash text pre-edit) text)
              (firstpick--table-state-candidates table) seed
              (firstpick--session-current-labels session) nil)
        (firstpick--schedule session text updated)))))

(defun firstpick--finish-command ()
  "Release labels that were available before the current command's edits."
  (setf (firstpick--session-pre-edit-labels firstpick--active-session) nil))

(defun firstpick--attach (session table)
  "Bind SESSION to the minibuffer for TABLE and start its first request."
  (when (eq minibuffer-completion-table table)
    (setf (firstpick--session-buffer session) (current-buffer))
    (let ((query (firstpick--session-query session)))
      (when query
        (setq firstpick--active-session session)
        (add-hook 'after-change-functions #'firstpick--input-changed nil t)
        (add-hook 'post-command-hook #'firstpick--finish-command 90 t))
      (firstpick--schedule session (when query (minibuffer-contents-no-properties)) nil))))

(defun firstpick--close (session)
  "Mark SESSION stale, detach its hooks and stop unfinished work."
  (let ((state (firstpick--session-state session))
        (source (firstpick--session-source session))
        (buffer (firstpick--session-buffer session)))
    (setf (firstpick--session-state session) nil)
    (unwind-protect
        (progn
          (when (and (firstpick--session-query session) (buffer-live-p buffer))
            (with-current-buffer buffer
              (when (eq firstpick--active-session session)
                (remove-hook 'after-change-functions #'firstpick--input-changed t)
                (remove-hook 'post-command-hook #'firstpick--finish-command t)
                (kill-local-variable 'firstpick--active-session))))
          (firstpick--stop (firstpick--session-request session)))
      (when (and (zerop (cl-decf (firstpick--source-active state)))
                 (null (firstpick--source-history state))
                 (eq state (gethash source firstpick--cache)))
        (remhash source firstpick--cache)))))

(defun firstpick--table (state)
  "Return a completion table reading only candidate STATE."
  (lambda (string predicate action)
    (if (eq action 'metadata)
        '(metadata (display-sort-function . identity) (cycle-sort-function . identity))
      (let ((choice (firstpick--table-state-pending-choice state))
            (candidates (firstpick--table-state-candidates state)))
        (complete-with-action action
                              (if (and (eq action 'lambda) choice (equal string choice))
                                  (cons choice candidates)
                                candidates)
                              string predicate)))))

;;;###autoload
(cl-defun firstpick-read (prompt source generation provider &key initial (context major-mode) query)
  "Read and remember an exact candidate for SOURCE with PROMPT.
SOURCE and GENERATION are stable `equal' keys.  Change GENERATION when
previous choices may be invalid.  CONTEXT defaults to the caller's major
mode.  Fill the first page with its recent choices, then other recent
SOURCE choices, then the optional list of strings INITIAL.

Call PROVIDER in the origin buffer when the minibuffer first becomes
idle.  It receives a callback accepting a list of strings.  Append any
remaining INITIAL candidates and then new provider candidates once per
prompt.

With QUERY non-nil, also pass the current input before the callback.
Call PROVIDER on idle after input changes.  Reuse the initial page and
append just the current reply.  The provider searches the whole source.

PROVIDER may return a no-argument function to cancel unfinished work on
exit or when input changes.  Run `firstpick-after-update-hook' after a
reply or removal of outdated candidates.  Quit propagates without
learning a choice."
  (let* ((state (firstpick--state source generation))
         (table-state (make-firstpick--table-state))
         (table (firstpick--table table-state))
         (session (make-firstpick--session :source source :state state :origin (current-buffer)
                                           :provider provider :initial initial :query query
                                           :table-state table-state)))
    (cl-incf (firstpick--source-active state))
    (unwind-protect
        (let ((seed (firstpick--seed state context initial)))
          (setf (firstpick--session-seed session) seed
                (firstpick--table-state-candidates table-state) seed)
          (let* ((choice (minibuffer-with-setup-hook (lambda () (firstpick--attach session table))
                           (completing-read prompt table nil t)))
                 (pending (firstpick--table-state-pending-choice table-state)))
            (unless (firstpick--current-p session)
              (user-error "Firstpick source changed during selection"))
            (unless (or (member choice (firstpick--table-state-candidates table-state))
                        (and pending (equal choice pending)))
              (user-error "Choose an exact Firstpick candidate"))
            (firstpick--remember state context choice)
            choice))
      (firstpick--close session))))

(provide 'firstpick)
;;; firstpick.el ends here
