"""
Quantum-safe link demo hub.

Laptop A (Sender)  --browser-->  [this server + ZedBoard on USB-UART]  <--browser--  Laptop B (Receiver)

Every Kyber operation (KeyGen / Encaps / Decaps) is executed by the FPGA backend; the
software reference re-runs it and the result is compared byte-for-byte ("verified").
Message body is protected with AES-256-GCM under a key derived (HKDF-SHA256) from the
Kyber shared secret.

Run:   python server.py                         (emulated FPGA, works today)
       set KEM_BACKEND=serial & set SERIAL_PORT=COM5 & python server.py    (real board)
"""
import asyncio
import json
import os
import time
from pathlib import Path

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from fastapi import FastAPI, HTTPException, WebSocket, WebSocketDisconnect
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import FileResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

import attack as ATK
import kem_backend as KB

BACKEND = os.environ.get("KEM_BACKEND", "emulated").lower()
FPGA_MHZ = float(os.environ.get("FPGA_MHZ", "100"))  # PL clock, used to turn cycles into time

if BACKEND == "serial":
    fpga = KB.make_serial(os.environ.get("SERIAL_PORT", "COM5"), int(os.environ.get("BAUD", "115200")))
else:
    fpga = KB.make_emulated()
ref = KB.Reference()

app = FastAPI(title="Kyber FPGA Demo")
STATE = {"level": 3, "pk": None, "dk": None, "seq": 0, "inbox": [], "kyber_cap": None, "legacy_cap": None}
clients: set[WebSocket] = set()
HISTORY: list[dict] = []
WIRE: list[dict] = []          # what an eavesdropper on the network can see: PUBLIC data only
wire_clients: set[WebSocket] = set()


async def publish_wire(channel: str, **fields):
    """Mirror a packet exactly as it crosses the network. Never put secrets or plaintext here."""
    pkt = {"id": len(WIRE) + 1 + (WIRE[-1]["id"] if WIRE else 0), "t": time.strftime("%H:%M:%S"), "channel": channel, **fields}
    WIRE.append(pkt)
    del WIRE[:-30]
    for ws in list(wire_clients):
        try:
            await ws.send_text(json.dumps(pkt))
        except Exception:
            wire_clients.discard(ws)


def hx(b: bytes, n=24) -> str:
    h = b.hex()
    return h if len(h) <= 2 * n else f"{h[:n]}…{h[-n:]}"


async def emit(kind: str, role: str, **data):
    STATE["seq"] += 1
    ev = {"id": STATE["seq"], "t": time.strftime("%H:%M:%S"), "kind": kind, "role": role, **data}
    HISTORY.append(ev)
    del HISTORY[:-200]
    for ws in list(clients):
        try:
            await ws.send_text(json.dumps(ev))
        except Exception:
            clients.discard(ws)
    return ev


def timing(cycles: int, wall: float) -> dict:
    return {"cycles": cycles, "fpga_us": round(cycles / FPGA_MHZ, 1), "wall_ms": round(wall * 1000, 1)}


def derive_key(ss: bytes) -> bytes:
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=b"kyber-fpga-demo/aes256gcm").derive(ss)


class KeygenReq(BaseModel):
    level: int = 3


class SendReq(BaseModel):
    text: str
    tamper: bool = False  # flip one ciphertext bit in transit (attack demo)


@app.get("/api/status")
async def status():
    try:
        link = await run_in_threadpool(fpga.ping)
    except Exception as e:
        link = f"ERROR: {e}"
    return {"backend": fpga.name, "link": link, "level": STATE["level"], "level_name": KB.NAMES[STATE["level"]],
            "has_key": STATE["pk"] is not None, "fpga_mhz": FPGA_MHZ}


@app.get("/api/history")
async def history():
    return HISTORY


@app.post("/api/receiver/keygen")
async def keygen(req: KeygenReq):
    if req.level not in KB.LEVELS:
        raise HTTPException(400, "level must be 2, 3 or 4")
    d, z = os.urandom(32), os.urandom(32)
    t0 = time.perf_counter()
    ek, dk, cyc = await run_in_threadpool(fpga.keygen, req.level, d, z)
    wall = time.perf_counter() - t0
    rek, rdk, _ = ref.keygen(req.level, d, z)
    STATE.update(level=req.level, pk=ek, dk=dk)
    await emit("keygen", "receiver", op="KeyGen", level=KB.NAMES[req.level], verified=(ek == rek and dk == rdk),
               pk=hx(ek), pk_len=len(ek), sk_len=len(dk), **timing(cyc, wall))
    return {"pk_len": len(ek), "level": KB.NAMES[req.level]}


@app.post("/api/sender/send")
async def send(req: SendReq):
    if STATE["pk"] is None:
        raise HTTPException(409, "Receiver has not generated a key pair yet")
    level, pk, dk = STATE["level"], STATE["pk"], STATE["dk"]
    plaintext = req.text.encode()

    # --- Sender side: Encaps on FPGA, then AES-GCM ---
    m = os.urandom(32)
    t0 = time.perf_counter()
    ss, ct, cyc = await run_in_threadpool(fpga.encaps, level, pk, m)
    wall = time.perf_counter() - t0
    rss, rct, _ = ref.encaps(level, pk, m)
    await emit("encaps", "sender", op="Encaps", verified=(ss == rss and ct == rct), ct=hx(ct), ct_len=len(ct),
               ss=hx(ss, 8), **timing(cyc, wall))
    key = derive_key(ss)
    nonce = os.urandom(12)
    body = AESGCM(key).encrypt(nonce, plaintext, None)
    packet = {"kem_ct": ct, "nonce": nonce, "body": body}
    STATE["kyber_cap"] = {"level": level, "pk": pk, "ct": ct, "nonce": nonce, "body": body, "text": req.text}
    await publish_wire("kyber", level=level, level_name=KB.NAMES[level], pk=pk.hex(), kem_ct=ct.hex(),
                       nonce=nonce.hex(), body=body.hex())
    await emit("wire", "sender", note="Packet on the wire (all the network ever sees)", kem_ct=hx(ct, 12),
               nonce=nonce.hex(), body=body.hex(), plaintext_visible=False)

    if req.tamper:
        b = bytearray(packet["kem_ct"])
        b[0] ^= 1
        packet["kem_ct"] = bytes(b)
        await emit("attack", "attacker", note="Attacker flipped 1 bit of the Kyber ciphertext in transit")

    # --- Receiver side: Decaps on FPGA, then AES-GCM decrypt ---
    t0 = time.perf_counter()
    ss2, cyc2 = await run_in_threadpool(fpga.decaps, level, dk, packet["kem_ct"])
    wall2 = time.perf_counter() - t0
    rss2, _ = ref.decaps(level, dk, packet["kem_ct"])
    await emit("decaps", "receiver", op="Decaps", verified=(ss2 == rss2), ss=hx(ss2, 8),
               secrets_match=(ss2 == ss), **timing(cyc2, wall2))
    try:
        pt = AESGCM(derive_key(ss2)).decrypt(packet["nonce"], packet["body"], None).decode(errors="replace")
        ok = True
    except Exception:
        pt, ok = None, False
    msg = {"text": pt, "ok": ok, "sent": req.text}
    await emit("message", "receiver", ok=ok, text=pt,
               note=None if ok else "AES-GCM authentication FAILED: Kyber implicit rejection gave a different key")
    return {"delivered": ok}


@app.post("/api/proof/selftest")
async def selftest(n: int = 3):
    """Random-input cross-check of the FPGA backend against the software reference."""
    rows = []
    for level in (2, 3, 4):
        okc = 0
        for _ in range(max(1, min(n, 20))):
            d, z, m = os.urandom(32), os.urandom(32), os.urandom(32)
            ek, dk, _ = await run_in_threadpool(fpga.keygen, level, d, z)
            ss, ct, _ = await run_in_threadpool(fpga.encaps, level, ek, m)
            ss2, _ = await run_in_threadpool(fpga.decaps, level, dk, ct)
            rek, rdk, _ = ref.keygen(level, d, z)
            rss, rct, _ = ref.encaps(level, rek, m)
            okc += int(ek == rek and dk == rdk and ct == rct and ss == rss == ss2)
        rows.append({"level": KB.NAMES[level], "passed": okc, "total": max(1, min(n, 20))})
    await emit("selftest", "proof", rows=rows)
    return rows


# ------------------------------------------------------------------ Attack Lab
class LegacyReq(BaseModel):
    text: str


class LweReq(BaseModel):
    n: int = 4
    budget_s: float = 6.0


class AttackShorReq(BaseModel):
    """Only what an eavesdropper captured from the wire."""
    N: int
    e: int
    cts: list[int]
    nonce: str
    body: str


class AttackKyberReq(BaseModel):
    level: int
    pk: str
    kem_ct: str
    nonce: str
    body: str


@app.post("/api/legacy/send")
async def legacy_send(req: LegacyReq):
    """Same demo, but the key exchange is TOY RSA key transport (what the world uses today, at tiny size)."""
    N, e, d, _, _ = ATK.make_toy_rsa()
    secret = os.urandom(32)
    cts = ATK.rsa_encrypt_bytes(secret, N, e)  # each secret byte encrypted under RSA(N, e)
    key = derive_key(secret)
    nonce = os.urandom(12)
    body = AESGCM(key).encrypt(nonce, req.text.encode(), None)
    # the legitimate receiver decrypts with the private key
    ok = AESGCM(derive_key(ATK.rsa_decrypt_bytes(cts, N, d))).decrypt(nonce, body, None).decode() == req.text
    await emit("legacy", "sender", N=N, e=e, rsa_ct=cts[:8], body=body.hex(), delivered=ok)
    await publish_wire("rsa", N=N, e=e, cts=cts, nonce=nonce.hex(), body=body.hex())
    return {"N": N, "e": e, "cts": cts, "rsa_ct_preview": cts[:8], "nonce": nonce.hex(), "body": body.hex(), "delivered": ok}


@app.post("/api/attack/shor")
async def attack_shor(cap: AttackShorReq):
    """Uses ONLY wire-visible data (N, e, RSA blocks, nonce, AES-GCM body)."""
    nonce, body = bytes.fromhex(cap.nonce), bytes.fromhex(cap.body)
    t0 = time.perf_counter()
    p, q, steps = await run_in_threadpool(ATK.shor_factor, cap.N)
    d = pow(cap.e, -1, (p - 1) * (q - 1))
    secret = ATK.rsa_decrypt_bytes(cap.cts, cap.N, d)
    try:
        plain = AESGCM(derive_key(secret)).decrypt(nonce, body, None).decode(errors="replace")
    except Exception:
        plain = None
    steps = steps + [
        {"title": "Rebuild the private key", "detail": f"phi(N) = ({p}-1)({q}-1) = {(p-1)*(q-1)}, so d = e^-1 mod phi = {d}."},
        {"title": "Recover the shared secret", "detail": f"Decrypting the captured RSA blocks gives the 256-bit secret {secret.hex()[:32]}…"},
        {"title": "Decrypt the message", "detail": f"HKDF → AES-GCM key → plaintext: “{plain}”"},
    ]
    await emit("attack_result", "attacker", channel="legacy", broken=plain is not None, p=p, q=q)
    return {"steps": steps, "p": p, "q": q, "N": cap.N, "secret": secret.hex(), "plaintext": plain,
            "seconds": round(time.perf_counter() - t0, 2)}


@app.post("/api/attack/lwe")
async def attack_lwe(req: LweReq):
    n = max(2, min(req.n, 40))
    return await run_in_threadpool(ATK.lwe_attack, n, 3329, 2, min(req.budget_s, 15.0))


@app.post("/api/attack/kyber")
async def attack_kyber(cap: AttackKyberReq):
    """Uses ONLY wire-visible data (public key, KEM ciphertext, nonce, AES-GCM body)."""
    if cap.level not in ATK.KYBER_CORE_SVP:
        raise HTTPException(400, "bad level")
    nonce, body = bytes.fromhex(cap.nonce), bytes.fromhex(cap.body)
    info = ATK.KYBER_CORE_SVP[cap.level]
    # Attacker's best generic move on the capture: guess AES keys. Measure real guess rate.
    t0, tries = time.perf_counter(), 0
    while time.perf_counter() - t0 < 1.0:
        try:
            AESGCM(os.urandom(32)).decrypt(nonce, body, None)
        except Exception:
            pass
        tries += 1
    rate = tries
    years = 2 ** 255 / rate / (3600 * 24 * 365)
    return {"captured": {"public_key_bytes": len(cap.pk) // 2, "kem_ct_bytes": len(cap.kem_ct) // 2, "body_bytes": len(body)},
            "shor": "Not applicable: Kyber has no hidden group order / period for Shor's algorithm to find.",
            "guess_rate_per_s": rate, "guess_years_log10": round(__import__("math").log10(years), 1),
            "core_svp": info, "recovered": False}


@app.get("/api/wire/history")
async def wire_history():
    return WIRE


@app.websocket("/ws/wire")
async def ws_wire(ws: WebSocket):
    await ws.accept()
    wire_clients.add(ws)
    try:
        while True:
            await ws.receive_text()
    except WebSocketDisconnect:
        wire_clients.discard(ws)


@app.websocket("/ws")
async def ws_endpoint(ws: WebSocket):
    await ws.accept()
    clients.add(ws)
    try:
        while True:
            await ws.receive_text()
    except WebSocketDisconnect:
        clients.discard(ws)


WEB = Path(__file__).resolve().parent.parent / "frontend"


@app.get("/")
async def index():
    return FileResponse(WEB / "index.html")



app.mount("/static", StaticFiles(directory=WEB), name="static")

if __name__ == "__main__":
    import uvicorn
    print(f"Backend: {fpga.name}")
    uvicorn.run(app, host="0.0.0.0", port=int(os.environ.get("PORT", "8000")))
