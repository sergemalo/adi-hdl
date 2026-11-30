# RnP ARGUS-108: implementation-only constraints (system_project.tcl sets
# USED_IN_SYNTHESIS false: during synthesis the cores' cells don't exist yet).
#
# Both axi_ad9361 cores are built without an IDELAYCTRL (system_bd.tcl,
# IODELAY_CTRL 0): their RX input delays run in COUNT mode, where UG571 v1.16
# says not to use one. ad_data_in.v still tags each IDELAYE3 with its core's
# IODELAY_GROUP, and the placer's DRC PLIDC-1 rejects a group with delays and
# no IDELAYCTRL (build of 3db4128ca, 2026-11-30). Clearing the group on the 14
# delays clears it: on that build's opt checkpoint, PLIDC-1 2 -> 0 and the
# default DRC deck 0 errors.
set_property IODELAY_GROUP {} [get_cells -hier -filter {REF_NAME == IDELAYE3 && NAME =~ *axi_ad9361_*}]
