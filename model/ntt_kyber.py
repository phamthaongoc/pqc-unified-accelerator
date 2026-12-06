"""
ntt_kyber.py — NTT/INTT + basemul cho Kyber, PORT BIT-EXACT từ reference ntt.c.

Kyber dùng NTT "KHÔNG đầy đủ" (incomplete): q=3329 có căn bậc 256 của đơn vị
nhưng KHÔNG có bậc 512, nên x^256+1 tách thành 128 đa thức bậc 2
(x^2 - zeta). Vì vậy:
    - NTT có 7 tầng (len = 128,64,...,2), butterfly kiểu Cooley-Tukey.
    - "điểm" sau NTT là 128 đa thức bậc 1 -> phép nhân điểm là basemul bậc 2.

Golden cho khối Unified NTT (chế độ Kyber). Twiddle = KYBER_ZETAS (miền Montgomery).
"""

from params import KYBER_Q, KYBER_F, KYBER_ZETAS
from modular import kyber_fqmul, kyber_barrett_reduce, i16


def ntt(r):
    """NTT tại chỗ trên list 256 hệ số (int). Khớp void ntt() của reference."""
    k = 1
    length = 128
    while length >= 2:
        start = 0
        while start < 256:
            zeta = KYBER_ZETAS[k]; k += 1
            for j in range(start, start + length):
                t = kyber_fqmul(zeta, r[j + length])
                r[j + length] = i16(r[j] - t)
                r[j] = i16(r[j] + t)
            start += 2 * length
        length >>= 1
    return r


def invntt(r):
    """INTT tại chỗ. Khớp void invntt() của reference (gồm hệ số f cuối)."""
    k = 127
    length = 2
    while length <= 128:
        start = 0
        while start < 256:
            zeta = KYBER_ZETAS[k]; k -= 1
            for j in range(start, start + length):
                t = r[j]
                r[j] = kyber_barrett_reduce(t + r[j + length])
                r[j + length] = i16(r[j + length] - t)
                r[j + length] = kyber_fqmul(zeta, r[j + length])
            start += 2 * length
        length <<= 1
    for j in range(256):
        r[j] = kyber_fqmul(r[j], KYBER_F)
    return r


def basemul(a0, a1, b0, b1, zeta):
    """Nhân 2 đa thức bậc 1 trong vành Z_q[x]/(x^2 - zeta). Trả (r0, r1)."""
    r0 = kyber_fqmul(a1, b1)
    r0 = kyber_fqmul(r0, zeta)
    r0 = i16(r0 + kyber_fqmul(a0, b0))
    r1 = kyber_fqmul(a0, b1)
    r1 = i16(r1 + kyber_fqmul(a1, b0))
    return r0, r1


def poly_basemul(a, b):
    """Khớp poly_basemul_montgomery: dùng zetas[64+i] và dấu âm xen kẽ."""
    r = [0] * 256
    for i in range(256 // 4):
        z = KYBER_ZETAS[64 + i]
        r[4*i],   r[4*i+1] = basemul(a[4*i],   a[4*i+1], b[4*i],   b[4*i+1],  z)
        r[4*i+2], r[4*i+3] = basemul(a[4*i+2], a[4*i+3], b[4*i+2], b[4*i+3], i16(-z))
    return r


def polymul(a, b):
    """Nhân đa thức negacyclic đầy đủ qua NTT: a,b ở miền chuẩn -> tích chuẩn [0,q)."""
    na = ntt(list(a))
    nb = ntt(list(b))
    c = poly_basemul(na, nb)
    c = invntt(c)
    return [x % KYBER_Q for x in c]


def _schoolbook(a, b):
    acc = [0] * 256
    for i in range(256):
        for j in range(256):
            k = i + j
            if k < 256: acc[k] += a[i] * b[j]
            else:       acc[k - 256] -= a[i] * b[j]
    return [x % KYBER_Q for x in acc]


# ------------------------------ self test -----------------------------------
def _load_vectors(path):
    vecs = []
    cur = {}
    for line in open(path):
        line = line.strip()
        if line.startswith("VEC"):
            if cur: vecs.append(cur); cur = {}
        elif line[:1].isalpha() and " " in line:
            tag, *nums = line.split()
            if tag in ("A", "B", "NTTA", "PROD"):
                cur[tag] = [int(x) for x in nums]
    if cur: vecs.append(cur)
    return vecs

def _selftest():
    import os, random
    vp = os.path.join(os.path.dirname(__file__), "..", "vectors", "kyber_ntt_vectors.txt")
    vecs = _load_vectors(vp)
    assert vecs, "no vectors loaded"
    for t, v in enumerate(vecs):
        got = [x % KYBER_Q for x in ntt(list(v["A"]))]
        assert got == v["NTTA"], f"ntt mismatch vec {t}"
        prod = polymul(v["A"], v["B"])
        assert prod == v["PROD"], f"polymul vs reference mismatch vec {t}"
    # NTT-based polymul == schoolbook, nhiều ngẫu nhiên
    rng = random.Random(3)
    for _ in range(300):
        a = [rng.randrange(KYBER_Q) for _ in range(256)]
        b = [rng.randrange(KYBER_Q) for _ in range(256)]
        assert polymul(a, b) == _schoolbook(a, b), "polymul != schoolbook"
    print(f"ntt_kyber.py self-test OK  ({len(vecs)} ref-vectors bit-exact + 300 random vs schoolbook)")

if __name__ == "__main__":
    _selftest()
