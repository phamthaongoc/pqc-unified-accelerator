#!/usr/bin/env python3
"""
gen_decrypt_vectors.py — Golden model cho Kyber-768 K-PKE.Decrypt (FIPS 203 Alg 15).

Quy trinh Decrypt:
  Input: dk = s_hat[0..2],  ciphertext = (u[0..2], v)
  Phase 1: u_hat[i] = NTT(u[i])               for i = 0..2
  Phase 2: w = INTT(sum_j(s_hat[j] * u_hat[j]))
  Phase 3: m_poly = v - w                      (mod q)
  Phase 4: m = Compress(m_poly, d=1) -> 32 bytes

  Pipeline matches HW:
    LOAD u[i] -> NTT -> STORE (Barrett) -> LOAD u_hat + LOAD s_hat -> PMUL -> STORE -> ALU ACC
    -> LOAD acc -> INTT -> STORE (Barrett)
    -> ALU SUB (v - w) -> Compress d=1 -> message bytes

  Montgomery factor analysis:
    basemul introduces R^-1; invntt includes final fqmul(f=1441=R^2*128^-1)
    which introduces R. So R^-1 * R = 1, factors cancel — NO poly_tomont needed.

Reuses keygen (s_hat) and encrypt (u, v) from the same test vectors.
"""

import sys, os, struct

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'model'))
sys.path.insert(0, os.path.dirname(__file__))

from params import KYBER_Q
from ntt_kyber import ntt, invntt, poly_basemul
from gen_keygen_vectors import keygen
from gen_encrypt_vectors import encrypt, msg_to_poly

VECDIR = os.path.join(os.path.dirname(__file__), 'vectors')


# =============================================================================
# Utility
# =============================================================================
def to_unsigned(val, q=KYBER_Q):
    """Match bridge STORE: signed -> unsigned [0, q-1]."""
    return val % q


def compress_1(poly):
    """Compress(x, 1) = round(2*x / q) mod 2.
    FIPS 203: Compress_d(x) = round(2^d * x / q) mod 2^d.
    For d=1: round(2*x/q) mod 2.

    Equivalent to: (((x << 1) + q//2) // q) & 1
    """
    result = []
    for x in poly:
        # Standard formula: round(2*x/q) mod 2
        bit = ((x * 2 + KYBER_Q // 2) // KYBER_Q) & 1
        result.append(bit)
    return result


def bits_to_bytes(bits):
    """Pack 256 bits (LSB first per byte) into 32 bytes."""
    assert len(bits) == 256
    out = bytearray(32)
    for i in range(256):
        if bits[i]:
            out[i // 8] |= (1 << (i % 8))
    return bytes(out)


# =============================================================================
# Full Kyber-768 Decrypt
# =============================================================================
def decrypt(s_hat, u_poly, v_poly):
    """
    K-PKE.Decrypt matching the HW pipeline.

    Args:
        s_hat:  list of 3 polys, each 256 coeffs in [0, q-1] (from KeyGen dk)
        u_poly: list of 3 polys, each 256 coeffs in [0, q-1] (from ciphertext)
        v_poly: 256 coeffs in [0, q-1] (from ciphertext)

    Returns dict with intermediates + recovered message.
    """

    # Phase 1: u_hat[i] = NTT(u[i])
    # HW: LOAD u[i] from poly_ram -> NTT -> STORE (Barrett reduce)
    u_hat = [None] * 3
    for i in range(3):
        u_ntt = ntt(list(u_poly[i]))
        u_hat[i] = [to_unsigned(x) for x in u_ntt]

    # Phase 2: w = INTT(sum_j(s_hat[j] * u_hat[j]))
    # HW: for j=0..2: LOAD s_hat[j] + LOAD u_hat[j] -> PMUL -> STORE -> ALU ACC
    # Montgomery: basemul's R^-1 cancels with invntt's R — NO tomont needed
    w_hat = None
    for j in range(3):
        s_signed = list(s_hat[j])
        u_signed = list(u_hat[j])

        prod = poly_basemul(s_signed, u_signed)
        prod_u = [to_unsigned(x) for x in prod]

        if j == 0:
            w_hat = list(prod_u)
        else:
            w_hat = [(a + b) % KYBER_Q for a, b in zip(w_hat, prod_u)]

    # INTT + Barrett reduce (no tomont — R^-1 from basemul * R from invntt = 1)
    w_intt = invntt(list(w_hat))
    w_reduced = [to_unsigned(x) for x in w_intt]

    # Phase 3: m_poly = v - w  (mod q)
    # HW: ALU SUB (v, w -> m_poly)
    m_poly = [(v - w) % KYBER_Q for v, w in zip(v_poly, w_reduced)]

    # Phase 4: Compress(m_poly, d=1) -> message bits -> bytes
    m_bits = compress_1(m_poly)
    m_bytes = bits_to_bytes(m_bits)

    return {
        'u_hat':     u_hat,
        'w_hat':     w_hat,
        'w_reduced': w_reduced,
        'm_poly':    m_poly,
        'm_bits':    m_bits,
        'm_bytes':   m_bytes,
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
# Main — Generate Decrypt test vectors
# =============================================================================
def main():
    os.makedirs(VECDIR, exist_ok=True)

    # --- KeyGen (same seed) to get s_hat ---
    kg_seed = bytes(32)   # all-zeros seed
    kg = keygen(kg_seed)
    s_hat = kg['s_hat']
    rho   = kg['rho']
    t_hat = kg['t_hat']

    # --- Encrypt (same params) to get ciphertext (u, v) ---
    r_seed = bytes(range(32))
    msg    = bytes([0xAA] * 32)
    enc = encrypt(rho, t_hat, r_seed, msg)
    u_poly = enc['u_poly']
    v_poly = enc['v_poly']

    print("=== Kyber-768 K-PKE.Decrypt golden model ===")
    print(f"  Original msg: {msg.hex()}")

    # --- Decrypt ---
    result = decrypt(s_hat, u_poly, v_poly)

    print(f"  Recovered msg: {result['m_bytes'].hex()}")
    print(f"  Match: {result['m_bytes'] == msg}")

    # --- Verification ---
    assert result['m_bytes'] == msg, \
        f"Decrypt FAILED! Got {result['m_bytes'].hex()}, expected {msg.hex()}"
    print("  Decrypt round-trip verification: PASS")

    # --- Write vector files ---
    # Inputs: s_hat (pre-loaded into poly_ram)
    for i in range(3):
        write_hex_poly(os.path.join(VECDIR, f'dec_s_hat_{i}.hex'), s_hat[i])

    # Inputs: u (pre-loaded into poly_ram)
    for i in range(3):
        write_hex_poly(os.path.join(VECDIR, f'dec_u_{i}.hex'), u_poly[i])

    # Input: v (pre-loaded into poly_ram)
    write_hex_poly(os.path.join(VECDIR, 'dec_v.hex'), v_poly)

    # Intermediate: w_reduced (for debugging)
    write_hex_poly(os.path.join(VECDIR, 'dec_w.hex'), result['w_reduced'])

    # Intermediate: m_poly = v - w (for debugging)
    write_hex_poly(os.path.join(VECDIR, 'dec_m_poly.hex'), result['m_poly'])

    # Expected output: recovered message as 32-bit words
    write_hex_words(os.path.join(VECDIR, 'dec_expected_msg.hex'), result['m_bytes'])

    # --- Summary ---
    print(f"  w[0:4]      = {result['w_reduced'][:4]}")
    print(f"  m_poly[0:4] = {result['m_poly'][:4]}")
    print(f"  m_bits[0:8] = {result['m_bits'][:8]}")

    # Sanity checks
    for idx, c in enumerate(result['w_reduced']):
        assert 0 <= c < KYBER_Q, f"w[{idx}] = {c} out of range!"
    for idx, c in enumerate(result['m_poly']):
        assert 0 <= c < KYBER_Q, f"m_poly[{idx}] = {c} out of range!"
    print("  All intermediate coefficients in [0, 3328] OK")

    nfiles = 3 + 3 + 1 + 1 + 1 + 1  # s_hat + u + v + w + m_poly + msg
    print(f"\n  Wrote {nfiles} vector files to {VECDIR}/")


if __name__ == '__main__':
    main()
