#!/usr/bin/env python3
"""Generate golden test vectors for bit_pack and bit_unpack modules."""

import os, random

OUT_DIR = os.path.join(os.path.dirname(__file__), '..', 'tb', 'codec', 'vectors')
os.makedirs(OUT_DIR, exist_ok=True)

random.seed(0xB17DAC)

def bit_pack(coeffs, bw):
    """Pack list of coefficients (each bw bits) into 32-bit words."""
    mask = (1 << bw) - 1
    acc = 0
    acc_bits = 0
    words = []
    for c in coeffs:
        acc |= (c & mask) << acc_bits
        acc_bits += bw
        while acc_bits >= 32:
            words.append(acc & 0xFFFFFFFF)
            acc >>= 32
            acc_bits -= 32
    # flush residual
    if acc_bits > 0:
        words.append(acc & 0xFFFFFFFF)
    return words

def bit_unpack(words, bw, num_coeffs):
    """Unpack 32-bit words into coefficients of bw bits each."""
    mask = (1 << bw) - 1
    buf = 0
    buf_bits = 0
    coeffs = []
    wi = 0
    while len(coeffs) < num_coeffs:
        if buf_bits >= bw:
            coeffs.append(buf & mask)
            buf >>= bw
            buf_bits -= bw
        else:
            if wi < len(words):
                buf |= words[wi] << buf_bits
                buf_bits += 32
                wi += 1
            else:
                break
    return coeffs

# Test configurations: (label, bit_width, num_coeffs)
# Cover all widths used in Kyber and Dilithium
CONFIGS = [
    ('ky_d1',    1, 256),   # Kyber compress d=1
    ('ky_d4',    4, 256),   # Kyber compress d=4
    ('ky_d5',    5, 256),   # Kyber compress d=5
    ('ky_d10',  10, 256),   # Kyber compress d=10
    ('ky_d11',  11, 256),   # Kyber compress d=11
    ('ky_d12',  12, 256),   # Kyber full coefficient
    ('dil_t0',  13, 256),   # Dilithium t0
    ('dil_t1',  10, 256),   # Dilithium t1
    ('dil_s2',   3, 256),   # Dilithium s, eta=2
    ('dil_s4',   4, 256),   # Dilithium s, eta=4
    ('dil_w6',   6, 256),   # Dilithium w1, 6-bit
    ('dil_w4',   4, 256),   # Dilithium w1, 4-bit
    ('dil_z18', 18, 256),   # Dilithium z, gamma1=2^17
    ('dil_z20', 20, 256),   # Dilithium z, gamma1=2^19
]

def gen_all():
    for label, bw, nc in CONFIGS:
        mask = (1 << bw) - 1
        coeffs = [random.randint(0, mask) for _ in range(nc)]
        words  = bit_pack(coeffs, bw)

        # Verify round-trip
        coeffs2 = bit_unpack(words, bw, nc)
        assert coeffs == coeffs2, f'{label}: round-trip mismatch!'

        # Write coefficient input (for bit_pack) / expected output (for bit_unpack)
        with open(os.path.join(OUT_DIR, f'bp_{label}_coeffs.hex'), 'w') as f:
            for c in coeffs:
                f.write(f'{c:06x}\n')

        # Write word output (for bit_pack expected) / input (for bit_unpack)
        with open(os.path.join(OUT_DIR, f'bp_{label}_words.hex'), 'w') as f:
            for w in words:
                f.write(f'{w:08x}\n')

        # Write metadata: num_words for testbench
        with open(os.path.join(OUT_DIR, f'bp_{label}_meta.txt'), 'w') as f:
            f.write(f'{bw} {nc} {len(words)}\n')

        print(f'  {label:8s}: bw={bw:2d}, nc={nc}, words={len(words)}')

if __name__ == '__main__':
    gen_all()
    print(f'All bit-pack vectors written to {os.path.abspath(OUT_DIR)}')
