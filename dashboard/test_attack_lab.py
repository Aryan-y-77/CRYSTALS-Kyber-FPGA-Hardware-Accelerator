import asyncio, sys, pathlib
sys.path.insert(0, str(pathlib.Path(__file__).parent / "backend"))
import server as S


async def main():
    secret_text = "Top secret exam paper"
    await S.legacy_send(S.LegacyReq(text=secret_text))
    await S.keygen(S.KeygenReq(level=3))
    assert (await S.send(S.SendReq(text=secret_text)))["delivered"]
    wire = await S.wire_history()
    rsa = [p for p in wire if p["channel"] == "rsa"][-1]
    ky = [p for p in wire if p["channel"] == "kyber"][-1]
    # the wire must never contain the plaintext or any key material beyond public data
    blob = str(wire)
    assert secret_text not in blob and secret_text.encode().hex() not in blob
    print("wire packets:", [p["channel"] for p in wire])

    a = await S.attack_shor(S.AttackShorReq(N=rsa["N"], e=rsa["e"], cts=rsa["cts"], nonce=rsa["nonce"], body=rsa["body"]))
    assert a["plaintext"] == secret_text, a
    print("RSA channel BROKEN using wire data only ->", a["plaintext"])
    k = await S.attack_kyber(S.AttackKyberReq(level=ky["level"], pk=ky["pk"], kem_ct=ky["kem_ct"], nonce=ky["nonce"], body=ky["body"]))
    assert k["recovered"] is False
    print("Kyber channel safe:", k["guess_rate_per_s"], "guesses/s, 10^", k["guess_years_log10"], "years")
    print("ATTACKER FLOW OK")

asyncio.run(main())
