"""
KEM backends. Both expose the same interface so the dashboard doesn't care
whether the work happens on the FPGA or in software:

    keygen(level, d, z)  -> (ek, dk, cycles)
    encaps(level, ek, m) -> (ss, ct, cycles)
    decaps(level, dk, ct)-> (ss, cycles)

  EmulatedFpga : same UART framing as the real board, served by an in-process
                 emulator (software Kyber). Use it to build/test everything today.
  SerialFpga   : talks to the real ZedBoard over a COM port.
  Reference    : plain software ML-KEM, used to cross-check the FPGA.
"""
import struct
import threading

import serial  # pyserial
from kyber_py.ml_kem import ML_KEM_512, ML_KEM_768, ML_KEM_1024

import protocol as P

LEVELS = {2: ML_KEM_512, 3: ML_KEM_768, 4: ML_KEM_1024}
EK_LEN = {2: 800, 3: 1184, 4: 1568}
DK_LEN = {2: 1632, 3: 2400, 4: 3168}
NAMES = {2: "Kyber512 (k=2)", 3: "Kyber768 (k=3)", 4: "Kyber1024 (k=4)"}


class Reference:
    name = "software-reference"

    def keygen(self, level, d, z):
        ek, dk = LEVELS[level].key_derive(d + z)
        return ek, dk, 0

    def encaps(self, level, ek, m):
        ss, ct = LEVELS[level]._encaps_internal(ek, m)
        return ss, ct, 0

    def decaps(self, level, dk, ct):
        return LEVELS[level].decaps(dk, ct), 0


class _Emulator:
    """Plays the role of the board: bytes in -> bytes out (same as firmware must)."""

    def __init__(self):
        self.ref = Reference()
        self.rx = bytearray()
        self.tx = bytearray()

    def write(self, data: bytes):
        self.rx += data
        while True:
            try:
                idx = self.rx.find(P.SYNC)
                if idx < 0 or len(self.rx) < idx + 8:
                    return
                length = struct.unpack(">I", self.rx[idx + 3: idx + 7])[0]
                total = idx + 2 + 5 + length + 2
                if len(self.rx) < total:
                    return
                frame = bytes(self.rx[idx:total])
                del self.rx[:total]
                self.tx += self._handle(frame)
            except Exception:
                self.rx.clear()
                return

    def read_exact(self, n):
        if len(self.tx) < n:
            raise TimeoutError("emulator has no response")
        out = bytes(self.tx[:n])
        del self.tx[:n]
        return out

    def _handle(self, frame):
        pos = [0]

        def rd(n):
            out = frame[pos[0]: pos[0] + n]
            pos[0] += n
            return out
        try:
            cmd, pl = P.read_frame(rd)
        except ValueError:
            return P.build_response(0, P.ST_CRC, 0, b"")
        try:
            if cmd == P.CMD_PING:
                return P.build_response(cmd, P.ST_OK, 0, b"KYBER-FPGA(EMU)")
            lv = pl[0]
            if lv not in LEVELS:
                raise ValueError
            k = lv
            cyc = {2: 3768, 3: 6316, 4: 9380}[k]  # paper's key-gen cycle counts
            if cmd == P.CMD_KEYGEN:
                ek, dk, _ = self.ref.keygen(k, pl[1:33], pl[33:65])
                return P.build_response(cmd, P.ST_OK, cyc, ek + dk)
            if cmd == P.CMD_ENCAPS:
                ss, ct, _ = self.ref.encaps(k, pl[33:], pl[1:33])
                return P.build_response(cmd, P.ST_OK, int(cyc * 1.35), ss + ct)
            if cmd == P.CMD_DECAPS:
                dk_len = DK_LEN[k]
                ss, _ = self.ref.decaps(k, pl[1:1 + dk_len], pl[1 + dk_len:])
                return P.build_response(cmd, P.ST_OK, int(cyc * 1.77), ss)
        except Exception:
            return P.build_response(cmd, P.ST_PARAM, 0, b"")
        return P.build_response(cmd, P.ST_PARAM, 0, b"")


class _Link:
    """Request/response over any transport with write()/read_exact()."""

    def __init__(self, write, read_exact, name):
        self._w, self._r, self.name = write, read_exact, name
        self._lock = threading.Lock()

    def call(self, cmd, payload):
        with self._lock:
            self._w(P.build_frame(cmd, payload))
            rcmd, rpl = P.read_frame(self._r)
        if rcmd != (cmd | 0x80):
            raise RuntimeError(f"unexpected response cmd 0x{rcmd:02x}")
        status, cycles, data = P.parse_response(rpl)
        if status != P.ST_OK:
            raise RuntimeError(f"FPGA returned status {status}")
        return cycles, data

    def ping(self):
        return self.call(P.CMD_PING, b"")[1].decode(errors="replace")

    def keygen(self, level, d, z):
        cyc, data = self.call(P.CMD_KEYGEN, bytes([level]) + d + z)
        n = EK_LEN[level]
        return data[:n], data[n:], cyc

    def encaps(self, level, ek, m):
        cyc, data = self.call(P.CMD_ENCAPS, bytes([level]) + m + ek)
        return data[:32], data[32:], cyc

    def decaps(self, level, dk, ct):
        cyc, data = self.call(P.CMD_DECAPS, bytes([level]) + dk + ct)
        return data[:32], cyc


def make_emulated():
    emu = _Emulator()
    return _Link(emu.write, emu.read_exact, "FPGA (emulated, software)")


def make_serial(port, baud=115200, timeout=5.0):
    ser = serial.Serial(port, baud, timeout=timeout)

    def read_exact(n):
        b = ser.read(n)
        if len(b) != n:
            raise TimeoutError("FPGA did not respond in time")
        return b
    return _Link(ser.write, read_exact, f"FPGA ZedBoard on {port} @ {baud}")
