#!/usr/bin/env python3
"""Generate golden test vectors for Kyber Compress/Decompress and Dilithium Codec."""

import os, random, struct

KYBER_Q  = 3329
DIL_Q    = 8380417

OUT_DIR  = os.path.join(os.path.dirname(__file__), '..', 'tb', 'codec', 'vectors')
os.makedirs(OUT_DIR, exist_ok=True)

random.seed(0xC0DEC)

# ============================================================================
# Kyber Compress / Decompress
# ============================================================================

def kyber_compress(x, d):
    """Compress_q(x, d) = round(x * 2^d / q) mod 2^d"""
    return ((x << d) + KYBER_Q // 2) * 1 // KYBER_Q & ((1 << d) - 1)

def kyber_compress_barrett(x, d):
    """Match the RTL Barrett method exactly."""
    shifted  = (x << d) + 1664          # +q//2
    product  = shifted * 20159
    result   = (product >> 26) & ((1 << d) - 1)
    return result

def kyber_decompress(y, d):
    """Decompress_q(y, d) = round(q * y / 2^d)"""
    return (KYBER_Q * y + (1 << (d - 1))) >> d

def gen_kyber_compress_vectors():
    """Generate vectors for each supported d value, compress and decompress."""
    d_vals = [1, 4, 5, 10, 11]
    for d in d_vals:
        # 256 random coefficients in [0, q-1]
        coeffs = [random.randint(0, KYBER_Q - 1) for _ in range(256)]

        # Compress
        compressed = [kyber_compress_barrett(c, d) for c in coeffs]
        fname_in  = os.path.join(OUT_DIR, f'kyber_comp_d{d}_din.hex')
        fname_out = os.path.join(OUT_DIR, f'kyber_comp_d{d}_exp.hex')
        with open(fname_in, 'w') as f:
            for c in coeffs:
                f.write(f'{c:03x}\n')
        with open(fname_out, 'w') as f:
            for c in compressed:
                f.write(f'{c:03x}\n')

        # Decompress: input is a d-bit value, output is 12-bit
        decomp_in  = [random.randint(0, (1 << d) - 1) for _ in range(256)]
        decomp_out = [kyber_decompress(y, d) for y in decomp_in]
        fname_in  = os.path.join(OUT_DIR, f'kyber_decomp_d{d}_din.hex')
        fname_out = os.path.join(OUT_DIR, f'kyber_decomp_d{d}_exp.hex')
        with open(fname_in, 'w') as f:
            for c in decomp_in:
                f.write(f'{c:03x}\n')
        with open(fname_out, 'w') as f:
            for c in decomp_out:
                f.write(f'{c:03x}\n')

    print(f'Kyber compress/decompress: {len(d_vals)} d-values x 2 directions = {len(d_vals)*2} vector sets')

# ============================================================================
# Dilithium Codec
# ============================================================================

def dil_t0_encode(r):
    """Power2Round low part encoding: 4096 + t1*8192 - r"""
    t1 = (r + 4095) >> 13
    return (4096 + (t1 << 13) - r) & 0x1FFF  # 13-bit

def dil_t0_decode(y):
    """t0 decode: centering around 4096"""
    if y > 4096:
        return DIL_Q - y + 4096
    else:
        return 4096 - y

def dil_t1_encode(r):
    """Power2Round high part: (r + 4095) >> 13"""
    return (r + 4095) >> 13

def dil_t1_decode(y):
    """t1 decode: y << 13"""
    return y << 13

def dil_self_inverse(x, center):
    """Self-inverse centering: maps signed repr to unsigned and back."""
    if x > center:
        return (center + DIL_Q - x) & 0x7FFFFF  # 23-bit mask
    else:
        return (center - x) & 0x7FFFFF

def dil_identity(x):
    return x

# Mode definitions: (name, enc_mode, bits, encode_fn, decode_fn, gen_encode_input, gen_decode_input)
def gen_dil_encode_input_full():
    return random.randint(0, DIL_Q - 1)

def gen_dil_t1_decode_input():
    return random.randint(0, 1023)   # 10-bit

def gen_dil_t0_decode_input():
    return random.randint(0, 8191)   # 13-bit

def gen_dil_s_e2_input():
    # For encode: coefficient in [0, q-1] with |coeff| <= 2 (centered)
    # Actually any coeff mod q; the centering handles it
    # But for meaningful test: values near 0 or near q
    vals = list(range(0, 3)) + list(range(DIL_Q - 2, DIL_Q))
    return random.choice(vals)

def gen_dil_s_e4_input():
    vals = list(range(0, 5)) + list(range(DIL_Q - 4, DIL_Q))
    return random.choice(vals)

def gen_dil_z_18_input():
    # gamma1 = 2^17 = 131072; valid range [-gamma1+1, gamma1]
    vals = list(range(0, 20)) + list(range(DIL_Q - 19, DIL_Q)) + [131072, 131071]
    return random.choice(vals)

def gen_dil_z_20_input():
    # gamma1 = 2^19 = 524288
    vals = list(range(0, 20)) + list(range(DIL_Q - 19, DIL_Q)) + [524288, 524287]
    return random.choice(vals)

def gen_dil_w1_input():
    return random.randint(0, 63)  # 6-bit max

def gen_dil_codec_vectors():
    modes = [
        # (name, enc_mode, encode_fn, decode_fn, gen_enc_input, gen_dec_input)
        ('t0',   0, dil_t0_encode, dil_t0_decode,
         gen_dil_encode_input_full, gen_dil_t0_decode_input),
        ('t1',   1, dil_t1_encode, dil_t1_decode,
         gen_dil_encode_input_full, gen_dil_t1_decode_input),
        ('s_e2', 2,
         lambda x: dil_self_inverse(x, 2), lambda x: dil_self_inverse(x, 2),
         gen_dil_s_e2_input, gen_dil_s_e2_input),
        ('s_e4', 3,
         lambda x: dil_self_inverse(x, 4), lambda x: dil_self_inverse(x, 4),
         gen_dil_s_e4_input, gen_dil_s_e4_input),
        ('w1_6', 4, dil_identity, dil_identity,
         gen_dil_w1_input, gen_dil_w1_input),
        ('w1_4', 5, dil_identity, dil_identity,
         lambda: random.randint(0, 15), lambda: random.randint(0, 15)),
        ('z_18', 6,
         lambda x: dil_self_inverse(x, 131072), lambda x: dil_self_inverse(x, 131072),
         gen_dil_z_18_input, gen_dil_z_18_input),
        ('z_20', 7,
         lambda x: dil_self_inverse(x, 524288), lambda x: dil_self_inverse(x, 524288),
         gen_dil_z_20_input, gen_dil_z_20_input),
    ]

    count = 0
    for name, mode, enc_fn, dec_fn, gen_enc, gen_dec in modes:
        # --- encode direction ---
        enc_in  = [gen_enc() for _ in range(256)]
        enc_out = [enc_fn(x) for x in enc_in]

        fname_in  = os.path.join(OUT_DIR, f'dil_{name}_enc_din.hex')
        fname_out = os.path.join(OUT_DIR, f'dil_{name}_enc_exp.hex')
        with open(fname_in, 'w') as f:
            for v in enc_in:
                f.write(f'{v:06x}\n')
        with open(fname_out, 'w') as f:
            for v in enc_out:
                f.write(f'{v:06x}\n')
        count += 1

        # --- decode direction ---
        dec_in  = [gen_dec() for _ in range(256)]
        dec_out = [dec_fn(x) for x in dec_in]

        fname_in  = os.path.join(OUT_DIR, f'dil_{name}_dec_din.hex')
        fname_out = os.path.join(OUT_DIR, f'dil_{name}_dec_exp.hex')
        with open(fname_in, 'w') as f:
            for v in dec_in:
                f.write(f'{v:06x}\n')
        with open(fname_out, 'w') as f:
            for v in dec_out:
                f.write(f'{v:06x}\n')
        count += 1

    print(f'Dilithium codec: {len(modes)} modes x 2 directions = {count} vector sets')

# ============================================================================
if __name__ == '__main__':
    gen_kyber_compress_vectors()
    gen_dil_codec_vectors()
    print(f'All vectors written to {os.path.abspath(OUT_DIR)}')
