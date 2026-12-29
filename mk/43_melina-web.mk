# mk/43_melina-web.mk

###############################################################################
# Melina Website (melina.bardi.ch)
###############################################################################
MELINA_WEB_SRC := $(REPO_ROOT)/web/melina
MELINA_WEB_DEST := /var/www/melina

MELINA_LOGO := $(MELINA_WEB_SRC)/artwork/self-portrait.jpg

MELINA_WEB_HTML := \
	index.html

MELINA_WEB_ASSETS := \
	style.css \
	favicon.png \
	favicon.ico \
	artwork/self-portrait.jpg \
	artwork/self-portrait.webp

MELINA_WEB_FILES := \
	$(MELINA_WEB_HTML) \
	$(MELINA_WEB_ASSETS)

$(MELINA_WEB_SRC)/favicon.png: $(MELINA_LOGO) mk/43_melina-web.mk
	@magick "$<" -resize 192x192 -strip "$@"

$(MELINA_WEB_SRC)/favicon.ico: $(MELINA_LOGO)
	@magick "$<" -define icon:auto-resize=16,32,48 -strip "$@"

MELINA_PORTRAIT_JPG  := $(MELINA_WEB_SRC)/artwork/self-portrait.jpg
MELINA_PORTRAIT_WEBP := $(MELINA_WEB_SRC)/artwork/self-portrait.webp

$(MELINA_PORTRAIT_WEBP): $(MELINA_PORTRAIT_JPG) mk/43_melina-web.mk
	@magick "$<" -strip -quality 80 "$@"

.PHONY: melina-web-assets-lint

melina-web-assets-lint:
	@if ! command -v magick >/dev/null 2>&1; then \
		echo "❌ ImageMagick is not installed"; \
		echo ""; \
		echo "Install with:"; \
		echo "  sudo apt update && sudo apt install imagemagick"; \
		exit 1; \
	fi
	@test -f "$(MELINA_LOGO)" || { \
		echo "❌ missing logo: $(MELINA_LOGO)"; \
		exit 1; \
	}
	@test -f "$(MELINA_WEB_SRC)/artwork/self-portrait.jpg" || { \
		echo "❌ missing artwork"; \
		exit 1; \
	}

.PHONY: melina-web-assets

melina-web-assets: \
	prereqs-ok \
	melina-web-assets-lint \
	$(MELINA_WEB_SRC)/favicon.png \
	$(MELINA_WEB_SRC)/favicon.ico \
	$(MELINA_PORTRAIT_WEBP)

.PHONY: melina-web-lint

melina-web-lint:
	@set -eu; \
	for file in $(MELINA_WEB_HTML); do \
		path="$(MELINA_WEB_SRC)/$$file"; \
		test -f "$$path" || { \
			echo "❌ missing file: $$path" >&2; \
			exit 1; \
		}; \
		grep -q '<!DOCTYPE html>' "$$path" || { \
			echo "❌ invalid html: $$path (missing <!DOCTYPE html>)" >&2; \
			exit 1; \
		}; \
	done

.PHONY: melina-web-dirs

melina-web-dirs: | $(run_as_root) $(ENSURE_DIRS)
	@rc=0; \
	$(run_as_root) $(ENSURE_DIRS) \
		$(MELINA_WEB_DEST) \
		$(ROOT_UID) \
		$(ROOT_GID) \
		0755 \
		|| rc=$$?; \
	case "$$rc" in \
	$(INSTALL_IF_CHANGED_EXIT_UNCHANGED)|$(INSTALL_IF_CHANGED_EXIT_CHANGED)) ;; \
	*) exit "$$rc" ;; \
	esac

.PHONY: melina-web

melina-web: \
	melina-web-assets \
	melina-web-lint \
	melina-web-dirs
	@set -eu; \
	changed=0; \
	for file in $(MELINA_WEB_FILES); do \
		src="$(MELINA_WEB_SRC)/$$file"; \
		dst="$(MELINA_WEB_DEST)/$$file"; \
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
		echo "✅ melina.bardi.ch content updated"; \
	fi

.PHONY: melina-web-show

melina-web-show:
	@printf '%s\n' $(MELINA_WEB_FILES)
