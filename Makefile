EMACS ?= emacs
ELPA_TOOLS ?= $(abspath ../elpa)
.DEFAULT_GOAL := check
-include $(ELPA_TOOLS)/package.mk

.PHONY: check checkdoc test bench

check: checkdoc
check bench:
	@set -eu; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	if test "$@" = bench && test -n "$${BASE:-}"; then \
		git show "$$BASE:firstpick.el" > "$$tmp/firstpick.el"; \
	else \
		cp firstpick.el "$$tmp/"; \
	fi; \
	"$(EMACS)" -Q --batch --eval '(setq byte-compile-error-on-warn t)' \
		-f batch-byte-compile "$$tmp/firstpick.el"; \
	if test "$@" = check; then \
		"$(EMACS)" -Q --batch -L "$$tmp" -L test -l "$$tmp/firstpick.elc" \
			-l test/test-firstpick.el -f ert-run-tests-batch-and-exit; \
	fi; \
	"$(EMACS)" -Q --batch -L "$$tmp" -L test -l "$$tmp/firstpick.elc" \
		-l test/bench-firstpick.el -f firstpick-bench-run

checkdoc:
	"$(EMACS)" -Q --batch -l checkdoc \
		--eval '(setq checkdoc-autofix-flag (quote never))' \
		--eval '(checkdoc-file "firstpick.el")' \
		--eval '(when (get-buffer "*Warnings*") (kill-emacs 1))'

test:
	"$(EMACS)" -Q --batch -L test -l ./firstpick.el -l test/test-firstpick.el \
		-f ert-run-tests-batch-and-exit

.PHONY: bench-interaction
bench-interaction:
	@python3 test/bench-interaction.py --emacs "$(EMACS)"

.PHONY: bench-ranking
bench-ranking:
	@"$(EMACS)" -Q --batch -L . -L test -l ./firstpick.el \
		-l test/bench-ranking.el -f firstpick-bench-ranking-run

.PHONY: bench-query
bench-query:
	@python3 test/bench-interaction.py --emacs "$(EMACS)" --query

WASM_RUNTIME_DIR ?= ../wasm-runtime
.PHONY: bench-wasm
bench-wasm:
	@set -eu; \
	tmp=$$(mktemp -d); \
	trap 'rm -rf "$$tmp"' EXIT; \
	cp test/bench-wasm.el test/bench-wasm.wat "$$tmp/"; \
	"$(EMACS)" -Q --batch -L "$(WASM_RUNTIME_DIR)" \
		-f batch-byte-compile "$$tmp/bench-wasm.el"; \
	"$(EMACS)" -Q --batch -L "$(WASM_RUNTIME_DIR)" \
		-l "$$tmp/bench-wasm.elc" -f firstpick-bench-wasm-run
