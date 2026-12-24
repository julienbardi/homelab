# mk/44_dohspeedtest.mk
# DoHSpeedTest (dnsspeedtest.bardi.ch) — vendored static site.
# Upstream: https://github.com/BrainicHQ/DoHSpeedTest (GPL-3.0, no releases).
# Vendored at commit 43aac217c6e0dfa478e3f19b823ec7dcb94b1e32 (2026-10-07).
# Client-side only: browser queries DoH endpoints directly; no backend.
# CDN dependencies (Tailwind, Chart.js, buttons.github.io) are allowed by
# the relaxed CSP in config/caddy/Caddyfile — see the @dohspeedtest handle.

DOHSPEEDTEST_WEB_SRC  := $(REPO_ROOT)/web/dohspeedtest
DOHSPEEDTEST_WEB_DEST := /var/www/dohspeedtest

DOHSPEEDTEST_WEB_HTML := \
	index.html

DOHSPEEDTEST_WEB_ASSETS := \
	script.js \
	loading.gif \
	robots.txt \
	sitemap.xml \
	llms.txt \
	LICENSE \
	favicon/android-chrome-192x192.png \
	favicon/android-chrome-512x512.png \
	favicon/apple-touch-icon.png \
	favicon/favicon-16x16.png \
	favicon/favicon-32x32.png \
	favicon/favicon.ico \
	favicon/site.webmanifest

DOHSPEEDTEST_WEB_FILES := \
	$(DOHSPEEDTEST_WEB_HTML) \
	$(DOHSPEEDTEST_WEB_ASSETS)

.PHONY: dohspeedtest-web-lint

dohspeedtest-web-lint:
	@set -eu; \
	for file in $(DOHSPEEDTEST_WEB_HTML); do \
		path="$(DOHSPEEDTEST_WEB_SRC)/$$file"; \
		test -f "$$path" || { \
			echo "❌ missing file: $$path" >&2; \
			exit 1; \
		}; \
		grep -q '<!DOCTYPE html>' "$$path" || { \
			echo "❌ invalid html: $$path (missing <!DOCTYPE html>)" >&2; \
			exit 1; \
		}; \
	done; \
	for file in $(DOHSPEEDTEST_WEB_ASSETS); do \
		test -f "$(DOHSPEEDTEST_WEB_SRC)/$$file" || { \
			echo "❌ missing asset: $(DOHSPEEDTEST_WEB_SRC)/$$file" >&2; \
			exit 1; \
		}; \
	done

.PHONY: dohspeedtest-web-dirs

dohspeedtest-web-dirs: | $(run_as_root) $(ENSURE_DIRS)
	@rc=0; \
	$(run_as_root) $(ENSURE_DIRS) \
		$(DOHSPEEDTEST_WEB_DEST) $(ROOT_UID) $(ROOT_GID) 0755 \
		$(DOHSPEEDTEST_WEB_DEST)/favicon $(ROOT_UID) $(ROOT_GID) 0755 \
		|| rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
	*) exit "$$rc" ;; \
	esac

.PHONY: dohspeedtest-web

dohspeedtest-web: \
	dohspeedtest-web-lint \
	dohspeedtest-web-dirs
	@set -eu; \
	changed=0; \
	for file in $(DOHSPEEDTEST_WEB_FILES); do \
		src="$(DOHSPEEDTEST_WEB_SRC)/$$file"; \
		dst="$(DOHSPEEDTEST_WEB_DEST)/$$file"; \
		rc=0; \
		$(call install_file,$$src,$$dst,$(ROOT_UID),$(ROOT_GID),0644) \
		|| rc=$$?; \
		case "$$rc" in \
		$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)) ;; \
		$(INSTALL_IF_CHANGED_EXIT_CHANGED)) changed=1 ;; \
		*) exit "$$rc" ;; \
		esac; \
	done; \
	if [ "$$changed" -eq 1 ] && [ "$(VERBOSE)" -ge 1 ]; then \
		echo "✅ dnsspeedtest.bardi.ch content updated"; \
	fi
