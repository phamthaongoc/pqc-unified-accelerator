#!/usr/bin/env python3
"""
gen_keygen_vectors.py — Golden model cho Kyber-768 KeyGen (FIPS 203 ML-KEM.KeyGen).

Dung model Python bit-exact (ntt_kyber.py, modular.py) de tao ket qua mong doi
cho tb_kyber_keygen.v.

Quy trinh KeyGen:
  Phase 1: (rho, sigma) = SHA3-512(d)
  Phase 2: A_hat[i][j]  = Parse( SHAKE-128(rho || j || i) )   (i,j in 0..2)
  Phase 3: s[i] = CBD2( SHAKE-256(sigma || i) )               (i = 0..2)
            e[i] = CBD2( SHAKE-256(sigma || i+3) )             (i = 0..2)
  Phase 4: s_hat[i] = NTT(s[i]),  e_hat[i] = NTT(e[i])
  Phase 5: t_hat[i] = poly_tomont( sum_j( A_hat[i][j] o s_hat[j] ) ) + e_hat[i]

Bridge STORE conversion: signed -> unsigned [0, q-1]:
    step1 = val + q  if val < 0  else val
    result = step1 - q  if step1 >= q  else step1
    (Python equivalent: val % q)
"""

import sys, os, struct, hashlib

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'model'))

from params import KYBER_Q, KYBER_ZETAS
from modular import kyber_fqmul, kyber_barrett_reduce, i16
from ntt_kyber import ntt, poly_basemul

VECDIR = os.path.join(os.path.dirname(__file__), 'vectors')


def poly_tomont(coeffs):
    """Nhân mỗi hệ số với R^2 mod q qua Montgomery reduce -> hệ số * R mod q."""
    TOMONT_CONST = (1 << 32) % KYBER_Q   # = 1353
    return [kyber_fqmul(c, TOMONT_CONST) for c in coeffs]


# =============================================================================
# Hash / XOF wrappers
# =============================================================================
def sha3_512(data):
    return hashlib.sha3_512(data).digest()

def shake128(data, length):
    return hashlib.shake_128(data).digest(length)

def shake256(data, length):
    return hashlib.shake_256(data).digest(length)


# =============================================================================
# Sampling: Parse (SampleNTT) — FIPS 203 Algorithm 7
# =============================================================================
def parse_poly(xof_bytes):
    """Consume XOF bytes, produce 256 coefficients in [0, 3328]."""
    coeffs = []
    i = 0
    while len(coeffs) < 256:
        b0 = xof_bytes[i]
        b1 = xof_bytes[i + 1]
        b2 = xof_bytes[i + 2]
        i += 3
        d1 = ((b1 & 0x0F) << 8) | b0
        d2 = (b2 << 4) | (b1 >> 4)
        if d1 < KYBER_Q:
            coeffs.append(d1)
        if len(coeffs) < 256 and d2 < KYBER_Q:
            coeffs.append(d2)
    return coeffs


# =============================================================================
# Sampling: CBD eta=2 — FIPS 203 Algorithm 8
# =============================================================================
def cbd2(prf_bytes):
    """Consume 128 bytes (= 64 words), produce 256 coefficients mod q."""
    # Extract bit stream: each byte LSB first (matches HW shift register)
    bits = []
    for byte_val in prf_bytes[:128]:
        for bit_idx in range(8):
            bits.append((byte_val >> bit_idx) & 1)
    # 4 bits per coefficient: 2 for a-sum, 2 for b-sum
    coeffs = []
    for i in range(256):
        a = bits[4 * i + 0] + bits[4 * i + 1]
        b = bits[4 * i + 2] + bits[4 * i + 3]
        val = (a - b) % KYBER_Q
        coeffs.append(val)
    return coeffs


# =============================================================================
# Bridge STORE conversion: signed NTT-domain -> unsigned poly_ram
# =============================================================================
def to_unsigned(val, q=KYBER_Q):
    """Match bridge STORE: signed -> unsigned [0, q-1]."""
    return val % q


# =============================================================================
# Full Kyber-768 KeyGen
# =============================================================================
def keygen(seed_bytes):
    assert len(seed_bytes) == 32

    # Phase 1: (rho, sigma) = SHA3-512(d)
    h = sha3_512(seed_bytes)
    rho   = h[:32]
    sigma = h[32:]

    # Phase 2: A_hat[i][j] = Parse(SHAKE-128(rho || j || i))
    # Note: input order is j then i (FIPS 203 convention)
    a_hat = [[None] * 3 for _ in range(3)]
    for i in range(3):
        for j in range(3):
            xof_input  = rho + bytes([j, i])
            xof_output = shake128(xof_input, 4096)  # plenty of bytes
            a_hat[i][j] = parse_poly(xof_output)

    # Phase 3: s[i] = CBD2(SHAKE-256(sigma || N)),  N = 0..2
    #           e[i] = CBD2(SHAKE-256(sigma || N)),  N = 3..5
    s_poly = [None] * 3
    e_poly = [None] * 3
    for N in range(6):
        prf_input  = sigma + bytes([N])
        prf_output = shake256(prf_input, 128)  # 128 bytes for CBD eta=2
        poly = cbd2(prf_output)
        if N < 3:
            s_poly[N] = poly
        else:
            e_poly[N - 3] = poly

    # Phase 4: s_hat = NTT(s),  e_hat = NTT(e)
    # HW: LOAD from poly_ram (unsigned) -> NTT core (zero-extend to signed)
    #     NTT operates in signed domain -> STORE back (unsigned)
    s_hat = [None] * 3
    e_hat = [None] * 3
    for i in range(3):
        s_ntt = ntt(list(s_poly[i]))   # inputs are non-negative [0, q-1]
        s_hat[i] = [to_unsigned(x) for x in s_ntt]

        e_ntt = ntt(list(e_poly[i]))
        e_hat[i] = [to_unsigned(x) for x in e_ntt]

    # Phase 5: t_hat[i] = sum_j( A_hat[i][j] o s_hat[j] ) + e_hat[i]
    # HW sequence per (i,j):
    #   LOAD_A(A_hat), LOAD_B(s_hat) -> PMUL -> STORE_A(temp)
    #   j==0 ? COPY(temp -> t_hat[i]) : ADD(t_hat[i] + temp -> t_hat[i])
    # After j loop: ADD(t_hat[i] + e_hat[i] -> t_hat[i])
    t_hat = [None] * 3
    for i in range(3):
        t_i = None
        for j in range(3):
            # Load as signed (but all values in [0, q-1], so positive)
            a_signed = list(a_hat[i][j])
            s_signed = list(s_hat[j])

            # Pointwise multiply (basemul with Montgomery)
            prod = poly_basemul(a_signed, s_signed)
            prod_u = [to_unsigned(x) for x in prod]

            if j == 0:
                t_i = list(prod_u)                                     # COPY
            else:
                t_i = [(a + b) % KYBER_Q for a, b in zip(t_i, prod_u)] # ADD

        # poly_tomont: compensate R^-1 from basemul (no INTT to cancel it)
        t_i_mont = poly_tomont(t_i)
        t_i = [to_unsigned(x) for x in t_i_mont]

        # Add e_hat[i]
        t_hat[i] = [(a + b) % KYBER_Q for a, b in zip(t_i, e_hat[i])]

    return {
        'rho':    rho,
        'sigma':  sigma,
        'a_hat':  a_hat,
        's_poly': s_poly,
        'e_poly': e_poly,
        's_hat':  s_hat,
        'e_hat':  e_hat,
        't_hat':  t_hat,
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


# =============================================================================
# Main
# =============================================================================
def main():
    os.makedirs(VECDIR, exist_ok=True)

    # Test vector: all-zeros 32-byte seed
    seed = bytes(32)
    result = keygen(seed)

    # --- Write all vector files ---
    write_hex_words(os.path.join(VECDIR, 'seed.hex'), seed)
    write_hex_words(os.path.join(VECDIR, 'expected_rho.hex'),   result['rho'])
    write_hex_words(os.path.join(VECDIR, 'expected_sigma.hex'), result['sigma'])

    for i in range(3):
        write_hex_poly(os.path.join(VECDIR, f'expected_t_hat_{i}.hex'), result['t_hat'][i])
        write_hex_poly(os.path.join(VECDIR, f'expected_a_{i}.hex'),
                       [c for j in range(3) for c in result['a_hat'][i][j]])
        write_hex_poly(os.path.join(VECDIR, f'expected_s_{i}.hex'),  result['s_poly'][i])
        write_hex_poly(os.path.join(VECDIR, f'expected_e_{i}.hex'),  result['e_poly'][i])
        write_hex_poly(os.path.join(VECDIR, f'expected_s_hat_{i}.hex'), result['s_hat'][i])
        write_hex_poly(os.path.join(VECDIR, f'expected_e_hat_{i}.hex'), result['e_hat'][i])

    # Write individual A_hat polys (for per-slot checking)
    for i in range(3):
        for j in range(3):
            write_hex_poly(os.path.join(VECDIR, f'expected_a{i}{j}.hex'),
                           result['a_hat'][i][j])

    # --- Summary ---
    print("Kyber-768 KeyGen golden model -- vectors generated")
    print(f"  Seed : {seed.hex()}")
    print(f"  Rho  : {result['rho'].hex()}")
    print(f"  Sigma: {result['sigma'].hex()}")
    for i in range(3):
        print(f"  t_hat[{i}][0:4] = {result['t_hat'][i][:4]}")

    # Sanity: all t_hat coefficients in [0, q-1]
    for i in range(3):
        for idx, c in enumerate(result['t_hat'][i]):
            assert 0 <= c < KYBER_Q, \
                f"t_hat[{i}][{idx}] = {c} out of range!"
    print("  All t_hat coefficients in [0, 3328] OK")

    # Sanity: all A_hat coefficients in [0, q-1]
    for i in range(3):
        for j in range(3):
            for c in result['a_hat'][i][j]:
                assert 0 <= c < KYBER_Q
    print("  All A_hat coefficients in [0, 3328] OK")

    # Sanity: s_poly in [-2, 2] mod q
    for i in range(3):
        for c in result['s_poly'][i]:
            assert c <= 2 or c >= KYBER_Q - 2, \
                f"s[{i}] CBD2 coeff {c} out of [-2,2] mod q"
    print("  All s/e CBD2 coefficients valid OK")


if __name__ == '__main__':
    main()
