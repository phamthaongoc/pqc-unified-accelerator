"""
gen_vectors.py — sinh test vector dạng $readmemh cho Verilog testbench.

    cd model && python3 gen_vectors.py

Sinh vào ../vectors/tb/ :
    butterfly_kyber.txt      a b zeta  -> a' b'  (CT butterfly, Montgomery)
    butterfly_dilithium.txt  a b zeta  -> a' b'
    ntt_kyber_in.hex / ntt_kyber_out.hex       (256 hệ số/vector, hex 16-bit)
    ntt_dilithium_in.hex / ntt_dilithium_out.hex (hex 32-bit)
    keccakf_state_in.hex / keccakf_state_out.hex (25 lane 64-bit, 1 permutation)
    shake128.txt / shake256.txt  (msg_hex outlen out_hex)

Giá trị hex là two's-complement theo đúng độ rộng datapath của phần cứng
(16-bit Kyber, 32-bit Dilithium, 64-bit lane Keccak), nạp thẳng bằng $readmemh.
"""
import os, random
from params import KYBER_Q, KYBER_ZETAS, DIL_Q, DILITHIUM_ZETAS
from modular import kyber_fqmul, dil_montgomery_reduce, i16, i32
import ntt_kyber, ntt_dilithium, keccak

OUT = os.path.join(os.path.dirname(__file__), "..", "vectors", "tb")
os.makedirs(OUT, exist_ok=True)

def hx(v, bits):
    return f"{v & ((1 << bits) - 1):0{bits // 4}x}"

def gen_butterfly():
    rng = random.Random(11)
    # Kyber CT butterfly: t=fqmul(zeta,b); a'=i16(a+t); b'=i16(a-t)
    # Xuất 32-bit sign-extended để khớp datapath bus 32-bit dùng chung.
    with open(f"{OUT}/butterfly_kyber.txt", "w") as f:
        f.write("# a b zeta a_out b_out  (32-bit hex sign-ext, CT butterfly Kyber q=3329)\n")
        for _ in range(500):
            a = rng.randrange(-KYBER_Q, KYBER_Q); b = rng.randrange(-KYBER_Q, KYBER_Q)
            z = rng.choice(KYBER_ZETAS)
            t = kyber_fqmul(z, b)
            f.write(f"{hx(a,32)} {hx(b,32)} {hx(z,32)} {hx(i16(a+t),32)} {hx(i16(a-t),32)}\n")
    with open(f"{OUT}/butterfly_dilithium.txt", "w") as f:
        f.write("# a b zeta a_out b_out  (32-bit hex, CT butterfly Dilithium q=8380417)\n")
        for _ in range(500):
            a = rng.randrange(-DIL_Q, DIL_Q); b = rng.randrange(-DIL_Q, DIL_Q)
            z = rng.choice(DILITHIUM_ZETAS)
            t = dil_montgomery_reduce(z * b)
            f.write(f"{hx(a,32)} {hx(b,32)} {hx(z,32)} {hx(i32(a+t),32)} {hx(i32(a-t),32)}\n")

def gen_ntt():
    rng = random.Random(22)
    for name, q, bits, mod in (("kyber", KYBER_Q, 16, ntt_kyber), ("dilithium", DIL_Q, 32, ntt_dilithium)):
        with open(f"{OUT}/ntt_{name}_in.hex", "w") as fi, open(f"{OUT}/ntt_{name}_out.hex", "w") as fo:
            for _ in range(4):
                a = [rng.randrange(q) for _ in range(256)]
                out = [x % q for x in mod.ntt(list(a))]
                for x in a:   fi.write(hx(x, bits) + "\n")
                for x in out: fo.write(hx(x, bits) + "\n")

def gen_keccak():
    rng = random.Random(33)
    st = [[rng.randrange(1 << 64) for _ in range(5)] for _ in range(5)]
    import copy
    st_in = copy.deepcopy(st)
    keccak.keccak_f1600(st)
    with open(f"{OUT}/keccakf_state_in.hex", "w") as fi, open(f"{OUT}/keccakf_state_out.hex", "w") as fo:
        for p in range(25):
            x, y = p % 5, p // 5
            fi.write(hx(st_in[x][y], 64) + "\n")
            fo.write(hx(st[x][y], 64) + "\n")
    with open(f"{OUT}/shake128.txt", "w") as f128, open(f"{OUT}/shake256.txt", "w") as f256:
        f128.write("# msg_hex outlen out_hex (SHAKE-128)\n")
        f256.write("# msg_hex outlen out_hex (SHAKE-256)\n")
        for _ in range(20):
            n = rng.randint(0, 200); msg = bytes(rng.randrange(256) for _ in range(n))
            olen = rng.randint(1, 200)
            f128.write(f"{msg.hex()} {olen} {keccak.shake128(msg,olen).hex()}\n")
            f256.write(f"{msg.hex()} {olen} {keccak.shake256(msg,olen).hex()}\n")

if __name__ == "__main__":
    gen_butterfly(); gen_ntt(); gen_keccak()
    print("Đã sinh test vector vào vectors/tb/ :")
    for fn in sorted(os.listdir(OUT)):
        print("   ", fn, os.path.getsize(os.path.join(OUT, fn)), "bytes")
