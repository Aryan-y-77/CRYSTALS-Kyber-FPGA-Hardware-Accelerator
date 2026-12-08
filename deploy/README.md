# deploy/ — prebuilt ZedBoard build (no Vivado run needed)

| File | What |
|---|---|
| `kyber_zed.xsa` | Hardware platform for Vitis (Zynq PS + accelerator, includes the bitstream) |
| `kyber_zed.bit` | Same bitstream on its own (for Vivado Hardware Manager) |

Build: Vivado 2026.1, XC7Z020-1CLG484, ZedBoard PS preset, accelerator at **0x43C0_0000** (16 KB) on M_AXI_GP0,
PL clock FCLK_CLK0 = **90.909 MHz**, timing met (WNS +0.289 ns). Source: `rtl/` + `vivado/kyber_bd.tcl`.

## Run the board test (JTAG, no SD card)
1. ZedBoard jumpers JP7–JP11 on GND (JTAG boot). USB to **J17 (PROG)** and **J14 (UART)**, 12 V power, SW8 on.
2. Vitis: New Component → Platform from `kyber_zed.xsa` (standalone, ps7_cortexa9_0) → build.
3. New Component → Application (Empty C) on that platform; import `host/board_test.c`, `kyber_drv.c`, `kyber_drv.h`, `kat0.h` → build.
4. Serial monitor on the J14 COM port, 115200 8N1 → Run.
5. Expected last line: `BOARD KAT: PASS` (KeyGen 11,565 / Encaps 14,402 / Decaps 18,060 cycles).
