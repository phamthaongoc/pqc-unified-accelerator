#!/usr/bin/env python3
"""
gen_expand_mask_vectors.py — Golden vectors cho expand_mask.v (Dilithium ExpandMask).

ExpandMask / polyz_unpack (FIPS 204, GAMMA1 = 2^19):
  Luong byte SHAKE256 -> trich LIEN TUC 20-bit LSB-first.
  raw(20-bit); coeff_signed = GAMMA1 - raw  in [-(GAMMA1-1), GAMMA1]
  Luu unsigned [0, q-1] = (GAMMA1 - raw) % q.

256 he so x 20 bit = 5120 bit = 640 byte = 160 word 32-bit (LE).
Nap dung 160 word -> ky vong 256 he so.
"""
import os, sys, struct, hashlib

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'model'))
from params import DIL_Q

GAMMA1 = 1 << 19
VECDIR = os.path.join(os.path.dirname(__file__), 'vectors')

def expand_mask_ref(stream_bytes):
    """Trich 256 he so, moi he so 20 bit LSB-first tu stream."""
    # Gom thanh so nguyen lon LSB-first
    acc = int.from_bytes(stream_bytes, 'little')
    coeffs = []
    for _ in range(256):
        raw = acc & 0xFFFFF        # 20 bit
        acc >>= 20
        coeffs.append((GAMMA1 - raw) % DIL_Q)
    return coeffs

def main():
    os.makedirs(VECDIR, exist_ok=True)
    # Stream thuc te: SHAKE256 cua mot seed co dinh -> 640 byte
    seed = bytes([0xA5, 0x5A] + list(range(30)))   # 32-byte seed co dinh
    nonce = struct.pack('<H', 7)
    stream = hashlib.shake_256(seed + nonce).digest(640)
    assert len(stream) == 640

    coeffs = expand_mask_ref(stream)
    assert len(coeffs) == 256
    for c in coeffs:
        assert 0 <= c < DIL_Q

    # Ghi input words (160 word LE)
    with open(os.path.join(VECDIR, 'em_input.hex'), 'w') as f:
        for i in range(0, 640, 4):
            w = struct.unpack_from('<I', stream, i)[0]
            f.write(f'{w:08x}\n')
    # Ghi expected coeffs
    with open(os.path.join(VECDIR, 'em_expected.hex'), 'w') as f:
        for c in coeffs:
            f.write(f'{c:06x}\n')

    print("expand_mask golden model -- vectors generated")
    print(f"  seed={seed.hex()}  nonce=7  words=160  coeffs=256")
    print(f"  coeff[0:6] = {coeffs[:6]}")
    # Kiem tra bien do hop le: mỗi coeff trong [-(g1-1), g1] mod q
    for idx, c in enumerate(coeffs):
        s = c if c <= GAMMA1 else c - DIL_Q
        assert -(GAMMA1 - 1) <= s <= GAMMA1, f"coeff[{idx}]={s} out of range"
    print("  range check OK: all in [-(2^19-1), 2^19]")

if __name__ == '__main__':
    main()
