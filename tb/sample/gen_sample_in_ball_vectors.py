#!/usr/bin/env python3
"""
gen_sample_in_ball_vectors.py — Golden vectors cho sample_in_ball.v.

SampleInBall (FIPS 204 Alg 29, pq-crystals poly_challenge), tau=49:
  stream = SHAKE256(seed)  (lien tuc; squeezeblocks 136B = cung mot stream)
  signs = 8 byte dau (LSB-first), pos = 8
  c[0..255] = 0
  for i = 207..255:
      do { b = stream[pos++] } while (b > i)     # rejection
      c[i] = c[b]; c[b] = 1 - 2*(signs&1); signs >>= 1
  Luu mod q: +1 -> 1, -1 -> Q-1.

RTL tieu thu stream dang word 32-bit LE: byte thap truoc. Khop pos order.
"""
import os, sys, struct, hashlib

sys.path.insert(0, os.path.join(os.path.dirname(__file__), '..', '..', 'model'))
from params import DIL_Q

TAU = 49
N = 256
VECDIR = os.path.join(os.path.dirname(__file__), 'vectors')

def sample_in_ball_ref(stream):
    signs = 0
    for i in range(8):
        signs |= stream[i] << (8 * i)
    pos = 8
    c = [0] * N
    for i in range(N - TAU, N):
        while True:
            b = stream[pos]; pos += 1
            if b <= i:
                break
        c[i] = c[b]
        c[b] = (1 if (signs & 1) == 0 else (DIL_Q - 1))  # +1 or -1 mod q
        signs >>= 1
    return c, pos   # pos = so byte da tieu thu

def main():
    os.makedirs(VECDIR, exist_ok=True)
    seed = bytes([0x3C, 0xC3] + list(range(46)))   # 48-byte c_tilde gia lap (ML-DSA-65)
    stream = hashlib.shake_256(seed).digest(256)    # 256 byte (du du)

    c, used = sample_in_ball_ref(stream)
    nz = [x for x in c if x != 0]
    assert len(nz) == TAU, f"expected {TAU} nonzero, got {len(nz)}"
    for x in c:
        assert x == 0 or x == 1 or x == DIL_Q - 1

    # Lam tron so word can nap (moi word 4 byte), them bien
    nwords = (used + 3) // 4 + 2
    nwords = max(nwords, 16)

    with open(os.path.join(VECDIR, 'sib_input.hex'), 'w') as f:
        for i in range(0, nwords * 4, 4):
            w = struct.unpack_from('<I', stream, i)[0]
            f.write(f'{w:08x}\n')
    with open(os.path.join(VECDIR, 'sib_expected.hex'), 'w') as f:
        for x in c:
            f.write(f'{x:06x}\n')
    with open(os.path.join(VECDIR, 'sib_meta.txt'), 'w') as f:
        f.write(f'{nwords}\n')

    print("sample_in_ball golden model -- vectors generated")
    print(f"  seed={seed[:8].hex()}...  bytes_used={used}  words_fed={nwords}")
    print(f"  nonzero={len(nz)} (tau={TAU})")
    idxs = [i for i, x in enumerate(c) if x != 0]
    print(f"  nonzero indices[:10] = {idxs[:10]}")

if __name__ == '__main__':
    main()
