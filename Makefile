# Makefile for perlfoundation.org (Hugo site)

HUGO ?= hugo

# DOCKER=1 runs Hugo from the official image instead of a local install, at the
# minimum version in config/_default/module.toml (kept equal to the CI pin), so
# there is no extra version string to sync. The repo is mounted at its own host
# path so absolute paths inside it (e.g. the default LINKCHECK_DIR) resolve the
# same in the container; paths outside the repo are not mounted. `make serve`
# then skips Tailscale and serves on localhost:$(HUGO_PORT) (a fixed port).
#: DOCKER=1: run Hugo, and `make test-e2e`'s browser, in Docker (Colima on macOS)
DOCKER ?= 0
#: HUGO_PORT=N: port for `make serve DOCKER=1` (default 1313)
HUGO_PORT ?= 1313
HUGO_VERSION := $(shell sed -n 's/^[[:space:]]*min = "\([0-9][0-9.]*\)"[[:space:]]*$$/\1/p' config/_default/module.toml)
HUGO_IMAGE ?= ghcr.io/gohugoio/hugo:v$(HUGO_VERSION)
# On macOS the container runs under Colima: start it if needed and use its
# Docker context explicitly, whatever the current default context is.
ifeq ($(shell uname -s),Darwin)
DOCKER_CLI = { command -v colima >/dev/null 2>&1 || { echo "colima not found; brew install colima docker"; exit 1; }; colima status >/dev/null 2>&1 || colima start; } && docker --context colima
else
DOCKER_CLI = docker
endif
# Hugo's cache is a throwaway directory inside the container: the image's
# /cache isn't writable by the host UID, and the site uses no Hugo modules, so
# persisting it gains nothing. (A host mount from $TMPDIR also fails on macOS,
# because Colima doesn't share /var/folders with its VM.)
DOCKER_RUN = $(DOCKER_CLI) run --rm --init --cap-drop ALL --security-opt no-new-privileges -u "$$(id -u):$$(id -g)" -e HUGO_CACHEDIR=/tmp/hugo_cache -v "$(CURDIR):$(CURDIR)" -w "$(CURDIR)"
ifeq ($(DOCKER),1)
ifeq ($(HUGO_VERSION),)
$(error DOCKER=1: could not read hugoVersion.min from config/_default/module.toml)
endif
HUGO = $(DOCKER_RUN) $(HUGO_IMAGE)
endif
# SEARCH=1 (default) builds the Pagefind search index after Hugo; SEARCH=0 skips
# it for a faster Hugo-only build. The Pagefind version is pinned in package.json
# / package-lock.json (installed with integrity checks via `npm ci`), so there is
# no version string to keep in sync here.
#: SEARCH=0: skip the Pagefind search index in `make build`
SEARCH ?= 1

# e2e tests run Playwright against a freshly built site (the config's webServer
# builds Hugo + Pagefind and serves public/; with DOCKER=1 see below).
# PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD=1
# keeps `npm ci` from downloading a browser: the pinned @playwright/test build
# is expected to be in the shared browser cache. On a fresh machine, run
# `make e2e-browser` once first to install it.
export PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD ?= 1
# With DOCKER=1, `make test-e2e` instead runs the suite in Playwright's own
# image, tagged with the pinned @playwright/test version, so no host browser is
# needed (useful where Playwright ships none, e.g. macOS 13). Hugo can't run in
# that container, so the site is built first (Docker Hugo + Pagefind) and the
# container's webServer only serves public/ (E2E_PREBUILT=1). Keep that build
# step in sync with the webServer command in playwright.config.js.
# --shm-size gives Chromium enough /dev/shm without sharing the host's IPC
# namespace (Playwright's docs suggest --ipc=host, which is less isolated).
PLAYWRIGHT_VERSION := $(shell sed -n 's/^[[:space:]]*"@playwright\/test": "\([0-9][0-9.]*\)".*$$/\1/p' package.json)
# Only for `make test-e2e DOCKER=1`, and only when PLAYWRIGHT_IMAGE isn't given:
# a range like ^1.65.0 has no matching image tag, so fail before doing any work.
ifeq ($(DOCKER)$(origin PLAYWRIGHT_IMAGE)$(PLAYWRIGHT_VERSION)$(filter test-e2e,$(MAKECMDGOALS)),1undefinedtest-e2e)
$(error DOCKER=1: could not read an exact @playwright/test version from package.json)
endif
PLAYWRIGHT_IMAGE ?= mcr.microsoft.com/playwright:v$(PLAYWRIGHT_VERSION)-noble
#: E2E_PORT=N: port for `make test-e2e DOCKER=1` (default 4173)
E2E_PORT ?= 4173

# `make` with no target prints this help menu rather than building anything.
.DEFAULT_GOAL := help

.PHONY: help
## help: list the available targets
help:
	@echo "Usage: make <target>"
	@echo
	@grep -E '^## ' $(MAKEFILE_LIST) | sed -e 's/^## //' | awk -F ': ' '{ printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2 }'
	@echo
	@echo "Options (e.g. make serve DOCKER=1):"
	@grep -E '^#: ' $(MAKEFILE_LIST) | sed -e 's/^#: //' | awk -F ': ' '{ printf "  \033[36m%-14s\033[0m %s\n", $$1, $$2 }'

.PHONY: serve
## serve: run `hugo serve`, binding to the tailnet IP if Tailscale is available
serve:
ifeq ($(DOCKER),1)
	@echo "Serving via Docker ($(HUGO_IMAGE)) on http://localhost:$(HUGO_PORT)"
	$(DOCKER_RUN) $$([ -t 0 ] && echo -it) -p 127.0.0.1:$(HUGO_PORT):$(HUGO_PORT) $(HUGO_IMAGE) serve --poll 700ms --bind 0.0.0.0 --port $(HUGO_PORT) --baseURL http://localhost:$(HUGO_PORT)
else
	@ts_ip=$$(command -v tailscale >/dev/null 2>&1 && tailscale ip -4 2>/dev/null | head -n1); \
	if [ -n "$$ts_ip" ]; then \
		echo "Tailscale detected; binding to $$ts_ip (Hugo picks an open port)"; \
		$(HUGO) serve --bind "$$ts_ip" --baseURL "http://$$ts_ip"; \
	else \
		echo "Tailscale not available; serving on localhost (Hugo picks an open port)"; \
		$(HUGO) serve; \
	fi
endif

.PHONY: build
## build: build the static site into public/ (SEARCH=1 also builds the search index; SEARCH=0 skips)
build:
	$(HUGO) --gc --minify
ifeq ($(SEARCH),1)
	npm ci
	./node_modules/.bin/pagefind --site public
endif

# Scratch build for the link checker. --baseURL / keeps internal links
# root-relative so lychee resolves them against these files (--root-dir).
LINKCHECK_DIR ?= $(CURDIR)/.linkcheck

.PHONY: linkcheck
## linkcheck: build the site and check every link for 404s (needs lychee installed)
linkcheck:
	@command -v lychee >/dev/null 2>&1 || { echo "lychee not found; see https://lychee.cli.rs/installation/"; exit 1; }
	$(HUGO) --gc --minify --baseURL / --destination "$(LINKCHECK_DIR)"
	lychee --config lychee.toml --root-dir "$(LINKCHECK_DIR)" "$(LINKCHECK_DIR)"

.PHONY: node_modules
## node_modules: install pinned Node deps (Pagefind + Playwright) via npm ci
node_modules:
	npm ci

.PHONY: e2e-browser
## e2e-browser: download the Playwright browser (run once on a fresh machine)
e2e-browser:
	PLAYWRIGHT_SKIP_BROWSER_DOWNLOAD= npx playwright install chromium

.PHONY: test-e2e
## test-e2e: run the Playwright e2e suite (builds + serves the site itself)
ifeq ($(DOCKER),1)
test-e2e: node_modules
	$(HUGO) --gc --minify --baseURL http://localhost:$(E2E_PORT)/
	./node_modules/.bin/pagefind --site public
	$(DOCKER_RUN) --shm-size=1g -e HOME=/tmp -e E2E_PREBUILT=1 -e E2E_PORT=$(E2E_PORT) $(PLAYWRIGHT_IMAGE) ./node_modules/.bin/playwright test
else
test-e2e: node_modules
	npm run test:e2e
endif

.PHONY: test-e2e-ui
## test-e2e-ui: run the e2e suite in Playwright's interactive UI mode
test-e2e-ui: node_modules
	npx playwright test --ui
