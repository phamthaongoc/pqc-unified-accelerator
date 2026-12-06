"""
params.py — tham số & hằng số cho Kyber (ML-KEM) và Dilithium (ML-DSA).

Các bảng zeta (twiddle factor) được trích tự động từ reference C của pq-crystals
(file model/_zetas.py) và nằm ở MIỀN MONTGOMERY — tức mỗi giá trị đã nhân sẵn R mod q:
    - Kyber:     R = 2^16,  zeta_stored = zeta * 2^16 mod q   (int16, dấu, |.| < q)
    - Dilithium: R = 2^32,  zeta_stored = zeta * 2^32 mod q   (int32, dấu)

Khi phần cứng nạp twiddle ROM, nạp đúng các giá trị này nếu butterfly dùng
Montgomery multiply (giống reference). Nếu RTL dùng Barrett với twiddle ở miền
chuẩn, cần quy đổi lại (nhân R^-1). Golden model này bám đúng reference để test
bit-exact, nên dùng bảng Montgomery.
"""

from _zetas import KYBER_ZETAS, DILITHIUM_ZETAS

# ----------------------------- Kyber (ML-KEM) -----------------------------
KYBER_Q   = 3329            # modulus (12-bit)
KYBER_N   = 256             # bậc đa thức
KYBER_ROOT_OF_UNITY = 17    # căn nguyên thủy bậc 256 của đơn vị mod q
# Montgomery cho Kyber: R = 2^16
KYBER_MONT = -1044          # 2^16 mod q (dạng tâm)   (= reduce.h MONT)
KYBER_QINV = -3327          # q^-1 mod 2^16            (= reduce.h QINV)
KYBER_F    = 1441           # mont^2 / 128, hệ số cuối invntt

# --------------------------- Dilithium (ML-DSA) ---------------------------
DIL_Q     = 8380417         # modulus (23-bit) = 2^23 - 2^13 + 1
DIL_N     = 256
DIL_D     = 13              # số bit dropped trong Power2Round
DIL_ROOT_OF_UNITY = 1753    # căn nguyên thủy bậc 512 của đơn vị mod q
# Montgomery cho Dilithium: R = 2^32
DIL_MONT  = -4186625        # 2^32 mod q (dạng tâm)    (= reduce.h MONT)
DIL_QINV  = 58728449        # q^-1 mod 2^32            (= reduce.h QINV)
DIL_F     = 41978           # mont^2 / 256, hệ số cuối invntt_tomont

assert len(KYBER_ZETAS) == 128
assert len(DILITHIUM_ZETAS) == 256
