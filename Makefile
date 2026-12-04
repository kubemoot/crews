# The one local command: what CI's short gate runs (scripts/verify.sh). CI calls the same
# script per project, and the pre-push hook (.pre-commit-config.yaml) calls it for the
# projects a push changed.
.PHONY: verify verify-changed verify-release-scripts verify-oguide-search

verify: ## Every project
	scripts/verify.sh all

verify-changed: ## The projects changed since origin/main
	scripts/verify.sh

verify-release-scripts: ## Release scripts, chart render tests, brand copies, Python lint
	scripts/verify.sh release-scripts

verify-oguide-search: ## The O'guide search server (Go): tidy, lint, tests
	scripts/verify.sh oguide-search
