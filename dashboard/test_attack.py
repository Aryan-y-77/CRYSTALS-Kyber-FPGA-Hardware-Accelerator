import sys, pathlib, time
sys.path.insert(0, str(pathlib.Path(__file__).parent / "backend"))
import attack as A

for _ in range(3):
    N, e, d, p, q = A.make_toy_rsa()
    t = time.time()
    fp, fq, steps = A.shor_factor(N)
    assert fp * fq == N
    d2 = pow(e, -1, (fp - 1) * (fq - 1))
    msg = bytes(range(32))
    assert A.rsa_decrypt_bytes(A.rsa_encrypt_bytes(msg, N, e), N, d2) == msg
    print("Shor OK N=", N, "=", fp, "x", fq, "steps", len(steps), round(time.time() - t, 2), "s")

for n in (2, 4, 6, 8, 10, 12, 16, 20, 24):
    print(A.lwe_attack(n, seed=n))
