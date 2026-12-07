"""
Self-test of the golden model.
  1. AES-256 against the FIPS-197 C.3 test vector
  2. NTT/INTT round trip and basemul == schoolbook (random polys)
  3. All Round-3 Kyber768 KATs (pk, sk, ct, ss) from PQCkemKAT_2400.rsp

Usage:  python test_golden.py [path/to/PQCkemKAT_2400.rsp] [max_count]
"""
import os
import random
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import kyber_ref as ky
from nist_drbg import CtrDrbg, aes256_encrypt


def check(name, ok):
    print(("PASS " if ok else "FAIL ") + name)
    return ok


def unit_tests():
    ok = True
    key = bytes(range(32))
    pt = bytes.fromhex("00112233445566778899aabbccddeeff")
    ok &= check("AES-256 FIPS-197 C.3",
                aes256_encrypt(key, pt).hex() == "8ea2b7ca516745bfeafc49904b496089")
    ok &= check("INV128 == 3303", ky.INV128 == 3303)
    rng = random.Random(1)
    for t in range(20):
        a = [rng.randrange(ky.Q) for _ in range(256)]
        b = [rng.randrange(ky.Q) for _ in range(256)]
        if ky.intt(ky.ntt(a)) != a:
            return check("NTT/INTT round trip", False)
        if ky.intt(ky.basemul(ky.ntt(a), ky.ntt(b))) != ky.schoolbook(a, b):
            return check("basemul == schoolbook", False)
    ok &= check("NTT/INTT round trip (20 random)", True)
    ok &= check("INTT(basemul(NTT a, NTT b)) == a*b (20 random)", True)
    return ok


def read_kat(path):
    vecs, cur = [], {}
    for line in open(path):
        line = line.strip()
        if not line or line.startswith('#'):
            continue
        key, _, val = line.partition(' = ')
        if key == 'count':
            if cur: vecs.append(cur)
            cur = {'count': int(val)}
        else:
            cur[key] = bytes.fromhex(val)
    if cur: vecs.append(cur)
    return vecs


def kat_inputs(seed):
    """Random bytes in the order PQCgenKAT_kem consumes them."""
    drbg = CtrDrbg(seed)
    d = drbg.random_bytes(32)    # indcpa_keypair
    z = drbg.random_bytes(32)    # crypto_kem_keypair
    m0 = drbg.random_bytes(32)   # crypto_kem_enc
    return d, z, m0


def kat_tests(path, max_count):
    vecs = read_kat(path)[:max_count]
    fails = 0
    for v in vecs:
        d, z, m0 = kat_inputs(v['seed'])
        pk, sk = ky.kem_keygen(d, z, 3)
        ct, ss = ky.kem_encaps(pk, m0, 3)
        ss2 = ky.kem_decaps(ct, sk, 3)
        bad_ct = bytearray(ct); bad_ct[0] ^= 1
        ss3 = ky.kem_decaps(bytes(bad_ct), sk, 3)
        good = (pk == v['pk'] and sk == v['sk'] and ct == v['ct']
                and ss == v['ss'] and ss2 == v['ss'] and ss3 != v['ss'])
        if not good:
            fails += 1
            print("FAIL KAT count=%d pk=%s sk=%s ct=%s ss=%s dec=%s" % (
                v['count'], pk == v['pk'], sk == v['sk'], ct == v['ct'],
                ss == v['ss'], ss2 == v['ss']))
    return check("Round-3 Kyber768 KAT: %d/%d vectors match (pk, sk, ct, ss, decaps, "
                 "implicit reject)" % (len(vecs) - fails, len(vecs)), fails == 0)


if __name__ == '__main__':
    here = os.path.dirname(os.path.abspath(__file__))
    path = sys.argv[1] if len(sys.argv) > 1 else os.path.join(here, 'kat', 'PQCkemKAT_2400.rsp')
    mx = int(sys.argv[2]) if len(sys.argv) > 2 else 100
    ok = unit_tests() and kat_tests(path, mx)
    print("GOLDEN MODEL: " + ("ALL PASS" if ok else "FAILURES"))
    sys.exit(0 if ok else 1)
