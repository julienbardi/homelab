# mk/42_bardi-web.mk

BARDI_WEB_SRC  := $(REPO_ROOT)/web/bardi
BARDI_WEB_DEST := /var/www/bardi

BARDI_LOGO := $(BARDI_WEB_SRC)/logo.png

BARDI_WEB_HTML := \
	index.html \
	authentik.html \
	netbird.html \
	pqc.html \
	pqc-server.html \
	privacy.html \
	terms.html

BARDI_WEB_ASSETS := \
	logo.png \
	favicon.png \
	favicon.ico

BARDI_WEB_FILES := \
	$(BARDI_WEB_HTML) \
	$(BARDI_WEB_ASSETS)

.PHONY: bardi-web-assets-lint

bardi-web-assets-lint:
	@if ! command -v magick >/dev/null 2>&1; then \
		echo "❌ ImageMagick is not installed"; \
		echo ""; \
		echo "Install with:"; \
		echo "  sudo apt update && sudo apt install imagemagick"; \
		exit 1; \
	fi
	@test -f "$(BARDI_LOGO)" || { \
		echo "❌ missing logo: $(BARDI_LOGO)"; \
		exit 1; \
	}

$(BARDI_WEB_SRC)/favicon.png: $(BARDI_LOGO)
	@magick "$<" -resize 192x192 "$@"

$(BARDI_WEB_SRC)/favicon.ico: $(BARDI_LOGO)
	@magick "$<" -define icon:auto-resize=16,32,48 "$@"

.PHONY: bardi-web-assets
bardi-web-assets: \
	bardi-web-assets-lint \
	$(BARDI_WEB_SRC)/favicon.png \
	$(BARDI_WEB_SRC)/favicon.ico

.PHONY: bardi-web

bardi-web: \
	bardi-web-assets \
	bardi-web-lint \
	bardi-web-dirs
	@set -eu; \
	changed=0; \
	for file in $(BARDI_WEB_FILES); do \
		src="$(BARDI_WEB_SRC)/$$file"; \
		dst="$(BARDI_WEB_DEST)/$$file"; \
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
		echo "✅ bardi.ch web content updated"; \
	fi

.PHONY: bardi-web-lint

bardi-web-lint:
	@set -eu; \
	for file in $(BARDI_WEB_HTML); do \
		path="$(BARDI_WEB_SRC)/$$file"; \
		test -f "$$path" || { \
			echo "❌ missing file: $$path" >&2; \
			exit 1; \
		}; \
		grep -q '<!DOCTYPE html>' "$$path" || { \
			echo "❌ invalid html: $$path (missing <!DOCTYPE html>)" >&2; \
			exit 1; \
		}; \
	done

.PHONY: bardi-web-dirs

bardi-web-dirs: | $(run_as_root) $(ENSURE_DIRS)
	@rc=0; \
	$(run_as_root) $(ENSURE_DIRS) \
		$(BARDI_WEB_DEST) \
		$(ROOT_UID) \
		$(ROOT_GID) \
		0755 \
		|| rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
	*) exit "$$rc" ;; \
	esac

.PHONY: websites

websites: \
	bardi-web \
	melina-web