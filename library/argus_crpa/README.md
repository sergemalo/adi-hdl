# argus_crpa: CRPA modules used by RnP

Copies of CRPA's RTL, used by both RnP chains (plan D1: one source for the RX
and TX instances). They are copied, never shared or imported: CRPA's repository
stays read only.

Origin: `~/w/adi-hdl`, branch `2023_R2_p1_SM`, `projects/fmcomms5/zc702/`.

| File | CRPA commit | Changed in RnP |
|---|---|---|
| `iq_override.v` | `0ffab9d45` | no |
| `axi_iq_ctrl.v` | `0ffab9d45` | no |

Rules:

- A file is first committed byte-identical to CRPA's, alone in its commit.
- Any change comes in a later commit of its own and is listed in the table
  above, with the issue that made it.
- The modules are plain Verilog, used as block-design module references (as on
  CRPA). `axi_iq_ctrl.v` needs `library/common/up_axi.v`.
- Benches and checks live in `sim/`. IQO (rung D.2, ARGUS-115):
  `sim/run_iqo_sims.sh` (Vivado 2026.1 xsim, python3 stdlib).

Users: RX IQO (ARGUS-115); later the TX IQO, and FIR and PHASE (both chains).
Architecture: [RnP FPGA architecture](https://docs.google.com/document/d/1nIzCMTjgPtm3xxqsx5gFfC1N4cBrawC1t2JvFQwO0n4/edit), sections 2, 3 and 10.
