# argus_chain: RnP's own datapath modules

RnP's own RTL for the RX and TX chains, beside the CRPA copies in
`../argus_crpa/`. Plain Verilog, used as block-design module references.
Architecture: [RnP FPGA architecture](https://docs.google.com/document/d/1nIzCMTjgPtm3xxqsx5gFfC1N4cBrawC1t2JvFQwO0n4/edit).

| File | What | Issue | Bench |
|---|---|---|---|
| `rx_shift_clip.v` | RX `<<4` and ADC clip detection (Arch §5) | ARGUS-116 | `sim/run_rsc_sims.sh` (rung D.1) |

Fault variants for negative controls sit in the RTL under
`` `ifdef <MODULE>_FAULT_* ``, as in `argus_spectrum`; a build never defines
them. Benches need Vivado 2026.1 (xsim) and python3 (stdlib).
