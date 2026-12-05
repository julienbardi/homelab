# mk/42_bardi-web.mk

# Public Website (bardi.ch)
BARDI_WEB_SRC  := $(REPO_ROOT)/web/bardi
BARDI_WEB_DEST := /var/www/bardi

BARDI_WEB_FILES := \
	index.html \
	pqc.html

.PHONY: bardi-web
bardi-web: bardi-web-lint bardi-web-dirs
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

.PHONY: bardi-web-lint
bardi-web-lint:
	@set -eu; \
	for file in $(BARDI_WEB_FILES); do \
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

.PHONY: bardi-web-show
bardi-web-show:
	@printf '%s\n' $(BARDI_WEB_FILES)
