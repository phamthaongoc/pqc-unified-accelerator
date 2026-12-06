"""
keccak.py — Keccak-f[1600] permutation + SHAKE-128/256 (golden model).

Đây là "golden" cho khối Shared SHAKE/Keccak trong RTL. Viết rõ ràng theo đặc tả
FIPS 202 để đọc song song với Verilog:
    - state 5x5 lane, mỗi lane 64 bit  -> 1600 bit
    - 24 round, mỗi round: theta, rho, pi, chi, iota
    - sponge: absorb theo 'rate' byte, pad10*1 với domain byte 0x1F (SHAKE), squeeze.

SHAKE-128 rate = 168 byte (168*8=1344 bit, capacity 256)
SHAKE-256 rate = 136 byte (136*8=1088 bit, capacity 512)

Được kiểm chứng bit-exact với hashlib.shake_128 / shake_256 của Python.
"""

# hằng số iota (round constants) và rho offsets
_RC = [
    0x0000000000000001, 0x0000000000008082, 0x800000000000808A, 0x8000000080008000,
    0x000000000000808B, 0x0000000080000001, 0x8000000080008081, 0x8000000000008009,
    0x000000000000008A, 0x0000000000000088, 0x0000000080008009, 0x000000008000000A,
    0x000000008000808B, 0x800000000000008B, 0x8000000000008089, 0x8000000000008003,
    0x8000000000008002, 0x8000000000000080, 0x000000000000800A, 0x800000008000000A,
    0x8000000080008081, 0x8000000000008080, 0x0000000080000001, 0x8000000080008008,
]
_ROFF = [
    [0, 36, 3, 41, 18],
    [1, 44, 10, 45, 2],
    [62, 6, 43, 15, 61],
    [28, 55, 25, 21, 56],
    [27, 20, 39, 8, 14],
]
_MASK = (1 << 64) - 1

def _rotl(x, n):
    n &= 63
    return ((x << n) | (x >> (64 - n))) & _MASK

def keccak_f1600(lanes):
    """Hoán vị Keccak-f[1600] trên ma trận 5x5 lane 64-bit (chỉnh sửa tại chỗ list[5][5])."""
    for rnd in range(24):
        # theta
        C = [lanes[x][0] ^ lanes[x][1] ^ lanes[x][2] ^ lanes[x][3] ^ lanes[x][4] for x in range(5)]
        D = [C[(x - 1) % 5] ^ _rotl(C[(x + 1) % 5], 1) for x in range(5)]
        for x in range(5):
            for y in range(5):
                lanes[x][y] ^= D[x]
        # rho + pi
        B = [[0] * 5 for _ in range(5)]
        for x in range(5):
            for y in range(5):
                B[y][(2 * x + 3 * y) % 5] = _rotl(lanes[x][y], _ROFF[x][y])
        # chi
        for x in range(5):
            for y in range(5):
                lanes[x][y] = B[x][y] ^ ((~B[(x + 1) % 5][y]) & B[(x + 2) % 5][y])
        # iota
        lanes[0][0] ^= _RC[rnd]
    return lanes

def _new_state():
    return [[0] * 5 for _ in range(5)]

def _absorb_block(lanes, block):
    """XOR 'block' (rate byte, little-endian lane) vào state rồi hoán vị."""
    for i in range(0, len(block), 8):
        lane = int.from_bytes(block[i:i + 8], "little")
        x = (i // 8) % 5
        y = (i // 8) // 5
        lanes[x][y] ^= lane
    keccak_f1600(lanes)

def _squeeze(lanes, rate, outlen):
    out = bytearray()
    while len(out) < outlen:
        # vắt ra đúng 'rate' byte từ state hiện tại (rate là bội của 8)
        for i in range(0, rate, 8):
            x = (i // 8) % 5
            y = (i // 8) // 5
            out += lanes[x][y].to_bytes(8, "little")
        if len(out) < outlen:
            keccak_f1600(lanes)
    return bytes(out[:outlen])

def shake(data, outlen, rate):
    """SHAKE tổng quát (domain = 0x1F). rate = 168 (SHAKE128) hoặc 136 (SHAKE256)."""
    lanes = _new_state()
    data = bytes(data)
    # absorb full blocks
    off = 0
    while len(data) - off >= rate:
        _absorb_block(lanes, data[off:off + rate])
        off += rate
    # pad10*1 với domain separator 0x1F
    last = bytearray(data[off:])
    last.append(0x1F)
    last += b"\x00" * (rate - len(last))
    last[rate - 1] ^= 0x80
    _absorb_block(lanes, bytes(last))
    return _squeeze(lanes, rate, outlen)

def shake128(data, outlen): return shake(data, outlen, 168)
def shake256(data, outlen): return shake(data, outlen, 136)


# ------------------------------ self test -----------------------------------
def _selftest():
    import hashlib, random
    rng = random.Random(7)
    for _ in range(2000):
        n = rng.randint(0, 400)
        msg = bytes(rng.randint(0, 255) for _ in range(n))
        olen = rng.randint(0, 400)
        assert shake128(msg, olen) == hashlib.shake_128(msg).digest(olen), "SHAKE128 mismatch"
        assert shake256(msg, olen) == hashlib.shake_256(msg).digest(olen), "SHAKE256 mismatch"
    # vài vector dài vượt nhiều block
    for olen in (1000, 4096):
        msg = bytes(range(200)) * 5
        assert shake128(msg, olen) == hashlib.shake_128(msg).digest(olen)
        assert shake256(msg, olen) == hashlib.shake_256(msg).digest(olen)
    print("keccak.py   self-test OK  (SHAKE-128/256 vs hashlib, 2000+ cases)")

if __name__ == "__main__":
    _selftest()
