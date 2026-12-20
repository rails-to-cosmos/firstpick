;;; firstpick.el --- Lazy completion with remembered choices -*- lexical-binding: t; -*-

;; Version: 0.1.0.0.20261220.2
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
Run after invalidating Emacs's completion cache.  Hook errors follow the
provider callback's calling context.")

(cl-defstruct firstpick--source generation history (active 0))
(cl-defstruct firstpick--request text timer cancel delivered)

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

(defun firstpick--stop (request)
  "Stop REQUEST's timer and cancel unfinished provider work."
  (when request
    (let ((timer (firstpick--request-timer request))
          (cancel (firstpick--request-cancel request)))
      (setf (firstpick--request-timer request) nil
            (firstpick--request-cancel request) nil)
      (when timer (cancel-timer timer))
      (when (and (functionp cancel) (not (firstpick--request-delivered request)))
        (ignore-errors (funcall cancel))))))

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
         (origin (current-buffer))
         seed candidates selected labels preceding
         (table (lambda (string predicate action)
                  (if (eq action 'metadata)
                      '(metadata (display-sort-function . identity)
                                 (cycle-sort-function . identity))
                    (complete-with-action action
                                          (if (and (eq action 'lambda) selected (equal string selected))
                                              (cons selected candidates)
                                            candidates)
                                          string predicate))))
         (live t) buffer request)
    (cl-incf (firstpick--source-active state))
    (cl-labels
        ((current-p ()
           (and live (eq state (gethash source firstpick--cache))))
         (input ()
           (with-current-buffer buffer (minibuffer-contents-no-properties)))
         (active-p (pending)
           (and (current-p) (eq request pending) (buffer-live-p buffer)
                (or (not query) (equal (firstpick--request-text pending) (input)))))
         (refresh ()
           (with-current-buffer buffer
             (completion--flush-all-sorted-completions)
             (run-hooks 'firstpick-after-update-hook)))
         (deliver (pending results)
           (when (and (active-p pending) (not (firstpick--request-delivered pending)))
             (let* ((seen (when query (make-hash-table :test #'equal)))
                    (merged (firstpick--unique (append seed (unless query initial) results) seen)))
               (setq candidates merged labels seen preceding nil selected nil)
               (setf (firstpick--request-delivered pending) t)
               (refresh))))
         (start (pending)
           (setf (firstpick--request-timer pending) nil)
           (when (and (active-p pending) (buffer-live-p origin))
             (condition-case err
                 (with-current-buffer origin
                   (let ((reply (lambda (results) (deliver pending results))))
                     (setf (firstpick--request-cancel pending)
                           (if query (funcall provider (firstpick--request-text pending) reply)
                             (funcall provider reply)))
                     (unless (active-p pending) (firstpick--stop pending))))
               (error (message "Firstpick provider failed: %s" (error-message-string err))))))
         (schedule (text updated)
           (let ((old request) (pending (make-firstpick--request :text text)))
             (setq request pending)
             (firstpick--stop old)
             (when (and updated (active-p pending)) (refresh))
             (when (active-p pending)
               (setf (firstpick--request-timer pending) (run-with-idle-timer 0 nil #'start pending)))))
         (changed (&rest _)
           (let ((text (input)))
             (unless (equal text (firstpick--request-text request))
               (let ((updated (not (equal candidates seed))))
                 (setq preceding (or labels preceding)
                       selected (and preceding (gethash text preceding) text)
                       candidates seed labels nil)
                 (schedule text updated)))))
         (forget-preceding ()
           (setq preceding nil))
         (setup ()
           (when (eq minibuffer-completion-table table)
             (setq buffer (current-buffer))
             (when query
               (add-hook 'after-change-functions #'changed nil t)
               (add-hook 'post-command-hook #'forget-preceding 90 t))
             (schedule (when query (input)) nil))))
      (unwind-protect
          (progn
            (setq seed (firstpick--seed state context initial) candidates seed)
            (let ((choice (minibuffer-with-setup-hook #'setup
                            (completing-read prompt table nil t))))
              (unless (current-p)
                (user-error "Firstpick source changed during selection"))
              (unless (or (member choice candidates) (and selected (equal choice selected)))
                (user-error "Choose an exact Firstpick candidate"))
              (firstpick--remember state context choice)
              choice))
        (setq live nil)
        (when (and query (buffer-live-p buffer))
          (with-current-buffer buffer
            (remove-hook 'after-change-functions #'changed t)
            (remove-hook 'post-command-hook #'forget-preceding t)))
        (firstpick--stop request)
        (when (and (zerop (cl-decf (firstpick--source-active state)))
                   (null (firstpick--source-history state))
                   (eq state (gethash source firstpick--cache)))
          (remhash source firstpick--cache))))))

(provide 'firstpick)
;;; firstpick.el ends here
