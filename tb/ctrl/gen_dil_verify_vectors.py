#!/usr/bin/env python3
"""
gen_dil_verify_vectors.py — Golden model cho Dilithium-3 (ML-DSA-65) Verify.
FIPS 204 Algorithm 8 — ML-DSA.Verify_internal.

  w'_approx[i] = INTT( sum_j A_hat[i][j] (.) NTT(z[j])  -  c_hat (.) NTT(t1[i]*2^d) )
  w1'[i]       = UseHint(h[i], w'_approx[i])
  c_tilde'     = H(mu || w1Encode(w1'))
  accept  iff  c_tilde' == c_tilde  AND  ||z||_inf < gamma1-beta  AND  wt(h) <= omega

Tai dung keypair + chu ky tu gen_dil_sign_vectors (deterministic). t1*2^d nap san.
Dump input (rho,mu,t1d,z,h,c_tilde) + trung gian (c,c_hat,Az,ct1,w_approx,w1',c_tilde').
"""
import os, sys, struct, hashlib

HERE = os.path.dirname(__file__)
sys.path.insert(0, os.path.join(HERE, '..', '..', 'model'))
sys.path.insert(0, HERE)

from gen_dil_sign_vectors import (
    keygen, sign_internal, expand_A, sample_in_ball, use_hint, w1_pack,
    polymul, center, pk_encode, chknorm,
    K, L, N, D, Q, GAMMA1, BETA, OMEGA, CTILDEBYTES, shake256, to_u)
from ntt_dilithium import ntt, invntt_tomont, pointwise

VECDIR = os.path.join(HERE, 'vectors')

def matvec_Az(A, z):
    """(A z)[i] = INTT(sum_j A_hat[i][j] (.) NTT(z[j])) mod q."""
    zhat = [ntt(list(z[j])) for j in range(L)]
    out = []
    for i in range(K):
        acc = None
        for j in range(L):
            p = pointwise(A[i][j], zhat[j])
            acc = p if acc is None else [center(x+y_) for x, y_ in zip(acc, p)]
        out.append([x % Q for x in invntt_tomont(list(acc))])
    return out, zhat

def write_poly(path, poly):
    with open(path, 'w') as f:
        for c in poly: f.write(f'{c:06x}\n')

def write_words(path, data):
    with open(path, 'w') as f:
        for i in range(0, len(data), 4):
            f.write(f'{struct.unpack_from("<I", data, i)[0]:08x}\n')

def main():
    os.makedirs(VECDIR, exist_ok=True)
    seed = bytes(32)
    kg = keygen(seed)
    rho, t1 = kg['rho'], kg['t1']
    s1, s2, t0, K_key = kg['s1'], kg['s2'], kg['t0'], kg['K']

    pk = pk_encode(rho, t1)
    tr = shake256(pk, 64)
    M = b"DACN-5"      # tao chu ky kappa=0 (khop ca da verify o Sign)
    mu, ctilde, z, hint, total, kappa = sign_internal(rho, K_key, tr, s1, s2, t0, M, bytes(32))

    # ---- Verify computation (golden) ----
    A = expand_A(rho)
    c = sample_in_ball(ctilde)
    c_hat = [to_u(x) for x in ntt(list(c))]
    t1d = [[(t1[i][t] << D) % Q for t in range(N)] for i in range(K)]   # t1 * 2^d
    Az, zhat = matvec_Az(A, z)
    ct1 = [polymul(c, t1d[i]) for i in range(K)]
    w_approx = [[(Az[i][t] - ct1[i][t]) % Q for t in range(N)] for i in range(K)]
    w1p = [[use_hint(w_approx[i][t], hint[i][t]) for t in range(N)] for i in range(K)]
    packed = b''.join(w1_pack(w1p[i]) for i in range(K))
    ctilde2 = shake256(mu + packed, CTILDEBYTES)

    znorm_ok = not any(chknorm(z[j], GAMMA1 - BETA) for j in range(L))
    accept = (ctilde2 == ctilde) and znorm_ok and (total <= OMEGA)

    print("=== Dilithium-3 Verify golden model ===")
    print(f"  message={M.decode()}  kappa={kappa}")
    print(f"  c_tilde  = {ctilde.hex()}")
    print(f"  c_tilde' = {ctilde2.hex()}")
    print(f"  c_tilde' == c_tilde : {ctilde2 == ctilde}")
    print(f"  ||z|| ok: {znorm_ok}   wt(h)={total}<=omega: {total<=OMEGA}")
    print(f"  ACCEPT = {accept}")
    assert accept, "golden Verify khong accept chu ky hop le!"

    # ---- inputs for DUT ----
    write_words(os.path.join(VECDIR, 'ver_rho.hex'), rho)
    write_words(os.path.join(VECDIR, 'ver_mu.hex'), mu)
    with open(os.path.join(VECDIR, 'ver_ctilde.hex'), 'w') as f:
        for i in range(0, CTILDEBYTES, 4):
            f.write(f'{struct.unpack_from("<I", ctilde, i)[0]:08x}\n')
    for i in range(K):
        write_poly(os.path.join(VECDIR, f'ver_t1d_{i}.hex'), t1d[i])
    for j in range(L):
        write_poly(os.path.join(VECDIR, f'ver_z_{j}.hex'), z[j])
    for i in range(K):
        with open(os.path.join(VECDIR, f'ver_h_{i}.hex'), 'w') as f:
            for t in range(N): f.write(f'{hint[i][t]}\n')

    # ---- expected / intermediates ----
    write_poly(os.path.join(VECDIR, 'ver_dbg_c.hex'), c)
    write_poly(os.path.join(VECDIR, 'ver_dbg_chat.hex'), c_hat)
    for i in range(K):
        write_poly(os.path.join(VECDIR, f'ver_dbg_Az_{i}.hex'), Az[i])
        write_poly(os.path.join(VECDIR, f'ver_dbg_ct1_{i}.hex'), ct1[i])
        write_poly(os.path.join(VECDIR, f'ver_dbg_w_{i}.hex'), w_approx[i])
        write_poly(os.path.join(VECDIR, f'ver_dbg_w1p_{i}.hex'), w1p[i])
    with open(os.path.join(VECDIR, 'ver_exp_ctilde2.hex'), 'w') as f:
        for i in range(0, CTILDEBYTES, 4):
            f.write(f'{struct.unpack_from("<I", ctilde2, i)[0]:08x}\n')
    # golden Phase-hash input (mu || w1pack) for localization
    _hashin = mu + packed
    with open(os.path.join(VECDIR, 'ver_dbg_hashin.hex'), 'w') as f:
        for i in range(0, len(_hashin), 4):
            f.write(f'{struct.unpack_from("<I", _hashin, i)[0]:08x}\n')
    with open(os.path.join(VECDIR, 'ver_meta.txt'), 'w') as f:
        f.write(f'accept {1 if accept else 0}\n')
        f.write(f'hint_total {total}\n')

    print(f"  Vectors written to {VECDIR}")

if __name__ == '__main__':
    main()
