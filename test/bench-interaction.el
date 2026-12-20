;;; bench-interaction.el --- Exercise terminal Firstpick completion -*- lexical-binding: t; -*-

;;; Commentary:
;; Run in a disposable terminal Emacs under the PTY benchmark driver.

;;; Code:

(require 'firstpick)
(require 'icomplete)
(require 'json)

(defconst firstpick-interaction--query "Z")
(defconst firstpick-interaction--per-query (equal (getenv "FIRSTPICK_PER_QUERY") "1"))
(defvar firstpick-interaction--items nil)
(defvar firstpick-interaction--generation 1)
(defvar firstpick-interaction--runs 0)
(defvar firstpick-interaction--start nil)
(defvar firstpick-interaction--phases nil)
(defvar firstpick-interaction--reply nil)
(defvar firstpick-interaction--table nil)
(defvar firstpick-interaction--page nil)

(defun firstpick-interaction--send (stage &optional data)
  "Send STAGE with DATA to the PTY after preceding display output."
  (send-string-to-terminal
   (concat "\e]777;firstpick;" (json-serialize (list :stage stage :data data)) "\a")))

(defun firstpick-interaction--clock ()
  "Read elapsed time and GC counters."
  (list (float-time) gcs-done gc-elapsed))

(defun firstpick-interaction--mark (phase)
  "Record time and GC since command entry at PHASE."
  (cl-destructuring-bind (seconds gcs gc-seconds)
      (cl-mapcar #'- (firstpick-interaction--clock) firstpick-interaction--start)
    (setq firstpick-interaction--phases
          (plist-put firstpick-interaction--phases phase
                     (list :ms (* 1000 seconds) :gc-count gcs
                           :gc-ms (* 1000 gc-seconds))))))

(defun firstpick-interaction--fingerprint (candidates)
  "Return a digest of ordered CANDIDATES."
  (secure-hash 'sha256 (mapconcat #'identity candidates "\n")))

(defun firstpick-interaction--choice ()
  "Return the eligible Zebra ID for the current generation."
  (if (= firstpick-interaction--generation 1) "Zebra-original" "Zebra-edited"))

(defun firstpick-interaction--input ()
  "Mark the first completed query before publication."
  (when (and (not (plist-get firstpick-interaction--phases :input))
             (equal (minibuffer-contents-no-properties) firstpick-interaction--query))
    (redisplay t)
    (firstpick-interaction--mark :input)
    (firstpick-interaction--send "input")))

(defun firstpick-interaction--deliver ()
  "Publish the pending provider reply after the input command returns."
  (firstpick-interaction--mark :delivery-start)
  (funcall firstpick-interaction--reply firstpick-interaction--items)
  (redisplay t)
  (firstpick-interaction--mark :delivery)
  (when firstpick-interaction--per-query
    ;; Accepting a completion can replace the query before the prompt exits.
    (setq firstpick-interaction--table (all-completions "" firstpick-interaction--table)))
  (unless (equal (minibuffer-contents-no-properties) firstpick-interaction--query)
    (error "Provider changed the typed query"))
  (let ((suffix (substring (firstpick-interaction--choice) 1)))
    (unless (string-search suffix (or (overlay-get icomplete-overlay 'after-string) ""))
      (error "Delivered candidate missing from the Icomplete display")))
  (firstpick-interaction--send "delivery"))

(defun firstpick-interaction--publish ()
  "Schedule delivery after the query has been handled."
  (interactive)
  (unless (and firstpick-interaction--reply
               (plist-get firstpick-interaction--phases :input))
    (error "Publication requires acknowledgment of the first input"))
  (run-at-time 0 nil #'firstpick-interaction--deliver))

(defun firstpick-interaction--setup ()
  "Install local terminal probe keys and a test-only display refresh."
  (let ((map (make-sparse-keymap)))
    (keymap-set map "C-c p" #'firstpick-interaction--publish)
    (use-local-map (make-composed-keymap map (current-local-map))))
  (add-hook 'firstpick-after-update-hook #'icomplete-post-command-hook nil t)
  (add-hook 'post-command-hook #'firstpick-interaction--input 90 t))

(defun firstpick-interaction--provider (reply)
  "Save REPLY and report the first displayed shortlist from provider idle time."
  (setq firstpick-interaction--reply reply)
  (with-selected-window (active-minibuffer-window)
    (setq firstpick-interaction--table minibuffer-completion-table)
    (icomplete-post-command-hook)
    (redisplay t)
    (firstpick-interaction--mark :page)
    (setq firstpick-interaction--page (all-completions "" minibuffer-completion-table))
    (unless (string-search (car firstpick-interaction--page)
                           (or (overlay-get icomplete-overlay 'after-string) ""))
      (error "First candidate missing from the Icomplete display")))
  (firstpick-interaction--send "page")
  nil)

(defun firstpick-interaction--request (query reply)
  "Prepare a source-wide search for QUERY that publishes via REPLY."
  (cond
   ((string-empty-p query) (firstpick-interaction--provider reply))
   ((equal query firstpick-interaction--query)
    (setq firstpick-interaction--reply
          (lambda (items) (funcall reply (all-completions query items))))
    (firstpick-interaction--send "requested")))
  nil)

(defun firstpick-interaction--read ()
  "Run and verify one terminal completion sample."
  (interactive)
  (let* ((scenario (cond ((zerop firstpick-interaction--runs) "first")
                         ((= firstpick-interaction--generation 1) "warm")
                         (t "edited")))
         (items firstpick-interaction--items)
         (choice (firstpick-interaction--choice))
         (initial (take firstpick-cache-size items)))
    (setq firstpick-interaction--phases nil
          firstpick-interaction--reply nil
          firstpick-interaction--start (firstpick-interaction--clock))
    (let ((result (minibuffer-with-setup-hook (:append #'firstpick-interaction--setup)
                    (apply #'firstpick-read "Pick: " 'interaction firstpick-interaction--generation
                           (if firstpick-interaction--per-query
                               #'firstpick-interaction--request
                             #'firstpick-interaction--provider)
                           :initial initial (when firstpick-interaction--per-query '(:query t))))))
      (redisplay t)
      (firstpick-interaction--mark :exit)
      (firstpick-interaction--send "exit")
      (let* ((expected (if (equal scenario "warm") (cons choice (butlast items)) items))
             (actual (all-completions "" firstpick-interaction--table))
             (matches (all-completions firstpick-interaction--query firstpick-interaction--table))
             (eager (all-completions firstpick-interaction--query items))
             (expected-page (take firstpick-cache-size expected))
             (eligible (if firstpick-interaction--per-query
                           (delete-dups (append expected-page eager nil))
                         expected)))
        (unless (and (equal result choice) (equal matches (list choice))
                     (equal firstpick-interaction--page expected-page)
                     (equal actual eligible)
                     (equal matches eager))
          (error "Candidate or selection mismatch in %s" scenario))
        (firstpick-interaction--send
         "record" (list :scenario scenario :generation firstpick-interaction--generation
                        :choice result :count (length items) :published (length actual)
                        :match-fingerprint (firstpick-interaction--fingerprint matches)
                        :page-count (length firstpick-interaction--page)
                        :page-fingerprint (firstpick-interaction--fingerprint firstpick-interaction--page)
                        :fingerprint (firstpick-interaction--fingerprint actual)
                        :phases firstpick-interaction--phases)))
      (setq firstpick-interaction--table nil firstpick-interaction--reply nil)
      (cl-incf firstpick-interaction--runs))))

(defun firstpick-interaction--edit ()
  "Replace the off-page Zebra ID and advance the source generation."
  (interactive)
  (cl-incf firstpick-interaction--generation)
  (setcar (last firstpick-interaction--items) (firstpick-interaction--choice))
  (firstpick-interaction--send "edited"))

(defun firstpick-interaction-run ()
  "Initialize the disposable interactive workload and signal readiness."
  (let ((size (string-to-number (getenv "FIRSTPICK_INTERACTION_SIZE"))))
    (setq firstpick-interaction--items
          (append (cl-loop for i from 1 below size collect (format "Item-%06d" i))
                  (list (firstpick-interaction--choice)))))
  (setq icomplete-with-completion-tables t
        icomplete-show-matches-on-no-input t
        icomplete-hide-common-prefix nil
        icomplete-compute-delay 0
        completion-styles '(basic))
  (icomplete-mode 1)
  (keymap-global-set "C-c j" #'firstpick-interaction--read)
  (keymap-global-set "C-c e" #'firstpick-interaction--edit)
  (firstpick-interaction--send "ready"
                             (list :emacs emacs-version :frontend "icomplete"
                                   :cache-size firstpick-cache-size)))

(add-hook 'emacs-startup-hook #'firstpick-interaction-run)

(provide 'bench-interaction)
;;; bench-interaction.el ends here
