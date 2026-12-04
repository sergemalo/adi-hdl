# argus_chain: RnP's own datapath modules

RnP's own RTL for the RX and TX chains, beside the CRPA copies in
`../argus_crpa/`. Plain Verilog, used as block-design module references.
Architecture: [RnP FPGA architecture](https://docs.google.com/document/d/1nIzCMTjgPtm3xxqsx5gFfC1N4cBrawC1t2JvFQwO0n4/edit).

| File | What | Issue | Bench |
|---|---|---|---|
| `rx_shift_clip.v` | RX `<<4` and ADC clip detection (Arch §5) | ARGUS-116 | `sim/run_rsc_sims.sh` (rung D.1) |
| `argus_flags.v` | Sticky RX/TX saturation flags, clip flags and counts, TX checker length and words, over AXI (Arch §4); map in RnP `docs/spec/argus-flags.md`. Constraints: `argus_flags_constr.xdc` | ARGUS-118, ARGUS-119 | `sim/run_afl_sims.sh` (rung D.4) |
| `tx_chain.v` | The TX chain on `l_clk` (Arch §3): `util_rfifo`'s 8 lanes through `tx_pattern_check`, IQO, FIR and PHASE (the `argus_crpa` sources) to `axi_ad9361`'s `dac_data_*`; wiring only, the AXI controllers stay separate cells | ARGUS-120 | `sim/run_txc_sims.sh` (rungs D.6, D.7, D.8; with the real `util_upack2`, `util_rfifo`, `axi_ad9361_tx` and AXI controllers) |
| `tx_pattern_check.v` | TX pattern checker on `util_rfifo`'s outputs, in `l_clk` (Arch §8); pattern and rules in RnP `docs/spec/tx-pattern.md`; status read through `argus_flags` | ARGUS-119 | `sim/run_tpc_sims.sh` (rung D.5; needs the RnP repository for `rnp/txpattern.py`) |

Fault variants for negative controls sit in the RTL under
`` `ifdef <MODULE>_FAULT_* ``, as in `argus_spectrum`; a build never defines
them. Benches need Vivado 2026.1 (xsim) and python3 (stdlib).
