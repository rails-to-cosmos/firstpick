;;; firstpick-test-helpers.el --- Controlled minibuffer sessions -*- lexical-binding: t; -*-

;;; Commentary:
;; Run real completion sessions with deterministic timer delivery in batch Emacs.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'firstpick)

(defun firstpick-test--session (source provider inspect &optional initial &rest options)
  "Read SOURCE with PROVIDER and run INSPECT inside the minibuffer.
Offer INITIAL or a single seed and forward OPTIONS to `firstpick-read'.
Pass INSPECT a function that fires the latest idle timer once."
  (let ((overriding-terminal-local-map (make-sparse-keymap))
        start result failure)
    (define-key overriding-terminal-local-map [f10] 'firstpick-test--open-command)
    (define-key overriding-terminal-local-map [f11] 'firstpick-test--inspect-command)
    (cl-letf (((symbol-function 'firstpick-test--open-command)
               (lambda ()
                 (interactive)
                 (setq result (apply #'firstpick-read "Pick: " source 1 provider
                                     :initial (or initial '("seed")) options))))
              ((symbol-function 'firstpick-test--inspect-command)
               (lambda ()
                 (interactive)
                 (condition-case err
                     (progn
                       (should (minibufferp))
                       (funcall inspect (lambda () (funcall (prog1 start (setq start nil))))))
                   (error (setq failure err) (abort-recursive-edit)))))
              ((symbol-function 'run-with-idle-timer)
               (lambda (_seconds _repeat fn &rest args)
                 (setq start (lambda () (apply fn args)))
                 (timer-create))))
      (condition-case err
          (execute-kbd-macro [f10 f11])
        (quit (signal (car (or failure err)) (cdr (or failure err))))))
    result))

(cl-defmacro firstpick-test--with-session ((start source provider &rest options) &body body)
  "Run BODY in a minibuffer for SOURCE and PROVIDER with START bound.
Call START to fire the latest idle timer once.  OPTIONS supplies the
initial candidates and any remaining arguments to `firstpick-read'."
  (declare (indent 1) (debug ((symbolp form form &rest form) body)))
  `(firstpick-test--session ,source ,provider (lambda (,start) ,@body) ,@options))

(provide 'firstpick-test-helpers)
;;; firstpick-test-helpers.el ends here
