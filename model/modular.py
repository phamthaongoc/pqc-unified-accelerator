"""
modular.py — số học modulo tham chiếu, PORT BIT-EXACT từ reference C reduce.c.

Mục đích: đây là "golden" cho khối Modular Reduction / Butterfly trong RTL.
Mọi phép đều mô phỏng đúng kiểu số nguyên có dấu cố định bit của C
(int16/int32/int64, dịch phải số học), để kết quả khớp từng bit với phần cứng
cũng như với reference.

Hai modulus:
    Kyber     q = 3329      Montgomery R = 2^16
    Dilithium q = 8380417   Montgomery R = 2^32
"""

from params import KYBER_Q, KYBER_QINV, DIL_Q, DIL_QINV


# --------- tiện ích: ép về số nguyên có dấu n-bit (two's complement) ----------
def to_int(x, bits):
    m = 1 << bits
    x &= m - 1
    if x >= (m >> 1):
        x -= m
    return x

def i16(x): return to_int(x, 16)
def i32(x): return to_int(x, 32)
def i64(x): return to_int(x, 64)
# Python '>>' trên số âm đã là dịch phải số học (floor), khớp hành vi C trên
# số có dấu đã chuẩn two's-complement, nên chỉ cần ép bit trước khi dịch.


# =========================== KYBER (q = 3329) ================================
def kyber_montgomery_reduce(a):
    """mont_reduce: trả về số ~ a * 2^-16 mod q, trong {-q+1..q-1}. (int32 in -> int16 out)"""
    a = i32(a)
    t = i16(i16(a) * KYBER_QINV)          # t = (int16)a * QINV, ép int16
    t = i32(a - i32(t * KYBER_Q)) >> 16   # (a - t*q) >> 16, số học 32-bit
    return i16(t)

def kyber_barrett_reduce(a):
    """barrett: đại diện tâm của a mod q trong {-(q-1)/2..(q-1)/2}. (int16 in/out)"""
    a = i16(a)
    v = ((1 << 26) + KYBER_Q // 2) // KYBER_Q
    t = i16((i32(v * a) + (1 << 25)) >> 26)
    t = i16(t * KYBER_Q)
    return i16(a - t)

def kyber_fqmul(a, b):
    """nhân rồi Montgomery reduce: ~ a*b*2^-16 mod q."""
    return kyber_montgomery_reduce(i32(a) * i32(b))


# ========================= DILITHIUM (q = 8380417) ==========================
def dil_montgomery_reduce(a):
    """mont_reduce: trả về r ~ a*2^-32 mod q, với -q < r < q. (int64 in -> int32 out)"""
    a = i64(a)
    t = i32(i32(a) * DIL_QINV)            # t = (int32)a * QINV, ép int32
    t = i64(a - i64(t * DIL_Q)) >> 32     # (a - t*q) >> 32, số học 64-bit
    return i32(t)

def dil_reduce32(a):
    """reduce32: r ~ a mod q trong [-6283008, 6283008]. (int32)"""
    a = i32(a)
    t = i32((a + (1 << 22)) >> 23)
    t = i32(a - i32(t * DIL_Q))
    return t

def dil_caddq(a):
    """cộng q nếu âm -> đưa về [0, q)."""
    a = i32(a)
    a = i32(a + ((a >> 31) & DIL_Q))
    return a

def dil_freeze(a):
    """đại diện chuẩn r = a mod+ q trong [0, q)."""
    return dil_caddq(dil_reduce32(a))


# ------------------------------ self test -----------------------------------
def _selftest():
    import random
    rng = random.Random(1)
    # Kyber: montgomery_reduce(a) ≡ a * 2^-16 (mod q)
    Rinv_k = pow(1 << 16, -1, KYBER_Q)
    for _ in range(200000):
        a = rng.randint(-KYBER_Q * (1 << 15), KYBER_Q * (1 << 15) - 1)
        r = kyber_montgomery_reduce(a)
        assert (r - a * Rinv_k) % KYBER_Q == 0
        assert -KYBER_Q < r < KYBER_Q
    for _ in range(200000):
        a = rng.randint(-32768, 32767)
        r = kyber_barrett_reduce(a)
        assert (r - a) % KYBER_Q == 0
        assert -(KYBER_Q - 1)//2 <= r <= (KYBER_Q - 1)//2
    # Dilithium: montgomery_reduce(a) ≡ a * 2^-32 (mod q)
    Rinv_d = pow(1 << 32, -1, DIL_Q)
    for _ in range(200000):
        a = rng.randint(-(DIL_Q << 31), (DIL_Q << 31))
        r = dil_montgomery_reduce(a)
        assert (r - a * Rinv_d) % DIL_Q == 0
        assert -DIL_Q < r < DIL_Q
    for _ in range(200000):
        a = rng.randint(-(1 << 31) + (1 << 22) + 1, (1 << 31) - (1 << 22) - 1)
        assert (dil_reduce32(a) - a) % DIL_Q == 0
        assert 0 <= dil_freeze(a) < DIL_Q
    print("modular.py  self-test OK  (Kyber + Dilithium reduction, 1.0M cases)")

if __name__ == "__main__":
    _selftest()
