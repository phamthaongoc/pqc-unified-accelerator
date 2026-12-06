#!/usr/bin/env python3
"""
gen_sample_vectors.py — Golden model for sampling test vectors
Generates hex files consumed by Verilog testbenches for:
  1. CBD sampler (Kyber, eta=2 and eta=3)
  2. Rejection uniform sampler (Dilithium, matrix A)
  3. Rejection bounded sampler (Dilithium, secret s, eta=2 and eta=4)

Each test produces:
  - <name>_input.hex  : 32-bit SHAKE words (little-endian), one per line
  - <name>_output.hex : expected coefficients, one per line
"""

import hashlib
import os
import struct

Q_DILITHIUM = 8380417
Q_KYBER     = 3329
N           = 256

OUT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)),
                       '..', 'tb', 'sample', 'vectors')


def shake_stream(seed: bytes, is_shake128: bool = False):
    """Yield 32-bit little-endian words from SHAKE squeeze."""
    if is_shake128:
        h = hashlib.shake_128(seed)
    else:
        h = hashlib.shake_256(seed)
    # Generate plenty of bytes (worst case rejection uniform ~5x)
    raw = h.digest(8192)
    for i in range(0, len(raw), 4):
        yield struct.unpack('<I', raw[i:i+4])[0]


def popcount(x, nbits):
    """Count set bits in the lowest nbits of x."""
    return bin(x & ((1 << nbits) - 1)).count('1')


# ============================================================================
# CBD sampler golden model
# ============================================================================
def cbd_golden(seed: bytes, eta: int):
    """
    CBD(eta) sampler: consumes SHAKE-256 output bit-by-bit.
    Returns (words_consumed: list[int], coefficients: list[int])
    """
    bits_per_coeff = 2 * eta
    words = list(shake_stream(seed, is_shake128=False))

    # Collect bits
    all_bits = []
    words_used = []
    for w in words:
        words_used.append(w)
        for bit in range(32):
            all_bits.append((w >> bit) & 1)
        if len(all_bits) >= N * bits_per_coeff:
            break

    coeffs = []
    for i in range(N):
        chunk = 0
        for b in range(bits_per_coeff):
            chunk |= all_bits[i * bits_per_coeff + b] << b

        a_sum = popcount(chunk, eta)
        b_sum = popcount(chunk >> eta, eta)
        val = a_sum - b_sum

        # Map to [0, Q_KYBER - 1]
        if val < 0:
            val = Q_KYBER + val
        coeffs.append(val)

    return words_used, coeffs


# ============================================================================
# Rejection uniform golden model (Dilithium matrix A)
# ============================================================================
def rej_uniform_golden(seed: bytes):
    """
    RejNTTPoly / CoeffFromThreeBytes: consumes SHAKE-128 output.
    Extract 3-byte candidates, clear bit 23, accept if < Q.
    Returns (words_consumed, coefficients)
    """
    words = list(shake_stream(seed, is_shake128=True))

    # Build byte stream from 32-bit words
    byte_stream = []
    for w in words:
        byte_stream.extend([
            (w >>  0) & 0xFF,
            (w >>  8) & 0xFF,
            (w >> 16) & 0xFF,
            (w >> 24) & 0xFF,
        ])

    coeffs = []
    byte_idx = 0
    while len(coeffs) < N and byte_idx + 2 < len(byte_stream):
        b0 = byte_stream[byte_idx]
        b1 = byte_stream[byte_idx + 1]
        b2 = byte_stream[byte_idx + 2]
        byte_idx += 3

        z = b0 | (b1 << 8) | (b2 << 16)
        z &= 0x7FFFFF  # clear bit 23

        if z < Q_DILITHIUM:
            coeffs.append(z)

    # Figure out how many 32-bit words were needed
    words_needed = (byte_idx + 3) // 4  # round up
    words_consumed = words[:words_needed]

    return words_consumed, coeffs


# ============================================================================
# Rejection bounded golden model (Dilithium secret s)
# ============================================================================
def rej_bounded_golden(seed: bytes, eta: int):
    """
    RejBoundedPoly / CoeffFromHalfByte: consumes SHAKE-256 output.
    Extract nibbles, reject based on eta threshold.
    eta=2: reject >= 5, map: 2 - nibble
    eta=4: reject >= 9, map: 4 - nibble
    Returns (words_consumed, coefficients)
    """
    threshold = 5 if eta == 2 else 9
    words = list(shake_stream(seed, is_shake128=False))

    # Build nibble stream
    nibbles = []
    for w in words:
        for nib in range(8):  # 8 nibbles per 32-bit word
            nibbles.append((w >> (nib * 4)) & 0xF)
        if len(nibbles) >= N * 4:  # generous upper bound
            break

    coeffs = []
    words_consumed_nibs = 0
    for nib_val in nibbles:
        if len(coeffs) >= N:
            break
        words_consumed_nibs += 1

        if nib_val < threshold:
            val = eta - nib_val  # signed
            if val < 0:
                val = Q_DILITHIUM + val
            coeffs.append(val)

    words_needed = (words_consumed_nibs + 7) // 8  # 8 nibbles per word
    words_consumed = words[:words_needed]

    return words_consumed, coeffs


# ============================================================================
# File I/O
# ============================================================================
def write_hex(filename, values, width_bits):
    """Write values as hex, one per line."""
    nibbles = (width_bits + 3) // 4
    fmt = f'{{:0{nibbles}x}}'
    with open(filename, 'w') as f:
        for v in values:
            f.write(fmt.format(v) + '\n')


def generate_all():
    os.makedirs(OUT_DIR, exist_ok=True)

    # --- CBD eta=2 ---
    seed = b'kyber_cbd_eta2_test_seed_000'
    words, coeffs = cbd_golden(seed, eta=2)
    write_hex(os.path.join(OUT_DIR, 'cbd_eta2_input.hex'),  words,  32)
    write_hex(os.path.join(OUT_DIR, 'cbd_eta2_output.hex'), coeffs, 12)
    print(f"CBD eta=2:  {len(words)} input words, {len(coeffs)} coefficients")

    # --- CBD eta=3 ---
    seed = b'kyber_cbd_eta3_test_seed_000'
    words, coeffs = cbd_golden(seed, eta=3)
    write_hex(os.path.join(OUT_DIR, 'cbd_eta3_input.hex'),  words,  32)
    write_hex(os.path.join(OUT_DIR, 'cbd_eta3_output.hex'), coeffs, 12)
    print(f"CBD eta=3:  {len(words)} input words, {len(coeffs)} coefficients")

    # --- Rejection uniform ---
    seed = b'dilithium_rej_uniform_seed_0'
    words, coeffs = rej_uniform_golden(seed)
    write_hex(os.path.join(OUT_DIR, 'rej_uniform_input.hex'),  words,  32)
    write_hex(os.path.join(OUT_DIR, 'rej_uniform_output.hex'), coeffs, 24)
    print(f"Rej uniform: {len(words)} input words, {len(coeffs)} coefficients")

    # --- Rejection bounded eta=2 ---
    seed = b'dilithium_rej_bounded_eta2_s'
    words, coeffs = rej_bounded_golden(seed, eta=2)
    write_hex(os.path.join(OUT_DIR, 'rej_bounded_eta2_input.hex'),  words,  32)
    write_hex(os.path.join(OUT_DIR, 'rej_bounded_eta2_output.hex'), coeffs, 24)
    print(f"Rej bounded eta=2: {len(words)} input words, {len(coeffs)} coefficients")

    # --- Rejection bounded eta=4 ---
    seed = b'dilithium_rej_bounded_eta4_s'
    words, coeffs = rej_bounded_golden(seed, eta=4)
    write_hex(os.path.join(OUT_DIR, 'rej_bounded_eta4_input.hex'),  words,  32)
    write_hex(os.path.join(OUT_DIR, 'rej_bounded_eta4_output.hex'), coeffs, 24)
    print(f"Rej bounded eta=4: {len(words)} input words, {len(coeffs)} coefficients")

    print(f"\nAll vectors written to {OUT_DIR}/")


if __name__ == '__main__':
    generate_all()
