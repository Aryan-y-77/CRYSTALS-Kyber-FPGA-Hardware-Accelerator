# CRYSTALS-Kyber768 FPGA Accelerator (Round-3) — integrated design

Full Kyber768 KEM (KeyGen / Encaps / Decaps) in hardware, after Xing & Li, TCHES 2021, for the ZedBoard (Zynq-7020).
The accelerator sits in the PL and is CPU-free. The ARM only loads inputs, writes START, and reads outputs over AXI4-Lite.

**Status:** **runs on the ZedBoard** — official Round-3 KAT 0 passes byte-exact on hardware (KeyGen 127 µs, Encaps 158 µs, Decaps 198 µs at 90.9 MHz).
All 100 Round-3 Kyber768 KATs pass in simulation (Icarus), and the regression passes in Vivado xsim.
Details, register map, cycle counts and deviations: [`docs/INTERFACE_SPEC.md`](docs/INTERFACE_SPEC.md).

## Layout
| Path | What |
|---|---|
| `rtl/` | **Everything synthesised.** Top: `kyber_axi.v` → `kyber_core.v` → `poly_engine` (uses `Butterfly.v`, `basemul_unit`, `reduc.v`), `hash_unit` (`keccak_sponge`, `keccak_round`), `poly_io`, `poly_ram`. Generated: `kyber_prog_rom.vh`, `kyber_zetas.vh` |
| `tb/` | Testbenches (golden-vector and KAT driven); `tb/vectors/` is generated |
| `golden_py/` | Python golden model (100/100 KATs), program + ROM generator, vector generator, KAT file |
| `host/` | Bare-metal ARM code: driver (`kyber_drv.c/.h`), board test (`board_test.c`), KAT 0 data (`kat0.h`) |
| `vivado/` | Block design (`kyber_bd.tcl`), OOC script + XDC, ZedBoard build script, ZedBoard board files (`vivado/build/` = tool output, git-ignored) |
| `deploy/` | Ready-to-use build: `kyber_zed.xsa` (hardware + bitstream for Vitis) and `kyber_zed.bit` — no rebuild needed for the demo |
| `scripts/run_xsim.ps1` | Runs all testbenches in Vivado xsim |
| `docs/` | Interface spec |
| `legacy/` | Original team modules that are **not** in the top any more. Their logic was reused inside `rtl/` (see `legacy/README.md`) |

## Run the tests
```
python golden_py/test_golden.py                    # golden model vs 100 KATs
powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1      # all testbenches in xsim
```
Icarus alternative:
```
python golden_py/gen_vectors.py
cd tb
iverilog -g2012 -I ../rtl -o core.vvp ../rtl/*.v tb_kyber_core.v
vvp -n core.vvp                                    # -> KYBER CORE: ALL n KATs PASS
```
