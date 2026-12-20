;; -*- lexical-binding: t; -*-

(require 'package)

(let ((desc (with-temp-buffer
              (insert-file-contents "firstpick.el")
              (package-buffer-info))))
  (package (symbol-name (package-desc-name desc))
           (package-version-join (package-desc-version desc))
           (package-desc-summary desc))
  (dolist (requirement (package-desc-reqs desc))
    (depends-on (symbol-name (car requirement))
                (package-version-join (cadr requirement)))))

(website-url "https://github.com/rails-to-cosmos/firstpick")
(package-file "firstpick.el")
(files "firstpick.el")
(keywords "convenience")

(eask-defcommand test
  "Run the Firstpick ERT suite against this checkout."
  (add-to-list 'load-path (expand-file-name "test"))
  (load (expand-file-name "firstpick.el") nil t)
  (load (expand-file-name "test/test-firstpick.el") nil t)
  (ert-run-tests-batch-and-exit))
