# Học qua ví dụ — Mọi công thức & mọi file đều có ví dụ số cụ thể

> Tài liệu đồng hành với `CAM-NANG-HIEU-DU-AN.md`. Ở đây **mỗi công thức có một ví dụ chạy tay được**,
> và **mỗi file có ví dụ "đầu vào → đầu ra → đang làm bước nào"**. Tất cả số đều đã kiểm bằng Python.

---

## A. CÁC CÔNG THỨC — VÍ DỤ SỐ

### A.1 Nhân đa thức negacyclic (vành R_q)

Quy tắc: nhân bình thường, rồi **x^n = −1** (số hạng bậc ≥ n cuộn về đầu **và đổi dấu**).

**Ví dụ** (thu nhỏ: n=4, q=17), `a = 1 + 2x + 3x² + 4x³`, `b = 5 + 6x + 7x² + 8x³`:

Nhân trường học cho bậc tới 6. Gộp theo quy tắc x⁴=−1 (nên x⁴→−1, x⁵→−x, x⁶→−x²):
```
hệ số bậc 0: a0b0 − (các bậc 4,5,6 cuộn về)  ...
Kết quả: a·b mod(x⁴+1) mod 17 = (12, 15, 2, 9)
            tức 12 + 15x + 2x² + 9x³
```
→ Đây là phép mà **toàn bộ dự án phải tính thật nhiều lần**. Làm thẳng tốn O(n²). NTT làm nhanh hơn.

### A.2 NTT và nhân nhanh (ví dụ khớp hoàn toàn với A.1)

Chọn căn đơn vị `ψ = 9` (vì `9⁴ ≡ −1 mod 17`, đúng cho negacyclic). Với cùng a, b ở trên:
```
NTT(a) = (16, 11, 13, 15)        NTT(b) = (15, 8, 7, 7)
nhân từng điểm (pointwise):  (16·15, 11·8, 13·7, 15·7) mod 17 = (2, 3, 6, 3)
INTT(2,3,6,3) = (12, 15, 2, 9)   ✔ KHỚP với A.1
```
**Bài học:** `a·b = INTT( NTT(a) ⊙ NTT(b) )`. Phép nhân đa thức (khó) biến thành **nhân từng số** (dễ).
Đây là lý do NTT là trái tim của dự án. (Kyber: do NTT "không đầy đủ", bước ⊙ là **basemul** nhân cặp
bậc-1 thay vì nhân 1 số.)

### A.3 Butterfly (một bước của NTT)

Công thức CT (dùng trong NTT thuận): `a' = a + ζ·b`, `b' = a − ζ·b` (mod q).

**Ví dụ** (q=17): a=3, b=5, ζ=9:
```
a' = 3 + 9·5 = 48 ≡ 14 (mod 17)
b' = 3 − 9·5 = −42 ≡ 9 (mod 17)
```
NTT = lặp butterfly này qua các tầng (Kyber 7 tầng, Dilithium 8 tầng). GS butterfly (cho INTT) thì
ngược: `a' = a+b`, `b' = ζ·(a−b)`.

### A.4 Montgomery reduction (rút gọn nhanh, miền Montgomery)

Mục đích: tính `a·b·R⁻¹ mod q` **không dùng phép chia** (R=2^16 cho Kyber). Phần cứng trả về **dạng có
tâm (centered)** trong (−q, q) — vẫn **đúng giá trị mod q**.

**Ví dụ** (Kyber q=3329): `montgomery_reduce(35)`:
```
kết quả phần cứng = −743
kiểm: 35·2⁻¹⁶ mod 3329 = 2586 ;  và −743 + 3329 = 2586  ✔ (cùng giá trị mod q)
```
**Ví dụ fqmul** (nhân rồi Montgomery): `fqmul(2345, 17) = −711`, tương đương `2345·17·2⁻¹⁶ mod 3329 =
2618` (vì −711+3329=2618). → Twiddle được lưu **sẵn ở miền Montgomery** để sau khi `fqmul` ra đúng
giá trị chuẩn.

**Điểm dễ nhầm:** đừng hoảng khi thấy số âm — `−743` và `2586` là **cùng một phần tử** của Z_q.

### A.5 Barrett reduction

Xấp xỉ phép chia bằng nhân hằng số + dịch bit, trả về **đại diện có tâm** trong [−(q−1)/2, (q−1)/2].

**Ví dụ** (Kyber): `barrett_reduce(5000) = −1658`. Kiểm: `5000 mod 3329 = 1671`, và `1671 − 3329 =
−1658` ✔. Dùng khi đưa int16 Kyber về mod q (ví dụ sau INTT).

### A.6 SHAKE (hàm băm đầu ra mở rộng)

Nhập seed, vắt ra bao nhiêu byte tùy ý; **luồng liên tục** (vắt 16 byte thì 8 byte đầu y hệt khi vắt 8).

**Ví dụ**: `SHAKE256(01 02 03)`:
```
8 byte đầu : aa79c890c9483a63
16 byte    : aa79c890c9483a63 6a64ee064ba0d6e7   ← 8 byte đầu giống hệt
```
→ Vì "liên tục" nên khi sampler cần thêm byte, chỉ việc "vắt tiếp" mà không phá phần đã có. Đây là cơ
sở để `expand_mask`/`sample_in_ball` lấy byte dần dần.

### A.7 Lấy mẫu — biến byte thành hệ số

**(a) Rejection uniform (A của Dilithium):** 3 byte → số 23 bit; nhận nếu < q=8380417.
```
bytes (0x11,0x22,0x33): z = 0x11 | 0x22<<8 | (0x33&0x7F)<<16 = 3 351 057 < q → NHẬN
bytes (0xFF,0xFF,0x7F): z = 8 388 607 ≥ q                    → LOẠI (lấy 3 byte kế)
```

**(b) CBD η=2 (bí mật Kyber):** đếm bit 1 hai nhóm 2 bit rồi trừ.
```
byte 0b1011: nhóm thấp 11 → popcount=2 ; nhóm cao 10 → popcount=1 ; hệ số = 2−1 = +1
```
→ Ra số **nhỏ quanh 0** (phân bố nhị thức có tâm) — đúng yêu cầu "bí mật nhỏ".

**(c) ExpandMask (mặt nạ y, Dilithium Sign):** 20 bit raw → `coeff = γ1 − raw` (γ1 = 2¹⁹ = 524288).
```
raw = 0        → coeff = 524288
raw = 100      → coeff = 524188
raw = 524288   → coeff = 0
raw = 524293   → coeff = −5
raw = 1048575  → coeff = −524287   (toàn khoảng [−(γ1−1), γ1])
```

**(d) SampleInBall (thách thức c):** tạo đa thức có đúng τ hệ số ±1, còn lại 0, bằng tráo Fisher–Yates.
Ví dụ thu nhỏ (τ=3, N=8), từ một luồng byte:
```
i=5 chọn j=5, sign=1 → c = [0,0,0,0,0,−1,0,0]
i=6 chọn j=2, sign=0 → c = [0,0,+1,0,0,−1,0,0]
i=7 chọn j=6, sign=1 → c = [0,0,+1,0,0,−1,−1,0]
kết quả c = [0,0,1,0,0,−1,−1,0]   (đúng 3 hệ số khác 0, mỗi cái ±1)
```
(Thật: τ=49, N=256.)

### A.8 Power2Round (tách t = t1·2^d + t0), Dilithium d=13

Chia mỗi hệ số thành "phần cao" t1 (10 bit, công khai) và "phần thấp có tâm" t0 (giấu đi).
```
r = 100     → t1=0,  t0=100     (0·8192+100 = 100 ✔)
r = 8191    → t1=1,  t0=−1      (1·8192−1 = 8191 ✔)   ← làm tròn: vì t0 phải có tâm
r = 8192    → t1=1,  t0=0
r = 3965261 → t1=484, t0=333    (484·8192+333 = 3965261 ✔)
```
→ Dùng trong KeyGen để công khai t1 (gọn) và giữ t0 bí mật.

### A.9 Decompose / HighBits / LowBits, γ2 = (q−1)/32 = 261888

Tách `a = HighBits·2γ2 + LowBits`, LowBits có tâm trong (−γ2, γ2].
```
a = 300000   → HighBits=1,  LowBits=−223776   (1·523776 − 223776 = 300000 ✔)
a = 8000000  → HighBits=15, LowBits=143360    (15·523776 + 143360 = 8000000 ✔)
a = 0        → HighBits=0,  LowBits=0
```
→ `w1 = HighBits(w)` là thứ được băm thành c_tilde trong Sign. **HighBits chỉ có 16 mức (0..15)** → gói
4 bit/hệ số.

### A.10 MakeHint / UseHint (gợi ý sửa phần cao)

`MakeHint` báo "việc cộng thêm ct0 có làm đổi HighBits không"; `UseHint` dùng bit đó để khôi phục
đúng HighBits ở phía Verify.

**Ví dụ**: w = 262000 → HighBits = 1, LowBits = −261776.
```
UseHint(w, hint=0) = 1     (không sửa → giữ HighBits)
UseHint(w, hint=1) = 0     (hint=1 và LowBits<0 → HighBits − 1 = 0)
```
→ Chính vì hint=1 mà Verify ra đúng w1 dù không biết t0 đầy đủ. (Bug "sai dấu MakeHint" tôi đã sửa
nằm đúng ở chỗ ±ct0 này.)

---

## B. TỪNG FILE — VÍ DỤ "ĐẦU VÀO → ĐẦU RA → BƯỚC NÀO"

Với mỗi file: *cho nó cái gì → nó trả cái gì → tương ứng bước nào của thuật toán.*

### Khối NTT (rtl/ntt/)
- **`butterfly.v`** — vào: (a, b, ζ, mode); ra: (a+ζb, a−ζb) mod q. *Ví dụ A.3.* → **một ô** trong lưới
  NTT. Là viên gạch nhỏ nhất.
- **`ntt_core.v`** — vào: 256 hệ số + chọn phép (NTT/INTT/PMUL/BASEMUL/FMUL); ra: 256 hệ số đã biến
  đổi. *Ví dụ: nạp a=(1,2,3,4,...), chọn NTT → ra NTT(a) như A.2.* → **cả bước NTT/INTT** trong mọi
  thuật toán (ví dụ "NTT(s1)" ở Dilithium KeyGen).
- **`twiddle_rom.v`** — vào: địa chỉ k + mode; ra: ζ_k (miền Montgomery). *Ví dụ: addr=1, mode=Dilithium
  → ra 25847.* → cung cấp **ζ** cho butterfly ở mỗi tầng.
- **`mont_mul.v`** — vào: (a, b); ra: a·b·R⁻¹ mod q. *Ví dụ A.4.* → phép nhân lõi bên trong butterfly.

### Khối Keccak (rtl/keccak/)
- **`keccak_round.v`** — vào: state 1600 bit; ra: state sau 1 vòng θρπχι. → 1/24 của một hoán vị.
- **`keccak_top.v`** — vào: (seed qua cổng absorb, chọn SHAKE128/256...); ra: luồng byte (cổng squeeze).
  *Ví dụ A.6: absorb 01 02 03 → squeeze ra aa79c890...* → **mọi bước băm/sinh ngẫu nhiên** (sinh A, μ,
  c_tilde, ρ''...).

### Khối lấy mẫu (rtl/sample/)
- **`rej_uniform.v`** — vào: luồng byte; ra: 256 hệ số đều [0,q). *Ví dụ A.7(a).* → bước **ExpandA**
  (sinh ma trận A của Dilithium).
- **`cbd_sampler.v`** — vào: luồng byte; ra: 256 hệ số nhỏ. *Ví dụ A.7(b).* → sinh **bí mật/nhiễu Kyber**.
- **`rej_bounded.v`** — tương tự, ra hệ số trong [−η,η]. → sinh **s1, s2** của Dilithium.
- **`kyber_parse.v`** — như rej_uniform nhưng 12 bit. → sinh **A của Kyber**.
- **`expand_mask.v`** — vào: luồng byte; ra: 256 hệ số mặt nạ. *Ví dụ A.7(c).* → sinh **y** (Dilithium Sign).
- **`sample_in_ball.v`** — vào: luồng byte (seed=c_tilde); ra: đa thức c (τ hệ số ±1). *Ví dụ A.7(d).*
  → sinh **thách thức c** (Dilithium Sign & Verify).

### Số học & bộ nhớ (rtl/arith/, rtl/mem/)
- **`poly_ram.v`** — vào: (địa chỉ = slot·256 + idx, data, we); ra: data (trễ **1 chu kỳ**). *Ví dụ: ghi
  slot 17 idx 0 = 12345, chu kỳ sau đọc lại = 12345.* → **bộ nhớ chứa mọi đa thức trung gian**. (Độ trễ
  1 chu kỳ là nguồn của nhiều bug RWAIT.)
- **`poly_alu.v`** — vào: (slot_a, slot_b, phép ADD/SUB/COPY/NEG); ra: ghi slot_dst. *Ví dụ: w = w +
  tmp.* → các bước **cộng/trừ đa thức** (vd "+ s2", "w − cs2").
- **`dil_round.v`** — vào: hệ số + mode; ra: Power2Round/Decompose/HighBits/.../UseHint. *Ví dụ A.8–A.10.*
  → mọi phép **làm tròn** của Dilithium.

### Codec (rtl/codec/)
- **`kyber_compress.v`** — vào: hệ số + d; ra: giá trị nén d bit (và ngược lại). → **nén bản mã Kyber**.
- **`dil_codec.v`, `bit_pack.v`, `bit_unpack.v`** — đóng/mở gói hệ số thành chuỗi bit. *Ví dụ: 8 hệ số
  4-bit → 1 word 32-bit.* → **mã hóa khóa/chữ ký** (vd gói w1 thành byte trước khi băm).

### Điều khiển (rtl/ctrl/) — "nhạc trưởng"
- **`ntt_ram_bridge.v`** — vào: lệnh LOAD/STORE + slot; ra: chuyển dữ liệu Poly RAM ↔ NTT core + rút gọn
  mod q. *Ví dụ: LOAD slot 5 (int) → nạp vào NTT core (đã reduce về mod q).* → "băng chuyền" giữa bộ nhớ
  và máy NTT.
- **`kyber_keygen_ctrl.v`** — điều phối: hash → GenA → GenSE → NTT → tính t̂. → **cả Kyber KeyGen** (Phần
  5). *Ví dụ kết quả: nạp seed 32 byte, chạy ~52.600 chu kỳ, đọc ra t̂ khớp golden.*
- **`dil_sign_ctrl.v`** (lớn nhất) — điều phối toàn bộ 8 pha + **vòng lặp rejection**: P0 pre-NTT → P1
  ExpandMask(y) → P2 w=A·y → P3 HighBits→c_tilde → P4 SampleInBall → P5 z=y+cs1 (+kiểm norm) → P6 r0
  (+kiểm) → P7 ct0+MakeHint (+kiểm). *Ví dụ: 1 vòng ~250.000 chu kỳ, ra (c_tilde, z, h) khớp golden.*
- **`dil_verify_ctrl.v`** — P0 SampleInBall(c) → P1/P2 NTT(z)/NTT(t1·2^d) → P3 A·z − c·t1·2^d → INTT →
  P4 UseHint → P5 băm ra c_tilde' → P6 so sánh. *Ví dụ: chữ ký hợp lệ → accept=1; lật 1 bit → accept=0.*

### Tích hợp (rtl/top/)
- **`unified_top.v`** — gắn mọi khối, phơi cổng điều khiển, mux Poly RAM. *Ví dụ: FSM ra lệnh "NTT slot
  3" → unified_top định tuyến tới ntt_core và trả ntt_done.* → **thân xác** mà mọi FSM điều khiển.

---

## C. GHÉP LẠI — MỘT VÒNG DILITHIUM SIGN "KỂ BẰNG VÍ DỤ"

Để thấy các file phối hợp thế nào, đây là 1 vòng Sign (số minh họa):
```
1. keccak_top: ρ'' = SHAKE256(K‖rnd‖μ)                         [file keccak_top]
2. expand_mask: y = ExpandMask(ρ'', nonce)  (vd y[0][0]=524188) [expand_mask + keccak_top]
3. ntt_core: NTT(y);  rej_uniform: A; ntt_core PMUL + poly_alu: w = A·y   [ntt_core, rej_uniform, poly_alu, bridge]
4. dil_round(HighBits)+bit_pack: w1;  keccak_top: c_tilde = H(μ‖w1)        [dil_round, keccak_top]
5. sample_in_ball: c = SampleInBall(c_tilde);  ntt_core: ĉ = NTT(c)        [sample_in_ball, ntt_core]
6. ntt_core PMUL + poly_alu: z = y + c·s1                                   [ntt_core, poly_alu]
7. dil_round(LowBits) + kiểm ‖z‖,‖r0‖,‖ct0‖: nếu trượt → quay lại bước 2    [dil_round, dil_sign_ctrl]
8. dil_round(MakeHint): h ;  xuất chữ ký (c_tilde, z, h)                    [dil_round]
```
Tất cả do **`dil_sign_ctrl.v`** điều phối, chạy trên **`unified_top.v`**, số liệu nằm trong
**`poly_ram.v`**, đối chiếu với **golden model** `gen_dil_sign_vectors.py`.

---

### Cách dùng tài liệu này
Đọc song song với `CAM-NANG-HIEU-DU-AN.md`: cẩm nang cho **lý thuyết**, tài liệu này cho **ví dụ số**.
Khi mở một file RTL, tra mục B để biết "file này ăn gì / nhả gì / là bước nào", rồi tra mục A để xem
công thức nó hiện thực chạy ra số thế nào.
