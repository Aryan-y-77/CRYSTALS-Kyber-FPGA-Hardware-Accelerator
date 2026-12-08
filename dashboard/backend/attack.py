"""
Attack Lab engines (all toy-sized, clearly labelled as such in the UI).

1. Toy RSA key transport (the "legacy" channel the audience knows).
2. Shor's algorithm: genuine quantum period finding, run on a state-vector simulation
   (QFT done with an FFT). Used to factor the toy RSA modulus -> private key -> secret.
3. Toy LWE (the problem Kyber is built on) attacked with LLL lattice reduction.
   Works at tiny dimension; the demo shows it stop working as dimension grows.
"""
import math
import os
import random
import time
from fractions import Fraction

import numpy as np

# ---------------------------------------------------------------- toy RSA
PRIMES = [17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61]  # N=p*q must exceed 255 and stay < 2**10... see below


def make_toy_rsa():
    """Returns (N, e, d, p, q). N in (255, 1024) so each secret BYTE fits, Shor sim stays fast."""
    while True:
        p, q = random.sample(PRIMES, 2)
        N = p * q
        if 256 < N < 1024:
            break
    phi = (p - 1) * (q - 1)
    e = next(x for x in (7, 5, 11, 13, 17, 19, 23, 3) if math.gcd(x, phi) == 1)
    return N, e, pow(e, -1, phi), p, q


def rsa_encrypt_bytes(data: bytes, N: int, e: int) -> list[int]:
    return [pow(b, e, N) for b in data]


def rsa_decrypt_bytes(cts: list[int], N: int, d: int) -> bytes:
    return bytes(pow(c, d, N) for c in cts)


# ---------------------------------------------------------------- Shor (simulated quantum)
def _continued_fraction_denominator(x: int, Q: int, N: int) -> int:
    """Best denominator < N of the fraction x/Q."""
    return Fraction(x, Q).limit_denominator(N).denominator


def shor_factor(N: int, seed=None):
    """Quantum order-finding on a simulated quantum computer. Returns (p, q, steps)."""
    rng = random.Random(seed)
    steps = []
    n = N.bit_length()
    t = 2 * n  # control-register qubits
    Q = 1 << t
    steps.append({"title": "Set up registers",
                  "detail": f"N = {N} needs n={n} bits. Control register: t = 2n = {t} qubits ({Q:,} basis states); work register: {n} qubits."})
    for attempt in range(1, 30):
        a = rng.randrange(2, N - 1)
        g = math.gcd(a, N)
        if g > 1:
            steps.append({"title": f"Pick a = {a}", "detail": f"gcd(a, N) = {g} > 1: lucky classical shortcut, factor found."})
            return g, N // g, steps
        steps.append({"title": f"Pick random a = {a}", "detail": f"gcd({a}, {N}) = 1, so a has a multiplicative order r modulo N (the smallest r with a^r ≡ 1 mod N). Finding r is the hard part classically."})
        # state after modular exponentiation: sum_x |x>|a^x mod N>
        x = np.arange(Q, dtype=np.int64)
        # build a^x mod N for every x (this table is what the quantum circuit's modular-exponentiation gate computes)
        cur = 1
        seq = []
        seen = {}
        i = 0
        while cur not in seen:
            seen[cur] = i
            seq.append(cur)
            cur = (cur * a) % N
            i += 1
        seq = np.array(seq, dtype=np.int64)  # purely periodic since gcd(a, N) = 1
        fx = seq[x % len(seq)]  # the period is never passed to the code below; it is rediscovered via the QFT
        # measure the work register: collapses control register onto all x with a^x = y
        y = int(fx[rng.randrange(Q)])
        amp = (fx == y).astype(np.float64)
        amp /= np.linalg.norm(amp)
        steps.append({"title": "Superposition + modular exponentiation",
                      "detail": f"Apply Hadamards, then compute |x⟩|a^x mod N⟩ for all {Q:,} values of x at once. Measuring the work register gave {y}; the control register collapses to the {int(amp.astype(bool).sum()):,} values of x where a^x ≡ {y} — a periodic comb."})
        # quantum Fourier transform of the control register
        spec = np.fft.fft(amp) / math.sqrt(Q)
        prob = np.abs(spec) ** 2
        prob /= prob.sum()
        k = int(np.searchsorted(np.cumsum(prob), rng.random()))
        k = min(k, Q - 1)
        steps.append({"title": "Quantum Fourier Transform + measure",
                      "detail": f"The QFT turns the periodic comb into sharp peaks at multiples of Q/r. Measuring the control register gave k = {k} (so k/Q = {k}/{Q} ≈ {k / Q:.5f})."})
        if k == 0:
            steps.append({"title": "Unlucky measurement", "detail": "k = 0 carries no information. Repeat."})
            continue
        r = _continued_fraction_denominator(k, Q, N)
        steps.append({"title": "Continued fractions → period r", "detail": f"The best rational approximation of {k}/{Q} has denominator r = {r}."})
        if pow(a, r, N) != 1:
            # try small multiples of r (standard post-processing)
            for mlt in range(2, 8):
                if pow(a, r * mlt, N) == 1:
                    r *= mlt
                    steps.append({"title": "Adjust period", "detail": f"Took multiple r = {r}."})
                    break
            else:
                steps.append({"title": "Bad period", "detail": f"a^{r} mod N ≠ 1. Repeat with a new run."})
                continue
        if r % 2:
            steps.append({"title": "Odd period", "detail": f"r = {r} is odd, so this a is no good. Pick another a."})
            continue
        half = pow(a, r // 2, N)
        if half == N - 1:
            steps.append({"title": "Trivial root", "detail": f"a^(r/2) ≡ -1 (mod N). Pick another a."})
            continue
        p = math.gcd(half - 1, N)
        q = math.gcd(half + 1, N)
        if 1 < p < N:
            steps.append({"title": "Factors from the period", "detail": f"a^(r/2) = {half}. gcd({half}-1, N) = {p}, gcd({half}+1, N) = {q}. So N = {p} × {N // p}."})
            return p, N // p, steps
    raise RuntimeError("Shor simulation failed after many attempts")


# ---------------------------------------------------------------- toy LWE + LLL
def lll_reduce(B: np.ndarray, delta=0.99, deadline=None):
    """Float LLL on integer row basis B (rows are vectors). Returns reduced basis or None on timeout."""
    B = B.astype(np.float64).copy()
    d = B.shape[0]

    def gso():
        Q, R = np.linalg.qr(B.T)
        diag = np.diag(R)
        mu = (R / diag[:, None]).T  # mu[i][j] = <b_i, b*_j> / <b*_j, b*_j>, j<=i
        return mu, diag ** 2

    mu, Bn = gso()
    k = 1
    while k < d:
        if deadline and time.perf_counter() > deadline:
            return None
        for j in range(k - 1, -1, -1):
            r = round(mu[k, j])
            if r:
                B[k] -= r * B[j]
                mu[k, : j + 1] -= r * mu[j, : j + 1]
        if Bn[k] >= (delta - mu[k, k - 1] ** 2) * Bn[k - 1]:
            k += 1
        else:
            B[[k, k - 1]] = B[[k - 1, k]]
            mu, Bn = gso()
            k = max(k - 1, 1)
    return B


def lwe_attack(n: int, q: int = 3329, eta: int = 2, budget_s: float = 6.0, seed=None):
    """Create a toy Module-LWE-like instance of dimension n and try to recover the secret with LLL."""
    rng = np.random.default_rng(seed)
    m = 2 * n
    A = rng.integers(0, q, size=(m, n))
    s = rng.integers(-eta, eta + 1, size=n)
    e = rng.integers(-eta, eta + 1, size=m)
    b = (A @ s + e) % q
    dim = m + n + 1
    M = np.zeros((dim, dim), dtype=np.int64)
    for i in range(m):
        M[i, i] = q
    for j in range(n):
        M[m + j, :m] = A[:, j]
        M[m + j, m + j] = 1
    M[m + n, :m] = b
    M[m + n, m + n] = 1
    t0 = time.perf_counter()
    R = lll_reduce(M, deadline=t0 + budget_s)
    took = time.perf_counter() - t0
    if R is None:
        return {"n": n, "success": False, "timeout": True, "seconds": round(took, 2), "lattice_dim": dim}
    for row in R:
        if abs(row[-1]) == 1:
            sign = row[-1]
            cand = np.rint(-row[m: m + n] * sign).astype(int)
            if np.array_equal(cand, s) or np.array_equal(-cand, s):
                return {"n": n, "success": True, "timeout": False, "seconds": round(took, 2), "lattice_dim": dim}
    return {"n": n, "success": False, "timeout": False, "seconds": round(took, 2), "lattice_dim": dim}


# Kyber round-3 specification, "core-SVP" hardness estimates (log2 of operations).
# Source: CRYSTALS-Kyber round-3 submission, Table 4. Verify before putting on a slide.
KYBER_CORE_SVP = {
    2: {"name": "Kyber512", "classical": 118, "quantum": 107, "lwe_dim": 512},
    3: {"name": "Kyber768", "classical": 183, "quantum": 166, "lwe_dim": 768},
    4: {"name": "Kyber1024", "classical": 256, "quantum": 232, "lwe_dim": 1024},
}
