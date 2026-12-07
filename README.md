# CRYSTALS-Kyber768 FPGA Accelerator (Round-3) — integrated design

Full Kyber768 KEM (KeyGen / Encaps / Decaps) in hardware, after Xing & Li, TCHES 2021, for the ZedBoard (Zynq-7020).
The accelerator sits in the PL and is CPU-free. The ARM only loads inputs, writes START, and reads outputs over AXI4-Lite.

**Status:** RTL passes all 100 official Round-3 Kyber768 KATs in simulation (Icarus).
Still to do: xsim confirmation, Vivado timing and utilization, board bring-up.
Details, register map, cycle counts and deviations: [`docs/INTERFACE_SPEC.md`](docs/INTERFACE_SPEC.md).

## Layout
| Path | What |
|---|---|
| `golden_py/` | Python golden model (100/100 KATs), macro-instruction programs + ROM generator, vector generator |
| `rtl/` | Integrated core: `kyber_axi` → `kyber_core` → engine / hash / io units |
| `Butterfly.v`, `Barret-Reduction/reduc.v` | Team modules used in the core (butterfly latency-fixed in integration) |
| `tb/` | Integration testbenches (golden-vector and KAT driven) |
| `host/` | Bare-metal ARM driver (`kyber_keygen/encaps/decaps`) |
| `vivado/` | OOC synthesis script, ZedBoard block-design build script |
| `scripts/run_xsim.ps1` | Runs all testbenches in Vivado xsim |
| `keccak_sampler.v`, `client_io_packer.v`, `Module5_RAM_Controller/` | Team modules kept for reference. Their logic is reused inside `rtl/` (see spec §4) |

## Run the tests
```
python golden_py/test_golden.py                    # golden model vs 100 KATs
python golden_py/gen_vectors.py                    # writes tb/vectors/
cd tb
iverilog -g2012 -I ../rtl -o core.vvp ../Barret-Reduction/reduc.v ../Butterfly.v ../rtl/*.v tb_kyber_core.v
vvp -n core.vvp                                    # -> KYBER CORE: ALL n KATs PASS
```
Vivado xsim (Windows): `powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1`

Note: the old `butterfly_tb.v` assumes the pre-fix 1-cycle butterfly with PWM modes and will now fail. It is superseded by `tb/tb_butterfly_golden.v`.

---

## Module 4: Client I/O Packer

### Overview
The Client I/O Packer is a Verilog RTL module developed for the CRYSTALS-Kyber FPGA Hardware Accelerator project. It packs compressed coefficient data into 32-bit output words and unpacks incoming words into coefficient pairs.

### Features
- 32-bit external data interface.
- 52-bit internal shift register for buffering packed data.
- Supports 12-bit coefficient mode and Kyber compression modes.
- Supports runtime selection of Kyber parameter sets: K-512, K-768, and K-1024.
- Encoder and decoder operation selected through `io_mode`.
- Configuration handshake through `cfg_valid` and `cfg_ready`.
- Status and flow-control signals, including `out_valid`, `out_ready`, and `buffer_full`.

### Files
| File | Description |
|---|---|
| `client_io_packer.v` | Synthesizable Verilog RTL for the Client I/O Packer |
| `tb_client_io_packer.v` | Testbench for functional simulation |

### Configuration
The module uses `cfg_k_sel` to select the Kyber parameter set:

| `cfg_k_sel` | Parameter set |
|---|---|
| `2'b00` | K-512 |
| `2'b01` | K-768 |
| `2'b10` | K-1024 |

Compression modes:

| `compress_mode` | Description |
|---|---|
| `2'b00` | 12-bit coefficient mode |
| `2'b01` | \(d_u\) compression |
| `2'b10` | \(d_v\) compression |
| `2'b11` | Reserved |

### Verification
The RTL was synthesized using Xilinx Vivado 2025.1 for the Zynq-7000 target `xc7z020clg484-1`.

The current behavioral testbench completed successfully and reported:

`ALL FUNCTIONAL TESTS PASSED`

The testbench exercises encoding, decoding, coefficient round trips, and selected Kyber parameter configurations. This result applies to the scenarios covered by the testbench; further timing and FPGA implementation checks are still required.

### Simulation
1. Open the Vivado project.
2. Add `client_io_packer.v` under Design Sources.
3. Add `tb_client_io_packer.v` under Simulation Sources.
4. Set `tb_client_io_packer` as the simulation top.
5. Run **Behavioral Simulation** and inspect the console output for the test results.

### Target Platform
- FPGA family: Zynq-7000
- Target part: `xc7z020clg484-1`
- HDL: Verilog
- Tool: Xilinx Vivado 2025.1