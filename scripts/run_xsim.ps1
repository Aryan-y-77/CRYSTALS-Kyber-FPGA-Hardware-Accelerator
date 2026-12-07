# Run every integration testbench in Vivado xsim.
#   powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1          (quick, 5 KATs)
#   powershell -ExecutionPolicy Bypass -File scripts\run_xsim.ps1 -Full    (100 KATs + exhaustive reduc)
param([switch]$Full,
      [string]$VivadoBin = "C:\AMDDesignTools\2026.1\Vivado\bin")

$ErrorActionPreference = "Continue"
$env:Path = "$VivadoBin;" + $env:Path
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$env:KAT_N = if ($Full) { "100" } else { "5" }
python golden_py\gen_vectors.py | Out-Null
python golden_py\kyber_prog.py rtl\kyber_prog_rom.vh | Select-String "PROGRAM-LEVEL"

New-Item -ItemType Directory -Force sim | Out-Null
Set-Location tb
$core = @("..\Barret-Reduction\reduc.v", "..\Butterfly.v", "..\rtl\basemul_unit.v", "..\rtl\poly_ram.v",
          "..\rtl\poly_engine.v", "..\rtl\keccak_round.v", "..\rtl\keccak_sponge.v", "..\rtl\hash_unit.v",
          "..\rtl\poly_io.v", "..\rtl\kyber_core.v", "..\rtl\kyber_axi.v")

function Run-Tb($top, [string[]]$files, $pattern) {
    Write-Host "=== $top"
    xvlog -sv -i ..\rtl $files | Select-String "ERROR"
    xelab -timescale 1ns/1ps -debug off $top -s $top | Select-String "ERROR"
    xsim $top -R | Select-String $pattern
}

Run-Tb tb_butterfly_golden @("..\Barret-Reduction\reduc.v", "..\Butterfly.v", "tb_butterfly_golden.v") "BUTTERFLY GOLDEN"
Run-Tb tb_poly_engine @("..\Barret-Reduction\reduc.v", "..\Butterfly.v", "..\rtl\basemul_unit.v", "..\rtl\poly_ram.v", "..\rtl\poly_engine.v", "tb_poly_engine.v") "PASS|FAIL|POLY ENGINE"
Run-Tb tb_keccak_sponge @("..\rtl\keccak_round.v", "..\rtl\keccak_sponge.v", "tb_keccak_sponge.v") "KECCAK SPONGE|FAIL"
Run-Tb tb_kyber_core ($core + "tb_kyber_core.v") "KAT |KYBER CORE"
Run-Tb tb_kyber_axi ($core + "tb_kyber_axi.v") "KeyGen|Encaps|Decaps|KYBER AXI|FAIL"
if ($Full) {
    Run-Tb tb_reduc_exhaustive @("..\Barret-Reduction\reduc.v", "tb_reduc_exhaustive.v") "REDUC EXHAUSTIVE|FAIL"
}
Set-Location $root
