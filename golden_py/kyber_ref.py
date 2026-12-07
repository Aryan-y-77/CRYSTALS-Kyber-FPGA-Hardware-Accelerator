"""
Golden model: CRYSTALS-Kyber Round-3 (NIST round-3 submission, v3.02).
Plain modular arithmetic (no Montgomery), standard library only.

Conventions match the round-3 reference code byte-for-byte:
  pk = Encode12(t_hat) || rho
  sk = Encode12(s_hat) || pk || H(pk) || z
  ct = Encode_du(Compress(u)) || Encode_dv(Compress(v))
Hash steps (round-3, NOT FIPS 203):
  KeyGen : (rho, sigma) = G(d)
  Encaps : m = H(m0); (Kbar, r) = G(m || H(pk)); K = KDF(Kbar || H(c))
  Decaps : m' = Dec; (Kbar', r') = G(m' || h); c' = Enc(pk, m', r');
           K = KDF(Kbar' || H(c)) if c == c' else KDF(z || H(c))
"""
import hashlib

Q = 3329
N = 256

PARAMS = {  # k : (eta1, eta2, du, dv)
    2: (3, 2, 10, 4),
    3: (2, 2, 10, 4),
    4: (2, 2, 11, 5),
}


# ---------------------------------------------------------------- symmetric
def H(x):   return hashlib.sha3_256(x).digest()
def G(x):   d = hashlib.sha3_512(x).digest(); return d[:32], d[32:]
def KDF(x): return hashlib.shake_256(x).digest(32)
def PRF(s, b, n): return hashlib.shake_256(s + bytes([b])).digest(n)
def XOF(rho, i, j, n): return hashlib.shake_128(rho + bytes([i, j])).digest(n)


# ---------------------------------------------------------------- NTT
def brv7(x):
    return int(format(x, '07b')[::-1], 2)

ZETAS = [pow(17, brv7(k), Q) for k in range(128)]   # zetas[k] = 17^brv7(k)
INV128 = pow(128, -1, Q)                            # 3303


def ntt(f):
    r = list(f)
    k = 1
    length = 128
    while length >= 2:
        for start in range(0, N, 2 * length):
            z = ZETAS[k]; k += 1
            for j in range(start, start + length):
                t = z * r[j + length] % Q
                r[j + length] = (r[j] - t) % Q
                r[j] = (r[j] + t) % Q
        length //= 2
    return r


def intt(f):
    r = list(f)
    k = 127
    length = 2
    while length <= 128:
        for start in range(0, N, 2 * length):
            z = ZETAS[k]; k -= 1
            for j in range(start, start + length):
                t = r[j]
                r[j] = (t + r[j + length]) % Q
                r[j + length] = z * (r[j + length] - t) % Q
        length *= 2
    return [x * INV128 % Q for x in r]


def basemul(a, b):
    """Pointwise product of two NTT-domain polynomials (128 degree-1 pairs)."""
    r = [0] * N
    for i in range(64):
        z = ZETAS[64 + i]
        for (p, zz) in ((4 * i, z), (4 * i + 2, Q - z)):
            a0, a1, b0, b1 = a[p], a[p + 1], b[p], b[p + 1]
            r[p] = (a0 * b0 + a1 * b1 % Q * zz) % Q
            r[p + 1] = (a0 * b1 + a1 * b0) % Q
    return r


def gamma(i):
    """Twiddle for pair i (0..127) in basemul: zeta^(2*brv7(i)+1)."""
    return pow(17, 2 * brv7(i) + 1, Q)


def padd(a, b): return [(x + y) % Q for x, y in zip(a, b)]
def psub(a, b): return [(x - y) % Q for x, y in zip(a, b)]


def schoolbook(a, b):
    """Reference negacyclic product in Z_q[X]/(X^256+1), for self-test."""
    r = [0] * N
    for i in range(N):
        for j in range(N):
            if i + j < N: r[i + j] += a[i] * b[j]
            else:         r[i + j - N] -= a[i] * b[j]
    return [x % Q for x in r]


# ---------------------------------------------------------------- sampling
def parse(stream_fn):
    """Uniform rejection sampling from an XOF byte stream (Algorithm 1)."""
    nbytes = 3 * 168
    while True:
        buf = stream_fn(nbytes)
        a, i = [], 0
        while len(a) < N and i + 3 <= len(buf):
            d1 = buf[i] | ((buf[i + 1] & 0x0F) << 8)
            d2 = (buf[i + 1] >> 4) | (buf[i + 2] << 4)
            i += 3
            if d1 < Q: a.append(d1)
            if d2 < Q and len(a) < N: a.append(d2)
        if len(a) == N:
            return a
        nbytes += 168


def cbd(buf, eta):
    bits = int.from_bytes(buf, 'little')
    r = []
    for i in range(N):
        x = sum((bits >> (2 * eta * i + j)) & 1 for j in range(eta))
        y = sum((bits >> (2 * eta * i + eta + j)) & 1 for j in range(eta))
        r.append((x - y) % Q)
    return r


def gen_matrix(rho, k, transposed):
    A = [[None] * k for _ in range(k)]
    for i in range(k):
        for j in range(k):
            x, y = (i, j) if transposed else (j, i)
            A[i][j] = parse(lambda n, x=x, y=y: XOF(rho, x, y, n))
    return A


# ---------------------------------------------------------------- encode
def encode(poly, d):
    v = 0
    for i, c in enumerate(poly):
        v |= (c & ((1 << d) - 1)) << (d * i)
    return v.to_bytes(d * N // 8, 'little')


def decode(b, d):
    v = int.from_bytes(b, 'little')
    m = (1 << d) - 1
    return [(v >> (d * i)) & m for i in range(N)]


def compress(x, d):   return ((x << d) + Q // 2) // Q % (1 << d)
def decompress(y, d): return (y * Q + (1 << (d - 1))) >> d


def pcompress(p, d):   return [compress(c, d) for c in p]
def pdecompress(p, d): return [decompress(c, d) for c in p]


# ---------------------------------------------------------------- CPA-PKE
def cpa_keygen(d, k, trace=None):
    eta1, _, _, _ = PARAMS[k]
    rho, sigma = G(d)
    A = gen_matrix(rho, k, transposed=False)
    s = [cbd(PRF(sigma, n, 64 * eta1), eta1) for n in range(k)]
    e = [cbd(PRF(sigma, k + n, 64 * eta1), eta1) for n in range(k)]
    s_hat = [ntt(p) for p in s]
    e_hat = [ntt(p) for p in e]
    t_hat = []
    for i in range(k):
        acc = [0] * N
        for j in range(k):
            acc = padd(acc, basemul(A[i][j], s_hat[j]))
        t_hat.append(padd(acc, e_hat[i]))
    pk = b''.join(encode(p, 12) for p in t_hat) + rho
    sk = b''.join(encode(p, 12) for p in s_hat)
    if trace is not None:
        trace.update(rho=rho, sigma=sigma, A=A, s=s, e=e,
                     s_hat=s_hat, e_hat=e_hat, t_hat=t_hat)
    return pk, sk


def cpa_enc(pk, m, coins, k, trace=None):
    eta1, eta2, du, dv = PARAMS[k]
    t_hat = [decode(pk[384 * i:384 * (i + 1)], 12) for i in range(k)]
    rho = pk[384 * k:]
    At = gen_matrix(rho, k, transposed=True)
    r = [cbd(PRF(coins, n, 64 * eta1), eta1) for n in range(k)]
    e1 = [cbd(PRF(coins, k + n, 64 * eta2), eta2) for n in range(k)]
    e2 = cbd(PRF(coins, 2 * k, 64 * eta2), eta2)
    r_hat = [ntt(p) for p in r]
    u = []
    for i in range(k):
        acc = [0] * N
        for j in range(k):
            acc = padd(acc, basemul(At[i][j], r_hat[j]))
        u.append(padd(intt(acc), e1[i]))
    acc = [0] * N
    for j in range(k):
        acc = padd(acc, basemul(t_hat[j], r_hat[j]))
    mpoly = pdecompress(decode(m, 1), 1)
    v = padd(padd(intt(acc), e2), mpoly)
    c1 = b''.join(encode(pcompress(p, du), du) for p in u)
    c2 = encode(pcompress(v, dv), dv)
    if trace is not None:
        trace.update(At=At, r=r, e1=e1, e2=e2, r_hat=r_hat, u=u, v=v,
                     mpoly=mpoly, t_hat_enc=t_hat)
    return c1 + c2


def cpa_dec(sk, c, k, trace=None):
    _, _, du, dv = PARAMS[k]
    lu = du * N // 8
    u = [pdecompress(decode(c[lu * i:lu * (i + 1)], du), du) for i in range(k)]
    v = pdecompress(decode(c[lu * k:], dv), dv)
    s_hat = [decode(sk[384 * i:384 * (i + 1)], 12) for i in range(k)]
    acc = [0] * N
    for j in range(k):
        acc = padd(acc, basemul(s_hat[j], ntt(u[j])))
    w = psub(v, intt(acc))
    m = encode(pcompress(w, 1), 1)
    if trace is not None:
        trace.update(u_dec=u, v_dec=v, w=w)
    return m


# ---------------------------------------------------------------- CCA-KEM
def kem_keygen(d, z, k=3, trace=None):
    pk, skc = cpa_keygen(d, k, trace)
    sk = skc + pk + H(pk) + z
    return pk, sk


def kem_encaps(pk, m0, k=3, trace=None):
    m = H(m0)
    kbar, coins = G(m + H(pk))
    c = cpa_enc(pk, m, coins, k, trace)
    K = KDF(kbar + H(c))
    if trace is not None:
        trace.update(m=m, kbar=kbar, coins=coins)
    return c, K


def kem_decaps(c, sk, k=3, trace=None):
    skc = sk[:384 * k]
    pk = sk[384 * k:768 * k + 32]
    h = sk[768 * k + 32:768 * k + 64]
    z = sk[768 * k + 64:768 * k + 96]
    m = cpa_dec(skc, c, k, trace)
    kbar, coins = G(m + h)
    c2 = cpa_enc(pk, m, coins, k)
    ok = (c2 == c)
    K = KDF((kbar if ok else z) + H(c))
    if trace is not None:
        trace.update(m_dec=m, fo_pass=ok)
    return K
