#!/usr/bin/env python3
"""
gen_encrypt_vectors.py — Golden model cho Kyber-768 K-PKE.Encrypt (FIPS 203 Alg 14).

Quy trinh Encrypt:
  Input: ek = (t_hat[0..2], rho),  m (32 byte),  r_seed (32 byte)
  Phase 1: A_hat[i][j] = Parse( SHAKE-128(rho || j || i) )
  Phase 2: r[i]  = CBD2( SHAKE-256(r_seed || N) ),  N = 0..2
           e1[i] = CBD2( SHAKE-256(r_seed || N) ),  N = 3..5
           e2    = CBD2( SHAKE-256(r_seed || N) ),  N = 6
  Phase 3: r_hat[i] = NTT(r[i])
  Phase 4: u[i] = INTT(sum_j(A_hat[j][i] * r_hat[j])) + e1[i]
  Phase 5: v    = INTT(sum_j(t_hat[j] * r_hat[j])) + e2 + msg_poly

  Pipeline matches HW: basemul -> Barrett reduce -> accumulate -> INTT -> Barrett reduce -> ALU ADD

  msg_poly[i] = 1665 if bit i of m is 1, else 0
"""

import sys, os, struct, hashlib

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'model'))

from params import KYBER_Q, KYBER_ZETAS, KYBER_F
from modular import kyber_fqmul, kyber_barrett_reduce, i16
from ntt_kyber import ntt, invntt, poly_basemul

VECDIR = os.path.join(os.path.dirname(__file__), 'vectors')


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
    """Consume 128 bytes, produce 256 coefficients mod q."""
    bits = []
    for byte_val in prf_bytes[:128]:
        for bit_idx in range(8):
            bits.append((byte_val >> bit_idx) & 1)
    coeffs = []
    for i in range(256):
        a = bits[4 * i + 0] + bits[4 * i + 1]
        b = bits[4 * i + 2] + bits[4 * i + 3]
        val = (a - b) % KYBER_Q
        coeffs.append(val)
    return coeffs


# =============================================================================
# Utility
# =============================================================================
def to_unsigned(val, q=KYBER_Q):
    """Match bridge STORE: signed -> unsigned [0, q-1]."""
    return val % q


def poly_tomont(coeffs):
    """poly_tomont: fqmul(coeff, 2^32 mod q) for each coeff.
    Adjusts Montgomery factor before INTT."""
    TOMONT_CONST = (1 << 32) % KYBER_Q   # = 1353
    return [kyber_fqmul(c, TOMONT_CONST) for c in coeffs]


def msg_to_poly(msg_bytes):
    """ByteDecode_1 + Decompress_1: each bit -> 0 or 1665."""
    assert len(msg_bytes) == 32
    poly = []
    for byte_val in msg_bytes:
        for bit_idx in range(8):
            bit = (byte_val >> bit_idx) & 1
            poly.append(bit * ((KYBER_Q + 1) // 2))  # 0 or 1665
    assert len(poly) == 256
    return poly


# =============================================================================
# Full Kyber-768 Encrypt
# =============================================================================
def encrypt(rho, t_hat, r_seed, msg):
    """
    K-PKE.Encrypt matching the HW pipeline.

    Args:
        rho:    32 bytes (from KeyGen ek)
        t_hat:  list of 3 polys, each 256 coeffs in [0, q-1] (from KeyGen)
        r_seed: 32 bytes (randomness)
        msg:    32 bytes (message)

    Returns dict with all intermediate + final values.
    """

    # Phase 1: A_hat[i][j] = Parse(SHAKE-128(rho || j || i))
    a_hat = [[None] * 3 for _ in range(3)]
    for i in range(3):
        for j in range(3):
            xof_input  = rho + bytes([j, i])
            xof_output = shake128(xof_input, 4096)
            a_hat[i][j] = parse_poly(xof_output)

    # Phase 2: r, e1, e2 from PRF (SHAKE-256)
    r_poly  = [None] * 3
    e1_poly = [None] * 3
    for N in range(7):
        prf_input  = r_seed + bytes([N])
        prf_output = shake256(prf_input, 128)
        poly = cbd2(prf_output)
        if N < 3:
            r_poly[N] = poly
        elif N < 6:
            e1_poly[N - 3] = poly
        else:
            e2_poly = poly

    # Phase 3: r_hat = NTT(r)
    # HW: LOAD r[i] -> NTT -> STORE (Barrett reduce)
    r_hat = [None] * 3
    for i in range(3):
        r_ntt = ntt(list(r_poly[i]))
        r_hat[i] = [to_unsigned(x) for x in r_ntt]

    # Phase 4: u[i] = INTT(sum_j(A_hat[j][i] * r_hat[j])) + e1[i]
    # Note: A^T access — A_hat[j][i] not A_hat[i][j]
    u_poly = [None] * 3
    for i in range(3):
        # Step 4a: basemul accumulation (same as KeyGen t_hat computation)
        u_hat_i = None
        for j in range(3):
            # A^T: use A_hat[j][i] (column-major access)
            a_signed = list(a_hat[j][i])
            r_signed = list(r_hat[j])

            prod = poly_basemul(a_signed, r_signed)
            prod_u = [to_unsigned(x) for x in prod]

            if j == 0:
                u_hat_i = list(prod_u)
            else:
                u_hat_i = [(a + b) % KYBER_Q for a, b in zip(u_hat_i, prod_u)]

        # Step 4b: INTT — R^-1 from basemul cancels with R from INTT f=1441
        # NO poly_tomont needed (unlike KeyGen which has no INTT)
        u_intt = invntt(list(u_hat_i))

        # Step 4d: Barrett reduce (bridge STORE)
        u_reduced = [to_unsigned(x) for x in u_intt]

        # Step 4e: ALU ADD u + e1
        u_poly[i] = [(a + b) % KYBER_Q for a, b in zip(u_reduced, e1_poly[i])]

    # Phase 5: v = INTT(sum_j(t_hat[j] * r_hat[j])) + e2 + msg_poly
    v_hat = None
    for j in range(3):
        t_signed = list(t_hat[j])
        r_signed = list(r_hat[j])

        prod = poly_basemul(t_signed, r_signed)
        prod_u = [to_unsigned(x) for x in prod]

        if j == 0:
            v_hat = list(prod_u)
        else:
            v_hat = [(a + b) % KYBER_Q for a, b in zip(v_hat, prod_u)]

    # INTT + Barrett reduce — NO poly_tomont (R^-1 from basemul cancels with R from INTT)
    v_intt = invntt(list(v_hat))
    v_reduced = [to_unsigned(x) for x in v_intt]

    # Add e2
    v_plus_e2 = [(a + b) % KYBER_Q for a, b in zip(v_reduced, e2_poly)]

    # Add msg_poly
    msg_poly = msg_to_poly(msg)
    v_poly = [(a + b) % KYBER_Q for a, b in zip(v_plus_e2, msg_poly)]

    return {
        'a_hat':   a_hat,
        'r_poly':  r_poly,
        'e1_poly': e1_poly,
        'e2_poly': e2_poly,
        'r_hat':   r_hat,
        'msg_poly': msg_poly,
        'u_poly':  u_poly,
        'v_poly':  v_poly,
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
# Main — Generate test vectors using same KeyGen seed for t_hat/rho
# =============================================================================
def main():
    os.makedirs(VECDIR, exist_ok=True)

    # --- KeyGen (same seed as gen_keygen_vectors.py) to get t_hat and rho ---
    sys.path.insert(0, os.path.dirname(__file__))
    from gen_keygen_vectors import keygen
    kg_seed = bytes(32)   # all-zeros seed
    kg = keygen(kg_seed)
    rho   = kg['rho']
    t_hat = kg['t_hat']

    # --- Encrypt inputs ---
    r_seed = bytes(range(32))             # randomness: 0x00,0x01,...,0x1f
    msg    = bytes([0xAA] * 32)           # message: repeating 0xAA (10101010 bit pattern)

    print("=== Kyber-768 K-PKE.Encrypt golden model ===")
    print(f"  rho (from KeyGen) : {rho.hex()[:32]}...")
    print(f"  r_seed            : {r_seed.hex()[:32]}...")
    print(f"  msg               : {msg.hex()[:16]}...")

    result = encrypt(rho, t_hat, r_seed, msg)

    # --- Write vector files ---
    # Inputs
    write_hex_words(os.path.join(VECDIR, 'enc_rho.hex'), rho)
    write_hex_words(os.path.join(VECDIR, 'enc_rseed.hex'), r_seed)

    # t_hat (pre-loaded into poly_ram by testbench)
    for i in range(3):
        write_hex_poly(os.path.join(VECDIR, f'enc_t_hat_{i}.hex'), t_hat[i])

    # msg_poly (pre-loaded into poly_ram by testbench)
    write_hex_poly(os.path.join(VECDIR, 'enc_msg_poly.hex'), result['msg_poly'])

    # Intermediate: r_hat (for debugging)
    for i in range(3):
        write_hex_poly(os.path.join(VECDIR, f'enc_r_hat_{i}.hex'), result['r_hat'][i])

    # Intermediate: e1, e2 (for debugging)
    for i in range(3):
        write_hex_poly(os.path.join(VECDIR, f'enc_e1_{i}.hex'), result['e1_poly'][i])
    write_hex_poly(os.path.join(VECDIR, 'enc_e2.hex'), result['e2_poly'])

    # Expected outputs
    for i in range(3):
        write_hex_poly(os.path.join(VECDIR, f'enc_expected_u_{i}.hex'), result['u_poly'][i])
    write_hex_poly(os.path.join(VECDIR, 'enc_expected_v.hex'), result['v_poly'])

    # --- Summary ---
    for i in range(3):
        print(f"  u[{i}][0:4] = {result['u_poly'][i][:4]}")
    print(f"  v[0:4]    = {result['v_poly'][:4]}")

    # Sanity checks
    for i in range(3):
        for idx, c in enumerate(result['u_poly'][i]):
            assert 0 <= c < KYBER_Q, f"u[{i}][{idx}] = {c} out of range!"
    for idx, c in enumerate(result['v_poly']):
        assert 0 <= c < KYBER_Q, f"v[{idx}] = {c} out of range!"
    print("  All u/v coefficients in [0, 3328] OK")

    # msg_poly check
    for c in result['msg_poly']:
        assert c == 0 or c == 1665, f"msg_poly coeff {c} invalid!"
    print("  msg_poly: all 0 or 1665 OK")

    print(f"\n  Wrote {4+3+1+3+1+3+3+1} vector files to {VECDIR}/")


if __name__ == '__main__':
    main()
