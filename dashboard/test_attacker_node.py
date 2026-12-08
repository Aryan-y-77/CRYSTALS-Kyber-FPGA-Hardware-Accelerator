import asyncio, sys, pathlib
here = pathlib.Path(__file__).parent
sys.path.insert(0, str(here / "backend")); sys.path.insert(0, str(here / "attacker"))
import server as S
import attacker_app as A


async def main():
    txt = "Top secret exam paper"
    await S.legacy_send(S.LegacyReq(text=txt))
    await S.keygen(S.KeygenReq(level=3))
    await S.send(S.SendReq(text=txt))
    for p in await S.wire_history():       # what the attacker node would download from the hub
        A.PACKETS[p["id"]] = p
    for pid, p in A.PACKETS.items():
        r = await A.attack(pid)
        print(p["channel"], "-> broken:", r["broken"], "| plaintext:", r["plaintext"], "|", r["seconds"], "s")
        assert r["broken"] == (p["channel"] == "rsa")
        if r["broken"]:
            assert r["plaintext"] == txt
    print("ATTACKER NODE OK")

asyncio.run(main())
