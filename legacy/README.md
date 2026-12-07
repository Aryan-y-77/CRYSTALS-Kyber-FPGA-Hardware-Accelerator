# legacy/ — original team modules (not in the integrated top)

Kept for the report and for credit. The integrated design in `rtl/` reuses their logic as listed below.

| Module | Author | Status in the integrated design |
|---|---|---|
| `keccak_sampler/` | Vedh | Keccak round logic → `rtl/keccak_round.v`; sampler logic → `rtl/hash_unit.v`. The original's `always @*` over arrays gives wrong results in Vivado xsim (passes only in Icarus) |
| `client_io_packer/` | Bhoomi | Shift-register packing reused in `rtl/poly_io.v`; compress there uses `reduc.v`'s quotient instead of `/` and `%` |
| `Module5_RAM_Controller/` | team | Replaced by `rtl/poly_ram.v` (parity-banked); its 1-cycle write-back cannot cover the 3–5 cycle unit latencies |
| `butterfly_tb_old.v` | Aryan | Tests the old 1-cycle butterfly; superseded by `tb/tb_butterfly_golden.v` |
| `golden_cpp/` | team | Old C++ model (segfaults, wrong NTT/INTT); superseded by `golden_py/` |

`Butterfly.v` (Aryan) and `reduc.v` (Barrett reduction) are used directly and now live in `rtl/`.
