# argus_crpa: CRPA modules used by RnP

Copies of CRPA's RTL, used by both RnP chains (plan D1: one source for the RX
and TX instances). They are copied, never shared or imported: CRPA's repository
stays read only.

Origin: `~/w/adi-hdl`, branch `2023_R2_p1_SM`, `projects/fmcomms5/zc702/`.

| File | CRPA commit (the file's last) | Changed in RnP |
|---|---|---|
| `iq_override.v` | `0ffab9d45` | no |
| `axi_iq_ctrl.v` | `0ffab9d45` | ARGUS-122: `ID_VALUE` parameter (default "IQC8") |
| `fir_i0.v` | `b68b69e9d` | no |
| `fir_bank.v` | `cc0707254` | ARGUS-117: `sat_0..7` out |
| `chan_delay.v` | `cc0707254` | no |
| `axi_fir_ctrl.v` | `854dbecf5` | ARGUS-117: reset and power-up to identity; ARGUS-122: `ID_VALUE` parameter (default "FIR8") |
| `phase_rot.v` | `3c718527e` | ARGUS-117: `i_sat`, `q_sat` |
| `phase_bank.v` | `091495d2b` | ARGUS-117: `sat_0..7` out |
| `axi_phase_ctrl.v` | `091495d2b` | ARGUS-122: `ID_VALUE` parameter (default "PHG4") |

Rules:

- A file is first committed byte-identical to CRPA's, alone in its commit.
- Any change comes in a later commit of its own and is listed in the table
  above, with the issue that made it.
- The modules are plain Verilog, used as block-design module references (as on
  CRPA). `axi_iq_ctrl.v` needs `library/common/up_axi.v`.
- Benches and checks live in `sim/`. IQO (rung D.2, ARGUS-115):
  `sim/run_iqo_sims.sh` (Vivado 2026.1 xsim, python3 stdlib).
  FIR and PHASE (rung D.3, ARGUS-117): `sim/run_fp_sims.sh`, which also runs
  CRPA's unmodified files (from the byte-identical commit `18cf53d69`) beside
  ours.
  Per-instance IDs (ARGUS-122): `sim/run_id_sims.sh`, with the IDs read from
  `projects/fmcomms5/zcu102/system_bd.tcl`'s table.

Users: `../argus_chain/rx_chain.v` (RX IQO, FIR and PHASE: ARGUS-115, ARGUS-117;
the chain ARGUS-121, rung D.8) and `../argus_chain/tx_chain.v` (ARGUS-120, rungs
D.6 to D.8); the controllers are block-design cells of
`projects/fmcomms5/zcu102/system_bd.tcl` (ARGUS-121).
Architecture: [RnP FPGA architecture](https://docs.google.com/document/d/1nIzCMTjgPtm3xxqsx5gFfC1N4cBrawC1t2JvFQwO0n4/edit), sections 2, 3 and 10.
