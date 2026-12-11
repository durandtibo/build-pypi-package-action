SHELL = /bin/bash

# .make/ is not exported in the release archive (see .gitattributes), so skip it when it is missing.
-include .make/all.mk

.PHONY: check-export
check-export: ## Check that the archive has the files the action needs and ignores the unused directories
	./dev/check_export.sh

.PHONY: check-readme
check-readme: ## Check that README.md documents the inputs and outputs of action.yaml
	./dev/check_readme.sh

.PHONY: test
test: check-export check-readme ## Run the local tests (the action itself is tested by GitHub Actions)

.PHONY: all
all: format lint test ## Format, lint and test

.PHONY: clean
clean: ## Remove the temporary files (see .gitignore)
	rm -f ./*.tmp ./*.bak ./*.log
