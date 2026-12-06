"""
ntt_dilithium.py — NTT/INTT + pointwise cho Dilithium, PORT BIT-EXACT từ ntt.c.

Dilithium dùng NTT ĐẦY ĐỦ (complete): q=8380417 có căn bậc 512 của đơn vị,
nên x^256+1 tách hết thành 256 thừa số bậc 1 -> "điểm" sau NTT là 256 số, phép
nhân điểm là nhân từng hệ số (pointwise). Khác Kyber (incomplete, basemul bậc 2).

    - NTT có 8 tầng (len = 128..1), Cooley-Tukey, Montgomery multiply.
    - invntt_tomont gồm hệ số f = mont^2/256 ở cuối.

Golden cho khối Unified NTT (chế độ Dilithium). Twiddle = DILITHIUM_ZETAS (Montgomery).
"""

from params import DIL_Q, DIL_F, DILITHIUM_ZETAS
from modular import dil_montgomery_reduce, i32


def ntt(a):
    """NTT tại chỗ, list 256 hệ số. Khớp void ntt() của reference."""
    k = 0
    length = 128
    while length > 0:
        start = 0
        while start < 256:
            k += 1
            zeta = DILITHIUM_ZETAS[k]
            for j in range(start, start + length):
                t = dil_montgomery_reduce(zeta * a[j + length])
                a[j + length] = i32(a[j] - t)
                a[j] = i32(a[j] + t)
            start += 2 * length
        length >>= 1
    return a


def invntt_tomont(a):
    """INTT tại chỗ (có hệ số tomont). Khớp void invntt_tomont() của reference."""
    f = DIL_F
    k = 256
    length = 1
    while length < 256:
        start = 0
        while start < 256:
            k -= 1
            zeta = -DILITHIUM_ZETAS[k]
            for j in range(start, start + length):
                t = a[j]
                a[j] = i32(t + a[j + length])
                a[j + length] = i32(t - a[j + length])
                a[j + length] = dil_montgomery_reduce(zeta * a[j + length])
            start += 2 * length
        length <<= 1
    for j in range(256):
        a[j] = dil_montgomery_reduce(f * a[j])
    return a


def pointwise(a, b):
    """Nhân điểm: c[i] = montgomery_reduce(a[i]*b[i])."""
    return [dil_montgomery_reduce(a[i] * b[i]) for i in range(256)]


def polymul(a, b):
    """Nhân đa thức negacyclic: a,b miền chuẩn -> tích chuẩn [0,q)."""
    na = ntt(list(a))
    nb = ntt(list(b))
    c = pointwise(na, nb)
    c = invntt_tomont(c)
    return [x % DIL_Q for x in c]


def _schoolbook(a, b):
    acc = [0] * 256
    for i in range(256):
        for j in range(256):
            k = i + j
            if k < 256: acc[k] += a[i] * b[j]
            else:       acc[k - 256] -= a[i] * b[j]
    return [x % DIL_Q for x in acc]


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
            if tag in ("A", "B", "NTTA", "PROD", "SCHOOL"):
                cur[tag] = [int(x) for x in nums]
    if cur: vecs.append(cur)
    return vecs

def _selftest():
    import os, random
    vp = os.path.join(os.path.dirname(__file__), "..", "vectors", "dilithium_ntt_vectors.txt")
    vecs = _load_vectors(vp)
    assert vecs, "no vectors loaded"
    for t, v in enumerate(vecs):
        got = [x % DIL_Q for x in ntt(list(v["A"]))]
        assert got == v["NTTA"], f"ntt mismatch vec {t}"
        prod = polymul(v["A"], v["B"])
        assert prod == v["PROD"], f"polymul vs reference mismatch vec {t}"
    rng = random.Random(5)
    for _ in range(100):
        a = [rng.randrange(DIL_Q) for _ in range(256)]
        b = [rng.randrange(DIL_Q) for _ in range(256)]
        assert polymul(a, b) == _schoolbook(a, b), "polymul != schoolbook"
    print(f"ntt_dilithium.py self-test OK  ({len(vecs)} ref-vectors bit-exact + 100 random vs schoolbook)")

if __name__ == "__main__":
    _selftest()
