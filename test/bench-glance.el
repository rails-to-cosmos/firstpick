;;; bench-glance.el --- Exercise org-glance in disposable terminals -*- lexical-binding: t; -*-

;;; Commentary:
;; Loaded after bench-picker-terminal by bench-glance.py.

;;; Code:

(require 'firstpick)

(defvar firstpick-glance--checking nil)
(defvar firstpick-glance--ready nil)

(defun firstpick-glance--twins ()
  "Add linked headlines with identical labels after the timed samples."
  (interactive)
  (dolist (id '("twin-a" "twin-b"))
    (org-glance-graph:add org-glance-graph
                          (org-glance-test:headline id "* TODO Twin :bench:"
                                                    "A [[https://example.com][link]].")))
  (setq firstpick-glance--checking t)
  (org-glance-terminal-bench--signal "twins"))

(defun firstpick-glance--accepted (id)
  "Check the actual ID at the action boundary before any side effects."
  (let ((tag (equal org-glance-terminal-bench--command "overview"))
        (filtered org-glance-filter-spec))
    (unless (equal id (cond (tag "zebra") (filtered "bench-zebra") (t "twin-b")))
      (error "Wrong selection %S" id))
    (when (equal org-glance-terminal-bench--command "materialize")
      (setq org-glance-filter-spec (org-glance-filter:set-substring nil "Zebra")))
    (setq org-glance-terminal-bench--start nil)
    (org-glance-terminal-bench--signal (cond (tag "tag") (filtered "zebra") (t "twin")))
    (current-buffer)))

(defun firstpick-glance--read (read prompt collection &rest args)
  "Adapt the fixture's PROMPT and COLLECTION, passing other ARGS to READ."
  (if (not org-glance-terminal-bench--command)
      (apply read prompt collection args)
    (let* ((command org-glance-terminal-bench--command)
           (org-glance-terminal-bench--command nil)
           (headlines (consp (car collection)))
           (label (if headlines #'car #'identity))
           (seed (cl-loop for entry in collection repeat 100 collect (funcall label entry)))
           (firstpick-glance--ready nil))
      (when (and firstpick-glance--checking headlines)
        (if org-glance-filter-spec
            (unless (and (= 1 (length collection))
                         (equal "bench-zebra" (org-glance-headline-metadata:id (cdar collection))))
              (error "Filter mismatch"))
          (dolist (id '("twin-a" "twin-b"))
            (unless (assoc (concat "[bench] Twin ·" id) collection)
              (error "Missing disambiguation for %s" id)))))
      ;; The fixture only appends rows, so each edit changes the count.
      (firstpick-read
       prompt (list command org-glance-filter-spec) (length collection)
       (lambda (text deliver)
         (unless (string-empty-p text)
           (let* ((case-fold-search t) (pattern (regexp-quote text))
                  (matches (cl-loop for entry in collection
                                    for name = (funcall label entry)
                                    when (string-match-p pattern name) collect name)))
             (funcall deliver matches)
             (with-current-buffer (window-buffer (active-minibuffer-window))
               (setq firstpick-glance--ready t vertico--input nil)
               (vertico--exhibit)
               (when (and firstpick-glance--checking (member text '("twin-b" "z")))
                 (unless (and (= 1 (length matches)) (= vertico--total 1))
                   (error "Unexpected matches for %s" text))
                 (org-glance-terminal-bench--signal "hit")))))
         nil)
       :initial seed :query t))))

(defun firstpick-glance--display-p (&rest _)
  "Check the untimed first page and wait for the refreshed query."
  (when (minibufferp)
    (if (string-empty-p (minibuffer-contents-no-properties))
        (progn
          (when firstpick-glance--checking
            (let ((expected (cl-loop for entry in org-glance-terminal-bench--collection
                                     repeat 100 collect (if (consp entry) (car entry) entry))))
              (unless (equal expected vertico--candidates)
                (error "First page changed candidate order or eligibility"))))
          t)
      (and firstpick-glance--ready (not firstpick-glance--checking)))))

(defun firstpick-glance--install ()
  "Install fixture adapters after the keyboard probes."
  (keymap-global-set "C-c t" #'firstpick-glance--twins)
  (advice-add 'completing-read :around #'firstpick-glance--read '((depth . 50)))
  (advice-add 'org-glance-terminal-bench--display :before-while #'firstpick-glance--display-p)
  (advice-add 'org-glance-material:open-link :override
              (lambda (headline) (firstpick-glance--accepted (org-glance-headline:id headline))))
  (advice-add 'org-glance-material:open :override
              (lambda (_graph id &rest _args) (firstpick-glance--accepted id)))
  (advice-add 'org-glance-overview:visit-default :override
              (lambda (_ spec) (firstpick-glance--accepted (org-glance-filter:sole-tag spec)))))

(advice-add 'org-glance-terminal-bench:run :after #'firstpick-glance--install)
;;; bench-glance.el ends here
