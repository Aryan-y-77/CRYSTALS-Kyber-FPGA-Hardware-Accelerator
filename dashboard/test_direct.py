"""Socket-free end-to-end test: calls the endpoint coroutines directly."""
import asyncio, sys, pathlib
sys.path.insert(0, str(pathlib.Path(__file__).parent / "backend"))
import server as S


async def main():
    print("status", await S.status())
    for lv in (2, 3, 4):
        await S.keygen(S.KeygenReq(level=lv))
        r = await S.send(S.SendReq(text="hello Kyber"))
        assert r["delivered"], lv
        print("level", lv, "delivered OK")
    r = await S.send(S.SendReq(text="x", tamper=True))
    assert r["delivered"] is False
    print("tampered message correctly rejected")
    ev = await S.history()
    assert all(e.get("verified", True) for e in ev), "mismatch vs reference"
    print("selftest", await S.selftest(n=1))
    print("ALL OK, events:", len(ev))

asyncio.run(main())
