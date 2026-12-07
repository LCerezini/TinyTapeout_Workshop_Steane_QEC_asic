<!---

This file is used to generate your project datasheet. Please fill in the information below.
Any sections starting with ## that you do not use can be deleted,
but do not leave them empty. The 'how to test' section is required.
--->

## What it does

This project implements a single cycle hardware syndrome decoder for the [[7,1,3]] Steane quantum error correcting code on a 1x1 SkyWater SKY130 tile. It takes 3 bit X and Z error syndromes (qualified by `strobe`), produces 7 bit single qubit Pauli correction masks (`x_corr` and `z_corr`) on the next clock edge (20 ns at 50 MHz), maintains a 14 bit Pauli frame in hardware, flags heuristic cross CSS and consecutive syndrome anomalies, and includes a built in self test (BIST) engine with a 16 bit Galois LFSR and 16 bit MISR.

## How it works

Combinational logic decodes `syn_x` (`ui_in[2:0]`) and `syn_z` (`ui_in[5:3]`) into one hot qubit correction masks (`001` through `111` map to qubits `0` through `6`, while `000` means no error) and checks algebraic consistency via a Steane parity check re encoder (`s = H * e^T mod 2`). On each rising clock edge (`posedge clk`), outputs register with 1 cycle latency (`valid` on `uo_out[7]`), and the 14 bit Pauli frame updates modulo 2 for incremental syndrome strobes. When `strobe` and `bist_en` are both low, `ui_in[5:0]` accepts commands to read the Pauli frame (`6'b111111`), read the MISR signature and sticky BIST fail bit (`6'b111010`), read event count and upper MISR bits (`6'b111011`), or clear state (`6'b111000`). Setting `bist_en` (`ui_in[7]`) runs autonomous LFSR testing, and asserting `strobe` during BIST injects a single bit corruption to verify fault detection.

## How to test

Run the `cocotb` testbench in the `test` directory using `make` (or via the GitHub Actions `test` and `gds` workflows). The test suite checks active low reset (`rst_n`), verifies all 64 `(syn_z, syn_x)` combinations with 1 cycle latency and idle `valid` deassertion, tests Pauli frame accumulation and cancellation, checks consecutive syndrome anomaly latching, reads back frame/MISR/stats registers, and verifies both clean LFSR BIST signatures and BIST fault injection.

## External hardware

No external hardware is required beyond standard Tiny Tapeout test harness connections (`clk`, `rst_n`, `ena`, `ui_in`, `uo_out`, and `uio` outputs).
