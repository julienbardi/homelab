# --------------------------------------------------------------------
# mk/wireguard/20_inputs.mk — WireGuard TSV Inputs & Dynamic Lists
# --------------------------------------------------------------------

# Prevent multiple inclusion of WG DAG fragments
ifndef WG_INPUTS_INCLUDED
WG_INPUTS_INCLUDED := 1

# Serialize WG subnet generation (never parallelize)
.NOTPARALLEL: $(WG_SUBNETS_MK)

# Stamp to mark WG subnet map as up-to-date
WG_SUBNETS_STAMP := $(call STAMP_PATH_FROM_KEY,wg-subnets-ok)

# Ensure WG input directory permissions before generating any WG files
$(WG_INTERFACE_LIST_STAMP): enforce-wireguard-input
$(WG_SUBNETS_MK):
$(WG_INTERFACES_TSV): enforce-wireguard-input

# --------------------------------------------------------------------
# Generated subnet map (router + NAS WG subnets)
# --------------------------------------------------------------------
WG_SUBNETS_STAMP := $(call STAMP_PATH_FROM_KEY,wg-subnets-ok)

.PHONY: wg-subnets
wg-subnets: $(WG_ROOT)/input/wg-interfaces.tsv $(INSTALL_PATH)/wg-plan-subnets.sh ensure-state-dirs | $(run_as_root)
	@$(call verbose_echo,🌐 Generating WireGuard subnet map); \
	WG_ROOT="$(WG_ROOT)" WG_SUBNETS_MK="$(WG_SUBNETS_MK)" \
		$(WG_SUDO) $(INSTALL_PATH)/wg-plan-subnets.sh
	@$(run_as_root) mkdir -p "$(dir $(WG_SUBNETS_STAMP))"
	@$(run_as_root) touch $(WG_SUBNETS_STAMP)
	@$(run_as_root) chown root:admins $(WG_SUBNETS_MK)

$(WG_SUBNETS_STAMP): wg-subnets

# Include generated WG subnet DAG fragment (only once)
-include $(WG_SUBNETS_MK)

# --------------------------------------------------------------------
# Dynamic NAS interface list
# --------------------------------------------------------------------
$(WG_INTERFACE_LIST_STAMP): $(WG_ROOT)/input/wg-interfaces.tsv ensure-state-dirs
	@$(call verbose_echo,🔧 Generating dynamic WG interface list...)
	@$(run_as_root) mkdir -p "$(dir $(WG_INTERFACE_LIST_STAMP))"
	@awk -F'\t' '$$2=="nas" && $$1!~/^#/ {print $$1}' \
		$(WG_ROOT)/input/wg-interfaces.tsv \
		| tr '\n' ' ' \
		| sed 's/ *$$//' \
		| awk '{print "WG_INTERFACES_NAS := " $$0}' \
		| $(run_as_root) tee "$(WG_INTERFACE_LIST_STAMP)" >/dev/null

# Compute NAS interface list inline at parse time. Do NOT include
# $(WG_INTERFACE_LIST_STAMP): its prerequisites are .PHONY, so including
# it makes make remake it, re-read, and remake it forever.
WG_INTERFACES_NAS := $(shell awk -F'\t' '$$2=="nas" && $$1!~/^#/ {print $$1}' $(WG_ROOT)/input/wg-interfaces.tsv | tr '\n' ' ' | sed 's/ *$$//')

endif
