#!/usr/bin/env python3
"""
gen_dil_keygen_vectors.py — Golden model cho Dilithium-3 (ML-DSA-65) KeyGen.

Dung model Python bit-exact (ntt_dilithium.py, modular.py) de tao ket qua
mong doi cho tb_dil_keygen.v.

Quy trinh KeyGen (FIPS 204, Algorithm 1 — ML-DSA.KeyGen):
  Phase 1: (rho, rho', K) = SHAKE256(xi || k || l)
            k=6, l=5, output 128 bytes = 32 + 64 + 32
  Phase 2: A_hat[i][j] = RejNTTPoly( SHAKE128(rho || j || i) )
            i = 0..5 (k=6 rows), j = 0..4 (l=5 cols)
  Phase 3: s1[j] = RejBoundedPoly( SHAKE256(rho' || j),     eta=4 )  j=0..4
            s2[i] = RejBoundedPoly( SHAKE256(rho' || l+i),   eta=4 )  i=0..5
  Phase 4: s1_hat[j] = NTT(s1[j])                                     j=0..4
  Phase 5: t[i] = INTT( sum_j( A_hat[i][j] * s1_hat[j] ) ) + s2[i]  i=0..5
  Phase 6: (t1[i], t0[i]) = Power2Round(t[i], d=13)                  i=0..5

Bridge STORE conversion: signed -> unsigned [0, q-1]:
    if val < 0:   val + q
    if val >= q:   val - q
    (Python equivalent: val % q)

Dilithium-3 parameters (ML-DSA-65):
    q = 8380417, n = 256, k = 6, l = 5, eta = 4, d = 13
"""

import sys, os, struct, hashlib

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'model'))

from params import DIL_Q, DIL_N, DIL_D, DIL_F, DILITHIUM_ZETAS
from modular import dil_montgomery_reduce, dil_reduce32, dil_caddq, dil_freeze, i32
from ntt_dilithium import ntt, invntt_tomont, pointwise

# Dilithium-3 (ML-DSA-65) parameters
DIL_K   = 6     # rows of A, length of s2 / t
DIL_L   = 5     # cols of A, length of s1
DIL_ETA = 4     # bound for secret coefficients

VECDIR = os.path.join(os.path.dirname(__file__), 'vectors')


# =============================================================================
# Hash / XOF wrappers
# =============================================================================
def shake128(data, length):
    return hashlib.shake_128(data).digest(length)

def shake256(data, length):
    return hashlib.shake_256(data).digest(length)


# =============================================================================
# Sampling: RejNTTPoly — FIPS 204 Algorithm 30 (CoeffFromThreeBytes)
# =============================================================================
def rej_uniform_poly(xof_bytes):
    """
    Rejection-uniform sampling: consume 3-byte groups from XOF,
    accept candidates z < q where z is 23-bit (bit 23 cleared).
    Returns 256 coefficients in [0, q-1].
    """
    coeffs = []
    i = 0
    while len(coeffs) < 256:
        b0 = xof_bytes[i]
        b1 = xof_bytes[i + 1]
        b2 = xof_bytes[i + 2]
        i += 3
        # 24-bit LE value with bit 23 cleared
        z = b0 | (b1 << 8) | ((b2 & 0x7F) << 16)
        if z < DIL_Q:
            coeffs.append(z)
    return coeffs


# =============================================================================
# Sampling: RejBoundedPoly — FIPS 204 Algorithm 31 (CoeffFromHalfByte)
# =============================================================================
def rej_bounded_poly(prf_bytes, eta):
    """
    Rejection-bounded sampling: consume nibbles from XOF,
    accept candidates z0, z1 < 2*eta+1.
    Coefficient = eta - z.
    Returns 256 coefficients in [0, q-1] (negative values mapped as q + val).
    """
    coeffs = []
    i = 0
    while len(coeffs) < 256:
        byte_val = prf_bytes[i]
        i += 1
        z0 = byte_val & 0x0F
        z1 = (byte_val >> 4) & 0x0F
        if z0 < 2 * eta + 1:
            val = eta - z0
            coeffs.append(val % DIL_Q)
            if len(coeffs) >= 256:
                break
        if z1 < 2 * eta + 1:
            val = eta - z1
            coeffs.append(val % DIL_Q)
    return coeffs


# =============================================================================
# Power2Round — FIPS 204 Algorithm 35
# =============================================================================
def power2round(r, d=DIL_D):
    """
    Power2Round(r, d):
      r0 = r mod 2^d  (centered: if r0 > 2^(d-1) then r0 -= 2^d)
      r1 = (r - r0) / 2^d
    Returns (r1, r0) where r0 is stored as unsigned [0, q-1].
    """
    r0_low = r & ((1 << d) - 1)  # low d bits
    if r0_low > (1 << (d - 1)):
        r0 = r0_low - (1 << d)
        r1 = (r >> d) + 1
    else:
        r0 = r0_low
        r1 = r >> d
    # Store r0 in [0, q-1]
    r0_unsigned = r0 % DIL_Q
    return (r1, r0_unsigned)


# =============================================================================
# Bridge STORE conversion: signed -> unsigned [0, q-1]
# =============================================================================
def to_unsigned(val, q=DIL_Q):
    """Match bridge STORE: signed -> unsigned [0, q-1]."""
    return val % q


# =============================================================================
# Full Dilithium-3 (ML-DSA-65) KeyGen
# =============================================================================
def keygen(seed_bytes):
    assert len(seed_bytes) == 32

    # Phase 1: (rho, rho', K) = SHAKE256(xi || k || l)
    # FIPS 204: H(xi || k || l, 128) -> 32 + 64 + 32 = 128 bytes
    h_input = seed_bytes + bytes([DIL_K, DIL_L])
    h = shake256(h_input, 128)
    rho      = h[0:32]       # 32 bytes — public seed for A
    rho_prime = h[32:96]     # 64 bytes — secret seed for s1, s2
    K        = h[96:128]     # 32 bytes — secret key component

    # Phase 2: A_hat[i][j] = RejNTTPoly( SHAKE128(rho || j || i) )
    # FIPS 204: input order is (rho || IntegerToBits(s, 8) || IntegerToBits(r, 8))
    # where s = j (column), r = i (row)
    a_hat = [[None] * DIL_L for _ in range(DIL_K)]
    for i in range(DIL_K):
        for j in range(DIL_L):
            xof_input  = rho + bytes([j, i])
            xof_output = shake128(xof_input, 4096)  # plenty of bytes
            a_hat[i][j] = rej_uniform_poly(xof_output)

    # Phase 3: s1[j] = RejBoundedPoly( SHAKE256(rho' || N), eta=4 )
    #           N = 0..4 for s1, N = 5..10 for s2
    s1 = [None] * DIL_L
    s2 = [None] * DIL_K
    for N in range(DIL_L + DIL_K):
        prf_input  = rho_prime + bytes([N & 0xFF, (N >> 8) & 0xFF])  # 2-byte LE nonce
        prf_output = shake256(prf_input, 512)  # plenty of bytes for eta=4
        poly = rej_bounded_poly(prf_output, DIL_ETA)
        if N < DIL_L:
            s1[N] = poly
        else:
            s2[N - DIL_L] = poly

    # Phase 4: s1_hat[j] = NTT(s1[j])
    # HW: LOAD from poly_ram (unsigned) -> NTT core (zero-extend to signed)
    #     NTT operates in signed domain -> STORE back (unsigned)
    s1_hat = [None] * DIL_L
    for j in range(DIL_L):
        s1_ntt = ntt(list(s1[j]))
        s1_hat[j] = [to_unsigned(x) for x in s1_ntt]

    # Phase 5: t[i] = INTT( sum_j( A_hat[i][j] * s1_hat[j] ) ) + s2[i]
    # HW sequence per row i:
    #   For j=0..4:
    #     LOAD_A(A_hat[i][j]), LOAD_B(s1_hat[j]) -> PMUL -> STORE_A(tmp)
    #     j==0 ? COPY(tmp -> acc) : ALU ADD(acc + tmp -> acc)
    #   LOAD_A(acc) -> INTT -> STORE_A(acc)
    #   ALU ADD(acc + s2[i] -> t[i])
    # Then Power2Round(t[i]) -> (t1[i], t0[i])
    t_poly = [None] * DIL_K
    t1 = [None] * DIL_K
    t0 = [None] * DIL_K

    for i in range(DIL_K):
        # Pointwise accumulate in NTT domain (signed)
        acc = None
        for j in range(DIL_L):
            # Both a_hat and s1_hat are unsigned [0, q-1]
            # Load as signed (but all values positive since < q)
            a_signed = list(a_hat[i][j])
            s_signed = list(s1_hat[j])

            # Pointwise multiply (simple element-wise, NOT basemul)
            prod = pointwise(a_signed, s_signed)
            prod_u = [to_unsigned(x) for x in prod]

            if j == 0:
                acc = list(prod_u)                                      # COPY
            else:
                acc = [(a + b) % DIL_Q for a, b in zip(acc, prod_u)]   # ADD

        # INTT: brings back to normal domain
        # INTT f-multiply compensates for R^-1 from pointwise
        # So no separate poly_tomont needed (unlike Kyber KeyGen)
        acc_signed = [x if x < DIL_Q // 2 else x - DIL_Q for x in acc]
        acc_intt = invntt_tomont(list(acc_signed))
        acc_u = [to_unsigned(x) for x in acc_intt]

        # Add s2[i]
        t_i = [(a + b) % DIL_Q for a, b in zip(acc_u, s2[i])]
        t_poly[i] = t_i

        # Power2Round(t[i], d=13) -> (t1[i], t0[i])
        t1_i = []
        t0_i = []
        for c in t_i:
            r1, r0 = power2round(c, DIL_D)
            t1_i.append(r1)
            t0_i.append(r0)
        t1[i] = t1_i
        t0[i] = t0_i

    return {
        'rho':       rho,
        'rho_prime': rho_prime,
        'K':         K,
        'a_hat':     a_hat,
        's1':        s1,
        's2':        s2,
        's1_hat':    s1_hat,
        't_poly':    t_poly,
        't1':        t1,
        't0':        t0,
    }


# =============================================================================
# File writers
# =============================================================================
def write_hex_poly(filepath, poly):
    """Write 256 coefficients as hex file (23-bit unsigned, 6 hex digits)."""
    with open(filepath, 'w') as f:
        for c in poly:
            f.write(f'{c:06x}\n')

def write_hex_words(filepath, data_bytes):
    """Write bytes as 32-bit LE words, hex format."""
    with open(filepath, 'w') as f:
        for i in range(0, len(data_bytes), 4):
            word = struct.unpack_from('<I', data_bytes, i)[0]
            f.write(f'{word:08x}\n')

def write_hex_t1(filepath, poly):
    """Write t1 coefficients (10-bit values) as hex."""
    with open(filepath, 'w') as f:
        for c in poly:
            f.write(f'{c:04x}\n')


# =============================================================================
# Main
# =============================================================================
def main():
    os.makedirs(VECDIR, exist_ok=True)

    # Test vector: all-zeros 32-byte seed
    seed = bytes(32)
    result = keygen(seed)

    # --- Write all vector files ---
    # Prefix all Dilithium files with 'dil_' to avoid collision with Kyber vectors
    write_hex_words(os.path.join(VECDIR, 'dil_seed.hex'), seed)
    write_hex_words(os.path.join(VECDIR, 'dil_expected_rho.hex'), result['rho'])
    write_hex_words(os.path.join(VECDIR, 'dil_expected_rho_prime.hex'), result['rho_prime'])
    write_hex_words(os.path.join(VECDIR, 'dil_expected_K.hex'), result['K'])

    # A_hat: individual polynomials (6 rows × 5 cols = 30 polys)
    for i in range(DIL_K):
        for j in range(DIL_L):
            write_hex_poly(os.path.join(VECDIR, f'dil_expected_a{i}{j}.hex'),
                           result['a_hat'][i][j])

    # s1: 5 polynomials
    for j in range(DIL_L):
        write_hex_poly(os.path.join(VECDIR, f'dil_expected_s1_{j}.hex'), result['s1'][j])

    # s2: 6 polynomials
    for i in range(DIL_K):
        write_hex_poly(os.path.join(VECDIR, f'dil_expected_s2_{i}.hex'), result['s2'][i])

    # s1_hat (NTT of s1): 5 polynomials
    for j in range(DIL_L):
        write_hex_poly(os.path.join(VECDIR, f'dil_expected_s1_hat_{j}.hex'),
                       result['s1_hat'][j])

    # t (before Power2Round): 6 polynomials
    for i in range(DIL_K):
        write_hex_poly(os.path.join(VECDIR, f'dil_expected_t_{i}.hex'),
                       result['t_poly'][i])

    # t1 (high bits): 6 polynomials — 10-bit values
    for i in range(DIL_K):
        write_hex_t1(os.path.join(VECDIR, f'dil_expected_t1_{i}.hex'), result['t1'][i])

    # t0 (low bits): 6 polynomials — 23-bit unsigned
    for i in range(DIL_K):
        write_hex_poly(os.path.join(VECDIR, f'dil_expected_t0_{i}.hex'), result['t0'][i])

    # --- Summary ---
    print("Dilithium-3 (ML-DSA-65) KeyGen golden model -- vectors generated")
    print(f"  Seed      : {seed.hex()}")
    print(f"  Rho       : {result['rho'].hex()}")
    print(f"  Rho'[0:16]: {result['rho_prime'][:16].hex()}")
    print(f"  K         : {result['K'].hex()}")

    for i in range(DIL_K):
        print(f"  t1[{i}][0:4] = {result['t1'][i][:4]}")

    # --- Sanity checks ---
    # All A_hat coefficients in [0, q-1]
    for i in range(DIL_K):
        for j in range(DIL_L):
            for c in result['a_hat'][i][j]:
                assert 0 <= c < DIL_Q, f"A_hat[{i}][{j}] coeff {c} out of range!"
    print("  All A_hat coefficients in [0, q-1] OK")

    # s1 coefficients in [-eta, eta] mod q
    for j in range(DIL_L):
        for idx, c in enumerate(result['s1'][j]):
            assert c <= DIL_ETA or c >= DIL_Q - DIL_ETA, \
                f"s1[{j}][{idx}] = {c} out of [-{DIL_ETA},{DIL_ETA}] mod q"
    print(f"  All s1 coefficients in [-{DIL_ETA},{DIL_ETA}] mod q OK")

    # s2 coefficients in [-eta, eta] mod q
    for i in range(DIL_K):
        for idx, c in enumerate(result['s2'][i]):
            assert c <= DIL_ETA or c >= DIL_Q - DIL_ETA, \
                f"s2[{i}][{idx}] = {c} out of [-{DIL_ETA},{DIL_ETA}] mod q"
    print(f"  All s2 coefficients in [-{DIL_ETA},{DIL_ETA}] mod q OK")

    # All t coefficients in [0, q-1]
    for i in range(DIL_K):
        for idx, c in enumerate(result['t_poly'][i]):
            assert 0 <= c < DIL_Q, f"t[{i}][{idx}] = {c} out of range!"
    print("  All t coefficients in [0, q-1] OK")

    # t1 coefficients are 10-bit (0..1023, since q ≈ 2^23 and d=13 → t1 = t >> 13)
    for i in range(DIL_K):
        for idx, c in enumerate(result['t1'][i]):
            assert 0 <= c < 1024, f"t1[{i}][{idx}] = {c} out of [0,1023]!"
    print("  All t1 coefficients in [0, 1023] OK")

    # t0 coefficients in [0, q-1] (centered around 0, stored unsigned)
    for i in range(DIL_K):
        for idx, c in enumerate(result['t0'][i]):
            assert 0 <= c < DIL_Q, f"t0[{i}][{idx}] = {c} out of range!"
    print("  All t0 coefficients in [0, q-1] OK")

    # Verify Power2Round consistency: t = t1 * 2^d + t0 (mod q)
    for i in range(DIL_K):
        for idx in range(DIL_N):
            t_val = result['t_poly'][i][idx]
            t1_val = result['t1'][i][idx]
            t0_val = result['t0'][i][idx]
            # t0 is stored unsigned; convert to signed centered
            t0_signed = t0_val if t0_val <= (1 << (DIL_D - 1)) else t0_val - DIL_Q
            reconstructed = (t1_val * (1 << DIL_D) + t0_signed) % DIL_Q
            assert reconstructed == t_val, \
                f"Power2Round mismatch at t[{i}][{idx}]: {t_val} != {t1_val}*2^{DIL_D} + {t0_signed}"
    print("  Power2Round consistency check PASS")

    # Count total vector files
    dil_files = [f for f in os.listdir(VECDIR) if f.startswith('dil_')]
    print(f"\n  Total Dilithium vector files: {len(dil_files)}")


if __name__ == '__main__':
    main()
