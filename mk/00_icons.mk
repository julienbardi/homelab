# --------------------------------------------------------------------
# mk/00_icons.mk — Canonical Icon Definitions (Contract-Governed)
# --------------------------------------------------------------------
# CONTRACT:
# - Icons used across Makefiles and scripts MUST come from APPROVED_ICONS.
# - Icons MUST be raw characters (no quotes, no spaces).
# - Normalization MUST be performed via `fix-icons`.
# - Violations are non-breaking but MUST be reported by `check-icons`.
# --------------------------------------------------------------------

# Canonical approved icons (raw character whitelist)
APPROVED_ICONS := \
✅📝📦🔧🛠️✨🔄⬆️➡️🔐⚙️ℹ️⚠️❌🚀🎉📊🛡️🔍🟢🔁🚚🚨🔒🔓🔑🌐📋📥🔌🛑🚫🏁🐍🔗⚪🟦🟩🟨📜🎯📡📌📸📁💡✖🧪🎮👤👑📺📎🐳

# --------------------------------------------------------------------
# Icon Compliance Check
# --------------------------------------------------------------------
# NOTE: this recipe must stay a single logical shell invocation (one
# backslash-joined line, no comment lines inside it). Separate recipe
# lines run in separate shells, so variables set on one line are
# unbound on the next.
# VERBOSE >= 1: print the header and scan details. Default: verdict only.
.PHONY: check-icons
check-icons:
	@[ "$${VERBOSE:-0}" -ge 1 ] && $(VLOG) "🔍 Checking icon usage against canonical contract..."; \
	approved_alt="$$(printf '%s' "$(APPROVED_ICONS)" | python3 -c 'import sys; print("|".join(sys.stdin.read().strip()))')"; \
	emoji_pattern='[\x{1F000}-\x{1FAFF}\x{2600}-\x{26FF}\x{2700}-\x{27BF}\x{FE00}-\x{FE0F}]'; \
	[ "$${VERBOSE:-0}" -ge 1 ] && $(VLOG) "🔍 Scanning scripts, mk, and Makefile for non-canonical icons..."; \
	find scripts mk Makefile -type f ! -name "00_icons.mk" \( -name "*.sh" -o -name "*.mk" -o -name "Makefile" \) -print0 | \
	xargs -0 grep -nP "$$emoji_pattern" 2>/dev/null | grep -vE "$$approved_alt" > .icon_errors || true; \
	if [ -s .icon_errors ]; then \
		echo "❌ Non-canonical icon(s) detected (non-breaking):"; \
		cat .icon_errors; \
	else \
		$(VLOG) "📦 All icons comply with canonical contract"; \
	fi; \
	rm -f .icon_errors; \
	exit 0

# --------------------------------------------------------------------
# Icon Normalization
# --------------------------------------------------------------------
.PHONY: fix-icons
fix-icons:
	@echo "✨ Normalizing icons to canonical contract..."
	@find scripts mk Makefile -type f \
		! -name "00_icons.mk" \
		\( -name "*.sh" -o -name "*.mk" -o -name "Makefile" \) \
		-print0 | \
	xargs -0 sed -i \
		-e 's/💾/📥/g' \
		-e 's/🔍️/🔍/g' \
		-e 's/📄/📋/g' \
		-e 's/�/📁/g' \
		-e 's/📤/📥/g' \
		-e 's/📈/📊/g' \
		-e 's/📉/📊/g' \
		-e 's/🧩/🔧/g' \
		-e 's/🧠/🔧/g' \
		-e 's/🔎/🔍/g' \
		-e 's/🔬/🔍/g' \
		-e 's/🔥/⚠️/g' \
		-e 's/⚡/⚙️/g' \
		-e 's/👉/➡️/g' \
		-e 's/🧬/🔧/g' \
		-e 's/🆗/🟢/g' \
		-e 's/🚦/🚨/g' \
		-e 's/🛂/🛡️/g' \
		-e 's/✔/✅/g' \
		-e 's/👥//g' \
		-e 's/☐//g' \
		-e 's/🧼/✨/g' \
		-e 's/📍//g' \
		-e 's/🧹//g'

	@$(VLOG) "📝 Canonical replacements applied"
	@$(VLOG) "📦 Icons normalized to canonical contract."
