;;; firstpick-test-helpers.el --- Controlled minibuffer sessions -*- lexical-binding: t; -*-

;;; Commentary:
;; Run real completion sessions with deterministic timer delivery in batch Emacs.

;;; Code:

(require 'cl-lib)
(require 'ert)
(require 'firstpick)

(defun firstpick-test--session (source provider inspect &optional initial)
  "Read SOURCE with PROVIDER and run INSPECT inside the minibuffer.
Offer INITIAL or a single seed.  Pass INSPECT a function to fire the timer."
  (let ((overriding-terminal-local-map (make-sparse-keymap))
        start result failure)
    (define-key overriding-terminal-local-map [f10] 'firstpick-test--open-command)
    (define-key overriding-terminal-local-map [f11] 'firstpick-test--inspect-command)
    (cl-letf (((symbol-function 'firstpick-test--open-command)
               (lambda ()
                 (interactive)
                 (setq result (firstpick-read "Pick: " source 1 provider
                                              :initial (or initial '("seed"))))))
              ((symbol-function 'firstpick-test--inspect-command)
               (lambda ()
                 (interactive)
                 (condition-case err
                     (progn (should (minibufferp)) (funcall inspect start))
                   (error (setq failure err) (abort-recursive-edit)))))
              ((symbol-function 'run-with-idle-timer)
               (lambda (_seconds _repeat fn &rest args)
                 (setq start (lambda () (apply fn args)))
                 (timer-create))))
      (condition-case err
          (execute-kbd-macro [f10 f11])
        (quit (signal (car (or failure err)) (cdr (or failure err))))))
    result))

(provide 'firstpick-test-helpers)
;;; firstpick-test-helpers.el ends here
