"""
Attacker node — runs on LAPTOP C (a different machine from sender/receiver/FPGA hub).

It is a passive eavesdropper: it only downloads the public wire feed from the hub
(public keys, ciphertexts, nonces, AES-GCM bodies) and does ALL the attack computation on THIS machine.
It never talks to the hub's attack or key endpoints and never sees any secret or plaintext until it breaks something.

Run:   python attacker_app.py --hub http://<hub-laptop-IP>:8000
Open:  http://localhost:9000
"""
import argparse
import json
import math
import os
import sys
import threading
import time
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent / "backend"))  # reuse the attack maths (attack.py) from the project folder

from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from fastapi import FastAPI, HTTPException
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import FileResponse

import attack as ATK

parser = argparse.ArgumentParser()
parser.add_argument("--hub", default=os.environ.get("HUB", "http://127.0.0.1:8000"))
parser.add_argument("--port", type=int, default=9000)
args, _ = parser.parse_known_args()
HUB = args.hub.rstrip("/")

app = FastAPI(title="Attacker node")
PACKETS: dict[int, dict] = {}
STATUS = {"hub": HUB, "connected": False, "last_error": None}


def derive_key(secret: bytes) -> bytes:
    # The KDF construction is public knowledge (part of the protocol), not a secret.
    return HKDF(algorithm=hashes.SHA256(), length=32, salt=None, info=b"kyber-fpga-demo/aes256gcm").derive(secret)


def poll_hub():
    """Passive sniffing: periodically copy the public wire feed."""
    while True:
        try:
            with urllib.request.urlopen(f"{HUB}/api/wire/history", timeout=4) as r:
                for p in json.loads(r.read()):
                    PACKETS.setdefault(p["id"], p)
            STATUS.update(connected=True, last_error=None)
        except Exception as e:
            STATUS.update(connected=False, last_error=str(e))
        time.sleep(1.0)


threading.Thread(target=poll_hub, daemon=True).start()


@app.get("/api/status")
def status():
    return STATUS


@app.get("/api/packets")
def packets():
    return sorted(PACKETS.values(), key=lambda p: p["id"])


@app.post("/api/attack/{pid}")
async def attack(pid: int):
    p = PACKETS.get(pid)
    if not p:
        raise HTTPException(404, "unknown packet")
    nonce, body = bytes.fromhex(p["nonce"]), bytes.fromhex(p["body"])
    t0 = time.perf_counter()
    if p["channel"] == "rsa":
        fp, fq, steps = await run_in_threadpool(ATK.shor_factor, p["N"])  # simulated quantum computer, local CPU
        d = pow(p["e"], -1, (fp - 1) * (fq - 1))
        secret = ATK.rsa_decrypt_bytes(p["cts"], p["N"], d)
        try:
            plain = AESGCM(derive_key(secret)).decrypt(nonce, body, None).decode(errors="replace")
        except Exception:
            plain = None
        steps += [
            {"title": "Rebuild the private key", "detail": f"phi(N) = ({fp}-1)({fq}-1) = {(fp-1)*(fq-1)}; d = e^-1 mod phi = {d}"},
            {"title": "Recover the shared secret", "detail": f"Decrypting the sniffed RSA blocks gives the 256-bit secret {secret.hex()[:32]}…"},
            {"title": "Decrypt the message", "detail": f"HKDF → AES-GCM key → plaintext: “{plain}”"},
        ]
        return {"channel": "rsa", "broken": plain is not None, "plaintext": plain, "steps": steps,
                "seconds": round(time.perf_counter() - t0, 2), "factors": [fp, fq]}
    # Kyber
    info = ATK.KYBER_CORE_SVP[p["level"]]
    t1, tries = time.perf_counter(), 0
    while time.perf_counter() - t1 < 1.0:  # real AES-key guessing on this machine
        try:
            AESGCM(os.urandom(32)).decrypt(nonce, body, None)
        except Exception:
            pass
        tries += 1
    years = 2 ** 255 / tries / (3600 * 24 * 365)
    steps = [
        {"title": "Sniffed packet", "detail": f"public key {len(p['pk'])//2} B, Kyber ciphertext {len(p['kem_ct'])//2} B, body {len(body)} B"},
        {"title": "Try Shor's algorithm", "detail": "Not applicable: Kyber has no hidden group order / period for Shor's algorithm to find."},
        {"title": "Try guessing the AES key", "detail": f"{tries:,} guesses/s measured on this machine, 0 successes. 2^256 key space ≈ 10^{round(math.log10(years),1)} years."},
        {"title": "Try the lattice problem", "detail": f"Needs Module-LWE of dimension {info['lwe_dim']} ({info['name']}). Best known attack ≈ 2^{info['classical']} ops classical, 2^{info['quantum']} quantum (core-SVP, Kyber round-3 spec)."},
    ]
    return {"channel": "kyber", "broken": False, "plaintext": None, "steps": steps, "seconds": round(time.perf_counter() - t0, 2)}


@app.post("/api/lwe/{n}")
async def lwe(n: int):
    return await run_in_threadpool(ATK.lwe_attack, max(2, min(n, 40)), 3329, 2, 6.0)


@app.get("/")
def index():
    return FileResponse(HERE / "attacker_ui.html")


if __name__ == "__main__":
    import uvicorn
    print(f"Attacker node sniffing {HUB}  ->  open http://localhost:{args.port}")
    uvicorn.run(app, host="127.0.0.1", port=args.port)
