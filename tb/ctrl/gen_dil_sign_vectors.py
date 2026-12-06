#!/usr/bin/env python3
"""
gen_dil_sign_vectors.py — Golden model cho Dilithium-3 (ML-DSA-65) Sign.
FIPS 204 Algorithm 7 — ML-DSA.Sign_internal (deterministic, rnd = 0).

Dung model Python bit-exact (ntt_dilithium, modular, keccak/hashlib) + cac sampler
(ExpandMask, SampleInBall) da unit-test. Keypair lay tu gen_dil_keygen_vectors.keygen().

Sinh:
  - Input nap vao DUT: rho, K, rnd(=0), mu, s1[5], s2[6], t0[6]  (normal domain, unsigned)
  - Ky vong: c_tilde(48B), z[5] (unsigned [0,q)), hint_total, va dump theo tung vong kappa.
Tu kiem chung: Verify(pk, M, sig) phai ACCEPT -> golden model dung.
"""
import os, sys, struct, hashlib

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, '..', '..', 'model'))
sys.path.insert(0, HERE)

from params import DIL_Q as Q
from ntt_dilithium import ntt, invntt_tomont, pointwise
from gen_dil_keygen_vectors import keygen, DIL_K as K, DIL_L as L, DIL_ETA as ETA

# ---- ML-DSA-65 parameters ----
N       = 256
D       = 13
TAU     = 49
BETA    = 196           # tau*eta
GAMMA1  = 1 << 19
GAMMA2  = (Q - 1) // 32  # 261888
OMEGA   = 55
CTILDEBYTES = 48        # 2*lambda/8, lambda=192
VECDIR  = os.path.join(HERE, 'vectors')

shake256 = lambda d, n: hashlib.shake_256(d).digest(n)
shake128 = lambda d, n: hashlib.shake_128(d).digest(n)

# =====================================================================
# Basic helpers
# =====================================================================
def center(x):
    x %= Q
    return x - Q if x > Q // 2 else x

def chknorm(poly, B):
    """True neu co he so co |center| >= B (tuc BI loai)."""
    return any(abs(center(c)) >= B for c in poly)

def to_u(x):
    return x % Q

# ExpandA — A_hat[i][j] in NTT domain (giong keygen)
def rej_uniform_poly(buf):
    c = []; i = 0
    while len(c) < 256:
        z = buf[i] | (buf[i+1] << 8) | ((buf[i+2] & 0x7F) << 16)
        i += 3
        if z < Q:
            c.append(z)
    return c

def expand_A(rho):
    A = [[None]*L for _ in range(K)]
    for i in range(K):
        for j in range(L):
            A[i][j] = rej_uniform_poly(shake128(rho + bytes([j, i]), 4096))
    return A

# ExpandMask — y[i] tu rho'' va nonce (lien tuc 20-bit LSB-first)
def expand_mask_poly(rhopp, nonce):
    stream = shake256(rhopp + struct.pack('<H', nonce), 640)
    acc = int.from_bytes(stream, 'little')
    out = []
    for _ in range(256):
        raw = acc & 0xFFFFF; acc >>= 20
        out.append((GAMMA1 - raw) % Q)
    return out

# SampleInBall(c_tilde) -> c (tau nonzero +-1), lien tuc stream
def sample_in_ball(ctilde):
    stream = shake256(ctilde, 256)
    signs = 0
    for i in range(8):
        signs |= stream[i] << (8*i)
    pos = 8
    c = [0]*N
    for i in range(N-TAU, N):
        while True:
            b = stream[pos]; pos += 1
            if b <= i:
                break
        c[i] = c[b]
        c[b] = 1 if (signs & 1) == 0 else (Q - 1)
        signs >>= 1
    return c

# Decompose (GAMMA2 = (Q-1)/32), port bit-exact tu pq-crystals rounding.c
def decompose(a):
    a %= Q
    a1 = (a + 127) >> 7
    a1 = (a1 * 1025 + (1 << 21)) >> 22
    a1 &= 15
    a0 = a - a1 * 2 * GAMMA2
    a0 -= (((Q - 1)//2 - a0) >> 31) & Q   # center a0
    return a1, a0

def highbits(a): return decompose(a)[0]

def use_hint(a, hint):
    a1, a0 = decompose(a)
    if hint == 0:
        return a1
    return (a1 + 1) & 15 if a0 > 0 else (a1 - 1) & 15

def make_hint(a0, a1):
    # pq-crystals make_hint(a0, a1)
    if a0 > GAMMA2 or a0 < -GAMMA2 or (a0 == -GAMMA2 and a1 != 0):
        return 1
    return 0

def w1_pack(w1poly):
    """GAMMA2=(Q-1)/32: 4-bit moi he so, 2 he so / byte."""
    out = bytearray(128)
    for i in range(128):
        out[i] = (w1poly[2*i] | (w1poly[2*i+1] << 4)) & 0xFF
    return bytes(out)

# polynomial multiply (true product mod q) qua NTT model
def polymul(a, b):
    na, nb = ntt(list(a)), ntt(list(b))
    c = invntt_tomont(pointwise(na, nb))
    return [x % Q for x in c]

def matvec_w(A, y):
    """w[i] = INTT( sum_j A_hat[i][j] (.) NTT(y[j]) ), tra ve [0,q)."""
    yhat = [ntt(list(y[j])) for j in range(L)]
    w = []
    for i in range(K):
        acc = None
        for j in range(L):
            p = pointwise(A[i][j], yhat[j])
            acc = p if acc is None else [center(x+y_) for x, y_ in zip(acc, p)]
        wi = invntt_tomont(list(acc))
        w.append([x % Q for x in wi])
    return w

# =====================================================================
# Sign_internal (deterministic)
# =====================================================================
def sign_internal(rho, K_key, tr, s1, s2, t0, M, rnd=bytes(32), capture=None):
    mu = shake256(tr + M, 64)
    rhopp = shake256(K_key + rnd + mu, 64)
    A = expand_A(rho)

    kappa = 0
    while True:
        y = [expand_mask_poly(rhopp, kappa + i) for i in range(L)]
        w = matvec_w(A, y)
        w1 = [[highbits(c) for c in w[i]] for i in range(K)]
        w0 = [[decompose(c)[1] for c in w[i]] for i in range(K)]

        packed = b''.join(w1_pack(w1[i]) for i in range(K))
        ctilde = shake256(mu + packed, CTILDEBYTES)

        c = sample_in_ball(ctilde)
        # z = y + c*s1
        cs1 = [polymul(c, s1[j]) for j in range(L)]
        z = [[(y[j][t] + cs1[j][t]) % Q for t in range(N)] for j in range(L)]

        if any(chknorm(z[j], GAMMA1 - BETA) for j in range(L)):
            kappa += L
            continue

        # r0 = LowBits(w - c*s2)
        cs2 = [polymul(c, s2[i]) for i in range(K)]
        r0 = [[decompose((w[i][t] - cs2[i][t]) % Q)[1] for t in range(N)] for i in range(K)]
        if any(chknorm(r0[i], GAMMA2 - BETA) for i in range(K)):
            kappa += L
            continue

        # ct0
        ct0 = [polymul(c, t0[i]) for i in range(K)]
        if any(chknorm(ct0[i], GAMMA2) for i in range(K)):
            kappa += L
            continue

        # make hint on (-ct0, w - cs2 + ct0) via pq-crystals: a0 = lowbits(w-cs2)+ct0, a1=w1
        hint = []
        total = 0
        for i in range(K):
            hi = []
            for t in range(N):
                a0 = center(r0[i][t] + center(ct0[i][t]))
                h = make_hint(a0, w1[i][t])
                hi.append(h); total += h
            hint.append(hi)
        if total > OMEGA:
            kappa += L
            continue

        if capture is not None:
            capture.update(dict(mu=mu, rhopp=rhopp, kappa=kappa, w=w, w1=w1,
                                ctilde=ctilde, c=c, z=z, hint=hint, total=total))
        return mu, ctilde, z, hint, total, kappa

# =====================================================================
# Verify (de tu kiem chung golden model)
# =====================================================================
def t1_pack(poly):
    out = bytearray(320)
    for i in range(64):
        a = poly[4*i:4*i+4]
        out[5*i+0] = a[0] & 0xFF
        out[5*i+1] = ((a[0] >> 8) | (a[1] << 2)) & 0xFF
        out[5*i+2] = ((a[1] >> 6) | (a[2] << 4)) & 0xFF
        out[5*i+3] = ((a[2] >> 4) | (a[3] << 6)) & 0xFF
        out[5*i+4] = (a[3] >> 2) & 0xFF
    return bytes(out)

def pk_encode(rho, t1):
    return rho + b''.join(t1_pack(t1[i]) for i in range(K))

def verify(rho, t1, M, ctilde, z, hint):
    pk = pk_encode(rho, t1)
    tr = shake256(pk, 64)
    mu = shake256(tr + M, 64)
    A = expand_A(rho)
    # norm check on z
    if any(chknorm(z[j], GAMMA1 - BETA) for j in range(L)):
        return False, "z norm"
    c = sample_in_ball(ctilde)
    # w' = A z - c * t1 * 2^d
    zhat = [ntt(list(z[j])) for j in range(L)]
    wp1 = []
    for i in range(K):
        acc = None
        for j in range(L):
            p = pointwise(A[i][j], zhat[j])
            acc = p if acc is None else [center(x+y_) for x, y_ in zip(acc, p)]
        az = invntt_tomont(list(acc))
        ct1 = polymul(c, [(t1[i][t] << D) % Q for t in range(N)])
        wi = [(az[t] - ct1[t]) % Q for t in range(N)]
        wp1.append([use_hint(wi[t], hint[i][t]) for t in range(N)])
    packed = b''.join(w1_pack(wp1[i]) for i in range(K))
    ctilde2 = shake256(mu + packed, CTILDEBYTES)
    return ctilde2 == ctilde, ("ctilde match" if ctilde2 == ctilde else "ctilde MISMATCH")

# =====================================================================
# Main
# =====================================================================
def write_poly(path, poly):
    with open(path, 'w') as f:
        for c in poly:
            f.write(f'{c:06x}\n')

def write_words(path, data):
    with open(path, 'w') as f:
        for i in range(0, len(data), 4):
            f.write(f'{struct.unpack_from("<I", data, i)[0]:08x}\n')

def main():
    os.makedirs(VECDIR, exist_ok=True)
    seed = bytes(32)
    kg = keygen(seed)
    rho, K_key = kg['rho'], kg['K']
    s1, s2, t0, t1 = kg['s1'], kg['s2'], kg['t0'], kg['t1']

    pk = pk_encode(rho, t1)
    tr = shake256(pk, 64)
    rnd = bytes(32)

    # Tim mot message ky trong DUNG 1 vong (kappa=0) de test tich hop nhanh.
    target = int(os.environ.get('SIGN_KAPPA', '0'))
    M = None
    for n in range(2000):
        cand = b"DACN-" + str(n).encode()
        cap_try = {}
        _, _, _, _, _, kp = sign_internal(rho, K_key, tr, s1, s2, t0, cand, rnd, cap_try)
        if kp == target:
            M = cand
            break
    assert M is not None, "khong tim duoc message voi kappa muc tieu"

    cap = {}
    mu, ctilde, z, hint, total, kappa = sign_internal(rho, K_key, tr, s1, s2, t0, M, rnd, cap)
    print(f"  message = {M.decode()}")

    ok, msg = verify(rho, t1, M, ctilde, z, hint)
    print("=== Dilithium-3 Sign golden model ===")
    print(f"  kappa (rejection count) = {kappa}  ->  {kappa//L + 1} iteration(s)")
    print(f"  c_tilde = {ctilde.hex()}")
    print(f"  hint total = {total} (omega={OMEGA})")
    print(f"  z[0][0:4] = {[center(x) for x in z[0][:4]]}")
    print(f"  SELF-VERIFY: {'ACCEPT ✓' if ok else 'REJECT ✗'} ({msg})")
    assert ok, "golden model Sign khong tu-verify duoc!"

    # ---- write input vectors for DUT ----
    write_words(os.path.join(VECDIR, 'sign_rho.hex'), rho)
    write_words(os.path.join(VECDIR, 'sign_K.hex'), K_key)
    write_words(os.path.join(VECDIR, 'sign_rnd.hex'), rnd)
    write_words(os.path.join(VECDIR, 'sign_mu.hex'), mu)
    for j in range(L):
        write_poly(os.path.join(VECDIR, f'sign_s1_{j}.hex'), s1[j])
    for i in range(K):
        write_poly(os.path.join(VECDIR, f'sign_s2_{i}.hex'), s2[i])
    for i in range(K):
        write_poly(os.path.join(VECDIR, f'sign_t0_{i}.hex'), t0[i])

    # ---- expected outputs ----
    with open(os.path.join(VECDIR, 'sign_ctilde.hex'), 'w') as f:
        for i in range(0, CTILDEBYTES, 4):
            f.write(f'{struct.unpack_from("<I", ctilde, i)[0]:08x}\n')
    for j in range(L):
        write_poly(os.path.join(VECDIR, f'sign_exp_z_{j}.hex'), z[j])
    # hint as per-poly bitmap (256 x 1) + total
    for i in range(K):
        with open(os.path.join(VECDIR, f'sign_exp_h_{i}.hex'), 'w') as f:
            for t in range(N):
                f.write(f'{hint[i][t]}\n')
    with open(os.path.join(VECDIR, 'sign_meta.txt'), 'w') as f:
        f.write(f'kappa {kappa}\n')
        f.write(f'hint_total {total}\n')

    # Phase 0 pre-NTT outputs (persist in slots 0/5/11 after full sign) — spot check poly 0
    write_poly(os.path.join(VECDIR, 'sign_s1hat_0.hex'), [to_u(x) for x in ntt(list(s1[0]))])
    write_poly(os.path.join(VECDIR, 'sign_s2hat_0.hex'), [to_u(x) for x in ntt(list(s2[0]))])
    write_poly(os.path.join(VECDIR, 'sign_t0hat_0.hex'), [to_u(x) for x in ntt(list(t0[0]))])

    # dump intermediates (phase-level) for debug harness
    for i in range(K):
        write_poly(os.path.join(VECDIR, f'sign_dbg_w1_{i}.hex'), cap['w1'][i])
    for j in range(L):
        write_poly(os.path.join(VECDIR, f'sign_dbg_y_{j}.hex'),
                   [expand_mask_poly(cap['rhopp'], cap["kappa"]+j)[t] for t in range(N)])
    write_poly(os.path.join(VECDIR, 'sign_dbg_c.hex'), cap['c'])
    for i in range(K):
        write_poly(os.path.join(VECDIR, f'sign_dbg_w_{i}.hex'), cap['w'][i])      # raw w (HighBits input)
    write_poly(os.path.join(VECDIR, 'sign_dbg_chat.hex'),
               [to_u(x) for x in ntt(list(cap['c']))])                            # c_hat = NTT(c), slot 28
    with open(os.path.join(VECDIR, 'sign_dbg_rhopp.hex'), 'w') as f:             # rho'' (64B = 16 words)
        for i in range(0, 64, 4):
            f.write(f'{struct.unpack_from("<I", cap["rhopp"], i)[0]:08x}\n')
    # golden Phase-3 keccak absorb input: mu(64B) || w1pack(768B)
    _hashin = mu + b''.join(w1_pack(cap['w1'][i]) for i in range(K))
    with open(os.path.join(VECDIR, 'sign_dbg_hashin.hex'), 'w') as f:
        for i in range(0, len(_hashin), 4):
            f.write(f'{struct.unpack_from("<I", _hashin, i)[0]:08x}\n')
    # golden SHAKE256 stream feeding ExpandMask for y[0] (nonce = L*kappa+0)
    _stream0 = shake256(cap['rhopp'] + struct.pack('<H', cap["kappa"]+0), 640)
    with open(os.path.join(VECDIR, 'sign_dbg_stream0.hex'), 'w') as f:
        for i in range(0, 640, 4):
            f.write(f'{struct.unpack_from("<I", _stream0, i)[0]:08x}\n')

    print(f"\n  Vectors written to {VECDIR}")
    print("  Inputs: rho,K,rnd,mu, s1[5],s2[6],t0[6]")
    print("  Expected: c_tilde, z[5], hint[6], meta(kappa,total)")
    print("  Debug: w1[6], y[5], c")

if __name__ == '__main__':
    main()
