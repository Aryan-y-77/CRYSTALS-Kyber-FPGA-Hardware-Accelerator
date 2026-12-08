# Quantum-Safe Link — Kyber on FPGA (demo dashboard)

```
Laptop A (Sender browser) ─┐                                  ┌─ Laptop B (Receiver browser)
                           └─> [ server.py + ZedBoard UART ] <┘
```
Run `server.py` on the laptop that has the ZedBoard USB-UART cable. The other laptop just opens the page
over the same Wi-Fi/hotspot. Each Kyber op (KeyGen / Encaps / Decaps) goes through the FPGA backend and is
re-checked against a software reference ("✔ matches reference"). The text itself is AES-256-GCM, keyed from the Kyber secret.

## Run today (emulated FPGA, no board needed)
```
pip install -r requirements.txt
cd backend
python server.py
```
Open http://localhost:8000 (`?role=sender` / `?role=receiver` to show one half). From Laptop B use `http://<laptop-A-IP>:8000/?role=receiver`
(allow Python through Windows Firewall on Private networks).

## Run with the real ZedBoard
```
set KEM_BACKEND=serial
set SERIAL_PORT=COM5      (Device Manager -> Ports; the "USB Serial Port" of the PROG/UART micro-USB)
set BAUD=115200           (use the baud the firmware uses; 1000000+ is much faster for 2.4 KB keys)
set FPGA_MHZ=100          (PL clock, for the cycles -> µs display)
python server.py
```
The firmware side must implement `backend/protocol.py` exactly (framing, commands, CRC). If the FPGA output
differs from the reference you'll see a red "MISMATCH" tag instead of failing silently.

## Test without a browser
`python test_direct.py`

## Known gaps / next
- Reference is FIPS-203 ML-KEM (`kyber-py`). The paper targets Round-3 Kyber, whose hashing differs, so
  byte-for-byte equality only holds if the RTL/firmware matches the same variant. Decide this with your team.
- Toy quantum-attack tab (Shor / LWE) — not built yet, as agreed.

## Attack Lab
- Live Demo tab > Attack Lab tab: toy RSA broken by simulated Shor, Kyber channel not.
- Separate attacker laptop: cd attacker; pip install -r requirements.txt; python attacker_app.py --hub http://HUB_IP:8000 ; open http://localhost:9000. It sniffs only the public wire feed and computes locally.

