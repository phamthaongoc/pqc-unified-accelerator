#!/usr/bin/env python3
# =====================================================================
# pqc_driver.py — Driver PYNQ (MMIO) cho Unified PQC Accelerator trên KV260
# ---------------------------------------------------------------------
# Điều khiển pqc_top qua AXI4-Lite. Bản đồ thanh ghi KHỚP rtl/axi/axi_lite_pqc.v.
#
# Cách dùng trên board (Jupyter / python3 trên PYNQ-for-Kria):
#   from pqc_driver import PQCAccel
#   acc = PQCAccel("pqc_soc.bit")          # cần pqc_soc.hwh cùng tên bên cạnh
#   t_hat, s_hat = acc.kyber_keygen(seed_words)   # seed_words: 8 x uint32
#
# Giao thức (bắt buộc): đặt OP_SEL trước (ghi CTRL, không START) -> nạp seed/MEM
# -> START. Vì seed_wr/mem_we định tuyến theo op_sel hiện tại.
# =====================================================================

import time

# ---- offset thanh ghi (byte) ----
CTRL        = 0x00   # W: bit0=START, [6:4]=OP_SEL, bit8=SOFT_RESET
STATUS      = 0x04   # R: bit0 busy,1 done,2 accept,3 sign_valid,4 rejected,[15:8] hint_total
SEED_ADDR   = 0x08
SEED_DATA   = 0x0C
MEM_ADDR    = 0x10   # {slot[4:0], idx[7:0]} = slot*256 + idx
MEM_WDATA   = 0x14   # ghi -> poly_ram, MEM_ADDR tự tăng
MEM_RDATA   = 0x18   # đọc -> poly_ram, MEM_ADDR tự tăng
CTILDE_ADDR = 0x1C
CTILDE_DATA = 0x20

# ---- mã thao tác ----
OP_KY_KEYGEN  = 0
OP_KY_ENCRYPT = 1
OP_KY_DECRYPT = 2
OP_DIL_KEYGEN = 3
OP_DIL_SIGN   = 4
OP_DIL_VERIFY = 5

N = 256  # hệ số mỗi đa thức


class PQCAccel:
    """Driver cho Unified Kyber+Dilithium accelerator (AXI4-Lite)."""

    def __init__(self, bitfile_or_mmio=None, base_addr=None, addr_range=0x1000):
        """
        - Trên PYNQ: truyền đường dẫn .bit (cần .hwh cùng tên). Driver tự nạp
          Overlay và lấy MMIO của IP pqc.
        - Hoặc truyền sẵn một đối tượng MMIO (pynq.MMIO) qua `bitfile_or_mmio`.
        - Hoặc truyền base_addr để tự tạo MMIO.
        """
        self.mmio = None
        if bitfile_or_mmio is None and base_addr is not None:
            from pynq import MMIO
            self.mmio = MMIO(base_addr, addr_range)
        elif hasattr(bitfile_or_mmio, "read") and hasattr(bitfile_or_mmio, "write"):
            self.mmio = bitfile_or_mmio                      # đã là MMIO
        elif isinstance(bitfile_or_mmio, str):
            from pynq import Overlay
            self.ol = Overlay(bitfile_or_mmio)
            # tìm IP accelerator trong overlay (tên chứa 'pqc')
            ip_name = None
            for name in self.ol.ip_dict:
                if "pqc" in name.lower():
                    ip_name = name
                    break
            if ip_name is None:
                raise RuntimeError("Không tìm thấy IP pqc trong overlay: %s"
                                   % list(self.ol.ip_dict.keys()))
            self.mmio = getattr(self.ol, ip_name).mmio
        else:
            raise ValueError("Cần .bit, MMIO, hoặc base_addr")

    # ------------------- truy cập thanh ghi cấp thấp -------------------
    def _wr(self, off, val):  self.mmio.write(off, val & 0xFFFFFFFF)
    def _rd(self, off):       return self.mmio.read(off) & 0xFFFFFFFF

    def set_op(self, op):
        """Đặt OP_SEL (không START)."""
        self._wr(CTRL, (op & 0x7) << 4)

    def start(self, op):
        """Phát xung START với OP_SEL."""
        self._wr(CTRL, ((op & 0x7) << 4) | 0x1)

    def soft_reset(self):
        self._wr(CTRL, 0x100)

    def status(self):
        return self._rd(STATUS)

    def busy(self):  return bool(self.status() & 0x1)
    def done(self):  return bool(self.status() & 0x2)

    def wait_done(self, timeout_s=10.0, poll=0.0):
        t0 = time.time()
        while not (self.status() & 0x2):
            if time.time() - t0 > timeout_s:
                raise TimeoutError("PQC op timeout (status=0x%08x)" % self.status())
            if poll:
                time.sleep(poll)
        return self.status()

    # ------------------- seed / bộ nhớ đa thức -------------------
    def load_seed(self, words, base=0):
        """Nạp danh sách uint32 vào SEED bắt đầu từ địa chỉ `base`."""
        for i, w in enumerate(words):
            self._wr(SEED_ADDR, base + i)
            self._wr(SEED_DATA, w)

    def write_poly(self, slot, coeffs):
        """Ghi 256 hệ số (list uint, 23-bit) vào poly_ram slot."""
        assert len(coeffs) == N
        self._wr(MEM_ADDR, slot * N)            # MEM_ADDR tự tăng theo mỗi WDATA
        for c in coeffs:
            self._wr(MEM_WDATA, c & 0x7FFFFF)

    def read_poly(self, slot):
        """Đọc 256 hệ số từ poly_ram slot."""
        self._wr(MEM_ADDR, slot * N)            # MEM_ADDR tự tăng theo mỗi RDATA
        return [self._rd(MEM_RDATA) & 0x7FFFFF for _ in range(N)]

    def read_ctilde(self, nwords=12):
        """Đọc c_tilde (chữ ký Dilithium) — nwords x uint32."""
        out = []
        for i in range(nwords):
            self._wr(CTILDE_ADDR, i)
            out.append(self._rd(CTILDE_DATA))
        return out

    def hint_total(self):
        return (self.status() >> 8) & 0xFF

    # ==================== KYBER-768 ====================
    # slot layout keygen: s_hat 9..11, t_hat 15..17
    def kyber_keygen(self, seed_words):
        self.set_op(OP_KY_KEYGEN)
        self.load_seed(seed_words)                       # 8 words
        self.start(OP_KY_KEYGEN)
        self.wait_done()
        t_hat = [self.read_poly(15 + i) for i in range(3)]
        s_hat = [self.read_poly(9 + i) for i in range(3)]
        return t_hat, s_hat

    # encrypt: t_hat 16..18, msg slot24; out u 20..22, v 23
    def kyber_encrypt(self, t_hat, msg_poly, rho_words, rseed_words):
        self.set_op(OP_KY_ENCRYPT)
        for i in range(3):
            self.write_poly(16 + i, t_hat[i])
        self.write_poly(24, msg_poly)
        self.load_seed(rho_words,   base=0)              # rho  -> SEED 0..7
        self.load_seed(rseed_words, base=8)              # rseed-> SEED 8..15
        self.start(OP_KY_ENCRYPT)
        self.wait_done()
        u = [self.read_poly(20 + i) for i in range(3)]
        v = self.read_poly(23)
        return u, v

    # decrypt: s_hat 0..2, u 3..5, v 6; out m_poly slot9
    def kyber_decrypt(self, s_hat, u, v):
        self.set_op(OP_KY_DECRYPT)
        for i in range(3):
            self.write_poly(0 + i, s_hat[i])
        for i in range(3):
            self.write_poly(3 + i, u[i])
        self.write_poly(6, v)
        self.start(OP_KY_DECRYPT)
        self.wait_done()
        return self.read_poly(9)                         # m_poly

    @staticmethod
    def kyber_msg_decode(m_poly, q=3329):
        """Compress_1: m_poly(256) -> 32-byte message (list 32 uint8)."""
        bits = [((c * 2 + q // 2) // q) & 1 for c in m_poly]
        out = bytearray(32)
        for bi, b in enumerate(bits):
            out[bi // 8] |= b << (bi % 8)
        return bytes(out)

    # ==================== DILITHIUM-3 ====================
    # keygen: seed 8 words; out t1 slots 17..22
    def dil_keygen(self, seed_words):
        self.set_op(OP_DIL_KEYGEN)
        self.load_seed(seed_words)                       # 8 words
        self.start(OP_DIL_KEYGEN)
        self.wait_done()
        return [self.read_poly(17 + i) for i in range(6)]  # t1[0..5]

    # sign: s1 0..4, s2 5..10, t0 11..16; seed rho(0..7) K(8..15) rnd(16..23) mu(24..39)
    # out z slots 17..21, c_tilde (reg), hint_total (STATUS)
    def dil_sign(self, s1, s2, t0, rho_w, K_w, rnd_w, mu_w):
        self.set_op(OP_DIL_SIGN)
        for i in range(5): self.write_poly(0 + i, s1[i])
        for i in range(6): self.write_poly(5 + i, s2[i])
        for i in range(6): self.write_poly(11 + i, t0[i])
        self.load_seed(rho_w, base=0)
        self.load_seed(K_w,   base=8)
        self.load_seed(rnd_w, base=16)
        self.load_seed(mu_w,  base=24)
        self.start(OP_DIL_SIGN)
        st = self.wait_done()
        if not (st & 0x8):                               # sign_valid
            raise RuntimeError("Sign không hợp lệ (status=0x%08x)" % st)
        z = [self.read_poly(17 + i) for i in range(5)]
        c_tilde = self.read_ctilde(12)
        return z, c_tilde, self.hint_total()

    # verify: z 0..4, t1d 5..10, h 17..22; seed rho(0..7) mu(8..23) c_tilde(24..35)
    def dil_verify(self, z, t1d, h, rho_w, mu_w, ctilde_w):
        self.set_op(OP_DIL_VERIFY)
        for i in range(5): self.write_poly(0 + i, z[i])
        for i in range(6): self.write_poly(5 + i, t1d[i])
        for i in range(6): self.write_poly(17 + i, h[i])
        self.load_seed(rho_w,    base=0)
        self.load_seed(mu_w,     base=8)
        self.load_seed(ctilde_w, base=24)
        self.start(OP_DIL_VERIFY)
        st = self.wait_done()
        return bool(st & 0x4)                            # accept


if __name__ == "__main__":
    print("PQC accelerator driver (PYNQ). Nạp overlay rồi gọi các method kyber_*/dil_*.")
    print("Bản đồ thanh ghi: CTRL=0x00 STATUS=0x04 SEED=0x08/0x0C MEM=0x10/0x14/0x18 "
          "CTILDE=0x1C/0x20")
