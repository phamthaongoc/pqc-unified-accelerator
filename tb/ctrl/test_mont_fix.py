#!/usr/bin/env python3
"""Quick test to verify the correct Montgomery factor handling."""
import sys, os
sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'model'))

from params import KYBER_Q, KYBER_ZETAS, KYBER_F
from modular import kyber_fqmul, kyber_barrett_reduce, i16
from ntt_kyber import ntt, invntt, poly_basemul
from gen_keygen_vectors import keygen
from gen_encrypt_vectors import parse_poly, cbd2, msg_to_poly, poly_tomont

import hashlib

def to_unsigned(val, q=KYBER_Q):
    return val % q

def shake128(data, length):
    return hashlib.shake_128(data).digest(length)

def shake256(data, length):
    return hashlib.shake_256(data).digest(length)

def encrypt_fixed(rho, t_hat, r_seed, msg):
    """Encrypt with CORRECTED Montgomery handling: NO poly_tomont before INTT."""
    # Phase 1: A_hat
    a_hat = [[None]*3 for _ in range(3)]
    for i in range(3):
        for j in range(3):
            xof = shake128(rho + bytes([j, i]), 672)
            a_hat[i][j] = parse_poly(xof)

    # Phase 2: r, e1, e2
    r_poly = [None]*3
    e1_poly = [None]*3
    for N in range(7):
        prf_output = shake256(r_seed + bytes([N]), 128)
        poly = cbd2(prf_output)
        if N < 3:   r_poly[N] = poly
        elif N < 6: e1_poly[N-3] = poly
        else:       e2_poly = poly

    # Phase 3: r_hat = NTT(r)
    r_hat = [None]*3
    for i in range(3):
        r_ntt = ntt(list(r_poly[i]))
        r_hat[i] = [to_unsigned(x) for x in r_ntt]

    # Phase 4: u[i] = INTT(sum_j(A^T * r_hat)) + e1[i]
    # FIX: NO poly_tomont — R^-1 from basemul cancels with R from INTT's f=1441
    u_poly = [None]*3
    for i in range(3):
        u_hat_i = None
        for j in range(3):
            a_signed = list(a_hat[j][i])
            r_signed = list(r_hat[j])
            prod = poly_basemul(a_signed, r_signed)
            prod_u = [to_unsigned(x) for x in prod]
            if j == 0:
                u_hat_i = list(prod_u)
            else:
                u_hat_i = [(a+b) % KYBER_Q for a,b in zip(u_hat_i, prod_u)]

        # NO poly_tomont here! Direct INTT.
        u_intt = invntt(list(u_hat_i))
        u_reduced = [to_unsigned(x) for x in u_intt]
        u_poly[i] = [(a+b) % KYBER_Q for a,b in zip(u_reduced, e1_poly[i])]

    # Phase 5: v = INTT(sum_j(t_hat * r_hat)) + e2 + msg
    # FIX: NO poly_tomont
    v_hat = None
    for j in range(3):
        t_signed = list(t_hat[j])
        r_signed = list(r_hat[j])
        prod = poly_basemul(t_signed, r_signed)
        prod_u = [to_unsigned(x) for x in prod]
        if j == 0:
            v_hat = list(prod_u)
        else:
            v_hat = [(a+b) % KYBER_Q for a,b in zip(v_hat, prod_u)]

    # NO poly_tomont
    v_intt = invntt(list(v_hat))
    v_reduced = [to_unsigned(x) for x in v_intt]
    v_plus_e2 = [(a+b) % KYBER_Q for a,b in zip(v_reduced, e2_poly)]
    msg_poly = msg_to_poly(msg)
    v_poly = [(a+b) % KYBER_Q for a,b in zip(v_plus_e2, msg_poly)]

    return {'u_poly': u_poly, 'v_poly': v_poly}

def keygen_fixed(seed_bytes):
    """KeyGen with CORRECTED Montgomery handling: ADD poly_tomont after basemul_acc."""
    # Use the existing keygen but add poly_tomont
    kg = keygen(seed_bytes)
    # Recompute t_hat with poly_tomont
    a_hat = kg['a_hat']
    s_hat = kg['s_hat']
    e_hat = kg['e_hat']

    t_hat = [None]*3
    for i in range(3):
        t_i = None
        for j in range(3):
            a_signed = list(a_hat[i][j])
            s_signed = list(s_hat[j])
            prod = poly_basemul(a_signed, s_signed)
            prod_u = [to_unsigned(x) for x in prod]
            if j == 0:
                t_i = list(prod_u)
            else:
                t_i = [(a+b) % KYBER_Q for a,b in zip(t_i, prod_u)]

        # FIX: ADD poly_tomont here (compensate R^-1 from basemul, since no INTT)
        t_i_tomont = poly_tomont(t_i)
        t_i_unsigned = [to_unsigned(x) for x in t_i_tomont]
        t_hat[i] = [(a+b) % KYBER_Q for a,b in zip(t_i_unsigned, e_hat[i])]

    kg['t_hat'] = t_hat
    return kg

def decrypt_ref(s_hat, u_poly, v_poly):
    """Decrypt (unchanged — was already correct)."""
    # NTT(u)
    u_hat = [None]*3
    for i in range(3):
        u_ntt = ntt(list(u_poly[i]))
        u_hat[i] = [to_unsigned(x) for x in u_ntt]

    # basemul_acc(s_hat, u_hat)
    w_hat = None
    for j in range(3):
        s_signed = list(s_hat[j])
        u_signed = list(u_hat[j])
        prod = poly_basemul(s_signed, u_signed)
        prod_u = [to_unsigned(x) for x in prod]
        if j == 0:
            w_hat = list(prod_u)
        else:
            w_hat = [(a+b) % KYBER_Q for a,b in zip(w_hat, prod_u)]

    # INTT (no tomont — correct)
    w_intt = invntt(list(w_hat))
    w_reduced = [to_unsigned(x) for x in w_intt]

    # m_poly = v - w
    m_poly = [(v - w) % KYBER_Q for v, w in zip(v_poly, w_reduced)]

    # Compress_1
    m_bits = []
    for c in m_poly:
        t = ((c << 1) + KYBER_Q // 2) // KYBER_Q
        m_bits.append(t & 1)

    m_bytes = bytearray(32)
    for i in range(256):
        m_bytes[i // 8] |= m_bits[i] << (i % 8)

    return bytes(m_bytes)

# --- Test ---
print("=" * 60)
print("Test 1: ORIGINAL (buggy) golden models")
kg_orig = keygen(bytes(32))
from gen_encrypt_vectors import encrypt
enc_orig = encrypt(kg_orig['rho'], kg_orig['t_hat'], bytes(range(32)), bytes([0xAA]*32))
dec_orig = decrypt_ref(kg_orig['s_hat'], enc_orig['u_poly'], enc_orig['v_poly'])
print(f"  Original msg: {'aa'*32}")
print(f"  Recovered:    {dec_orig.hex()}")
print(f"  Match: {dec_orig == bytes([0xAA]*32)}")

print()
print("Test 2: FIXED golden models (keygen+tomont, encrypt-tomont)")
kg_fixed = keygen_fixed(bytes(32))
enc_fixed = encrypt_fixed(kg_fixed['rho'], kg_fixed['t_hat'], bytes(range(32)), bytes([0xAA]*32))
dec_fixed = decrypt_ref(kg_fixed['s_hat'], enc_fixed['u_poly'], enc_fixed['v_poly'])
print(f"  Original msg: {'aa'*32}")
print(f"  Recovered:    {dec_fixed.hex()}")
print(f"  Match: {dec_fixed == bytes([0xAA]*32)}")

print()
print("Test 3: Multiple messages with FIXED models")
import random
rng = random.Random(42)
all_pass = True
for t in range(10):
    seed = bytes(rng.getrandbits(8) for _ in range(32))
    kg = keygen_fixed(seed)
    r_seed = bytes(rng.getrandbits(8) for _ in range(32))
    msg = bytes(rng.getrandbits(8) for _ in range(32))
    enc = encrypt_fixed(kg['rho'], kg['t_hat'], r_seed, msg)
    dec = decrypt_ref(kg['s_hat'], enc['u_poly'], enc['v_poly'])
    ok = (dec == msg)
    if not ok:
        print(f"  Test {t}: FAIL")
        all_pass = False
if all_pass:
    print(f"  All 10 random tests: PASS")
else:
    print(f"  SOME TESTS FAILED")

print("=" * 60)
