"""
Host <-> FPGA wire protocol (UART over the ZedBoard's USB-UART).

THIS FILE IS THE CONTRACT FOR THE FPGA / PS (ARM) SIDE. Whoever writes the
firmware on the ZedBoard must implement exactly this framing.

Request frame (host -> board)
    0xA5 0x5A | CMD (1) | LEN (4, big-endian) | PAYLOAD (LEN) | CRC16 (2, BE)
Response frame (board -> host)
    0xA5 0x5A | CMD|0x80 (1) | LEN (4) | STATUS (1) | CYCLES (4, BE) | DATA | CRC16

CRC16 = CRC-16/CCITT-FALSE (poly 0x1021, init 0xFFFF) over CMD..end of payload.
STATUS: 0 = OK, 1 = bad CRC, 2 = bad length/param, 3 = internal error.
CYCLES: PL clock cycles the accelerator spent on the command (0 if unknown).

Commands. All payloads start with LEVEL (1 byte): 2 / 3 / 4  (= Kyber k).
    0x01 PING     payload: -                       -> data: b"KYBER-FPGA"
    0x10 KEYGEN   LEVEL | d(32) | z(32)            -> data: ek | dk
    0x11 ENCAPS   LEVEL | m(32) | ek               -> data: ss(32) | ct
    0x12 DECAPS   LEVEL | dk | ct                  -> data: ss(32)
Randomness (d, z, m) is supplied by the host so that results are deterministic
and can be checked byte-for-byte against the reference implementation.
"""
import struct

SYNC = b"\xa5\x5a"
CMD_PING, CMD_KEYGEN, CMD_ENCAPS, CMD_DECAPS = 0x01, 0x10, 0x11, 0x12
ST_OK, ST_CRC, ST_PARAM, ST_INTERNAL = 0, 1, 2, 3


def crc16(data: bytes) -> int:
    crc = 0xFFFF
    for b in data:
        crc ^= b << 8
        for _ in range(8):
            crc = ((crc << 1) ^ 0x1021) & 0xFFFF if crc & 0x8000 else (crc << 1) & 0xFFFF
    return crc


def build_frame(cmd: int, payload: bytes) -> bytes:
    body = bytes([cmd]) + struct.pack(">I", len(payload)) + payload
    return SYNC + body + struct.pack(">H", crc16(body))


def build_response(cmd: int, status: int, cycles: int, data: bytes) -> bytes:
    return build_frame(cmd | 0x80, bytes([status]) + struct.pack(">I", cycles) + data)


def read_frame(read_exact) -> tuple[int, bytes]:
    """read_exact(n) -> exactly n bytes (raises TimeoutError). Returns (cmd, payload)."""
    # resync on SYNC
    window = b""
    while window != SYNC:
        window = (window + read_exact(1))[-2:]
    head = read_exact(5)
    cmd, length = head[0], struct.unpack(">I", head[1:5])[0]
    if length > 1 << 20:
        raise ValueError("frame too large")
    payload = read_exact(length)
    (rx_crc,) = struct.unpack(">H", read_exact(2))
    if crc16(head + payload) != rx_crc:
        raise ValueError("CRC mismatch")
    return cmd, payload


def parse_response(payload: bytes) -> tuple[int, int, bytes]:
    return payload[0], struct.unpack(">I", payload[1:5])[0], payload[5:]
