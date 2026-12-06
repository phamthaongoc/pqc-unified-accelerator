# Cẩm nang hiểu dự án — Unified Kyber + Dilithium Accelerator trên FPGA

> Tài liệu học toàn diện: lý thuyết thuật toán → nền toán học → kiến trúc phần cứng → trình tự
> hiện thực → từng file làm gì + cần kiến thức gì. Đọc từ trên xuống; mỗi phần xây trên phần trước.

---

## Phần 0. Cách đọc tài liệu này

Dự án có 3 tầng kiến thức, học theo thứ tự:

1. **Tầng toán học / thuật toán** (Phần 1–6): mật mã hậu lượng tử, vành đa thức, NTT, hàm băm,
   lấy mẫu, và 2 thuật toán Kyber + Dilithium. Đây là "nội dung" mà phần cứng phải tính đúng.
2. **Tầng kiến trúc phần cứng** (Phần 7–8): biến thuật toán thành mạch — datapath dùng chung,
   máy trạng thái điều khiển (FSM), bộ nhớ, bắt tay (handshake).
3. **Tầng phương pháp & kỹ thuật** (Phần 9–12): cách verify bit-exact bằng golden model, trình tự
   hiện thực, bản đồ file, và các bug điển hình (học từ lỗi là cách hiểu sâu nhất).

Mẹo học: với mỗi khối, luôn tự hỏi 3 câu — (a) **nó tính cái gì** (toán), (b) **tính bằng mạch
nào** (kiến trúc), (c) **làm sao biết nó đúng** (verify).

---

## Phần 1. Bức tranh lớn — dự án làm gì và tại sao

### 1.1 Mật mã hậu lượng tử (PQC) là gì
Mật mã khóa công khai hiện nay (RSA, ECC) dựa vào các bài toán khó như **phân tích thừa số** hay
**logarit rời rạc**. Máy tính lượng tử đủ lớn (chạy thuật toán Shor) sẽ **giải được** các bài toán
này → phá vỡ RSA/ECC. **PQC (Post-Quantum Cryptography)** là các hệ mật dựa trên bài toán khác mà
máy lượng tử **cũng không giải nhanh được**. NIST đã chuẩn hóa (2024):
- **ML-KEM (FIPS 203)** — tên cũ **Kyber** — dùng để **trao đổi khóa** (KEM = Key Encapsulation).
- **ML-DSA (FIPS 204)** — tên cũ **Dilithium** — dùng để **ký số** (Digital Signature).

Cả hai dựa trên bài toán **lattice (dàn)**: cụ thể là "Module Learning With Errors (MLWE)" —
đại khái: cho `A` và `t = A·s + e` (với `s`, `e` nhỏ), rất khó tìm lại `s`. "Nhỏ" + "nhiễu e"
là chìa khóa an toàn.

### 1.2 Tại sao làm trên FPGA
Kyber/Dilithium chạy được bằng phần mềm, nhưng trên thiết bị biên (edge: IoT, thẻ thông minh, ô tô)
cần **nhanh + tiết kiệm năng lượng + chống tấn công side-channel**. Một **accelerator phần cứng**
(mạch chuyên dụng trên FPGA) làm các phép nặng (NTT, SHAKE) nhanh hơn CPU nhiều lần. FPGA cho phép
tùy biến, cập nhật thuật toán — hợp với PQC còn mới.

### 1.3 Tại sao "unified" (hợp nhất)
Kyber và Dilithium **chia sẻ rất nhiều khối**: đều dùng **NTT** (nhân đa thức nhanh) và **SHAKE/
Keccak** (sinh số ngẫu nhiên giả + băm). Thay vì làm 2 lõi riêng tốn tài nguyên, dự án làm **một
datapath dùng chung** phục vụ cả hai (chỉ đổi `mode` và hằng số). Đây chính là **đóng góp mới** của
đồ án: một accelerator gọn, chạy cả KEM lẫn chữ ký số, trên board edge **Kria KV260**.

**Trạng thái hiện tại:** đã hiện thực + verify bit-exact (mô phỏng) toàn bộ thuật toán — Kyber
(KeyGen/Encrypt/Decrypt) và Dilithium (KeyGen/Sign/Verify). Còn lại: đưa lên phần cứng thật (giao
tiếp AXI, bitstream, đo tài nguyên).

---

## Phần 2. Nền tảng toán học (kiến thức cốt lõi nhất)

Đây là phần **quan trọng nhất** để hiểu dự án. Nắm chắc phần này thì mọi file RTL đều sáng.

### 2.1 Vành đa thức R_q = Z_q[x] / (x^n + 1)

Mọi "số" trong Kyber/Dilithium thực ra là **đa thức 256 hệ số** (n = 256), mỗi hệ số lấy modulo một
số nguyên tố `q`:
- Kyber: `q = 3329` (12 bit).
- Dilithium: `q = 8380417 = 2^23 − 2^13 + 1` (23 bit).

Ta làm việc trong vành `R_q = Z_q[x]/(x^n + 1)`: đa thức bậc < 256, hệ số trong `[0, q)`, và khi nhân
hai đa thức thì rút gọn theo quy tắc **`x^256 = −1`** (gọi là **negacyclic** — vòng âm). Nghĩa là
số hạng nào có bậc ≥ 256 thì "cuộn vòng" về đầu **và đổi dấu**.

Ví dụ trực giác: nhân thường cho ra bậc tới 510; với x^256 = −1, số hạng bậc 256+k trở thành −(bậc k).

Một **vector** đa thức (ví dụ `s1` gồm 5 đa thức) và **ma trận** đa thức (`A` kích thước k×l) là các
đối tượng chính. "Module" trong MLWE nghĩa là ta làm đại số tuyến tính **trên vành đa thức** này.

### 2.2 Bài toán tốn kém: nhân đa thức

Nhân hai đa thức 256 hệ số bằng cách "trường học" (schoolbook) tốn **O(n²) = 65536 phép nhân** cho
mỗi tích. Kyber/Dilithium nhân đa thức **rất nhiều lần** (ma trận × vector). Đây là nút cổ chai →
cần cách nhanh hơn. Đó là lý do có **NTT**.

### 2.3 NTT — Number Theoretic Transform (trái tim của dự án)

**Ý tưởng:** giống FFT nhưng làm trên số nguyên modulo q (không dùng số phức). NTT biến đa thức sang
"miền tần số" (miền NTT), ở đó **nhân đa thức trở thành nhân từng điểm (pointwise)** — chỉ O(n) thay
vì O(n²). Quy trình nhân nhanh:

```
c = a · b   ⟺   c = INTT( NTT(a) ⊙ NTT(b) )
```
- `NTT`: biến đổi thuận, O(n log n).
- `⊙`: nhân từng hệ số, O(n).
- `INTT`: biến đổi nghịch, O(n log n).

**Tại sao chạy được:** NTT dựa trên **căn đơn vị bậc n của q** — một số `ζ` (zeta) sao cho `ζ^n ≡ 1
(mod q)`. Để dùng cho vành negacyclic (x^n+1), cần căn bậc **2n**. Điều kiện tồn tại: `q ≡ 1 (mod
2n)`. Chính vì vậy q của Kyber/Dilithium được chọn đặc biệt (3329 và 8380417 đều thỏa).

**Cấu trúc tính (Cooley–Tukey butterfly):** NTT làm theo **tầng (layer)**. Mỗi tầng ghép đôi hệ số và
làm một phép "con bướm" (butterfly):
```
CT butterfly (NTT thuận):  a' = a + ζ·b ;  b' = a − ζ·b   (mod q)
GS butterfly (INTT nghịch): a' = a + b   ;  b' = ζ·(a − b) (mod q)   (Gentleman–Sande)
```
Lặp qua log₂(n) tầng là xong. Các giá trị `ζ` ở mỗi vị trí gọi là **twiddle factor**, nạp sẵn trong
một **ROM** (bảng tra).

### 2.4 Khác biệt Kyber vs Dilithium NTT (điểm hay bị nhầm)

- **Dilithium — NTT "đầy đủ" (complete):** q có căn bậc 512, nên x^256+1 tách **hết** thành 256 thừa
  số bậc 1 → sau NTT mỗi "điểm" là 1 số, nhân là **pointwise** thuần. **8 tầng** butterfly.
- **Kyber — NTT "không đầy đủ" (incomplete):** q=3329 chỉ có căn bậc 256 (không có bậc 512), nên
  x^256+1 chỉ tách tới **128 thừa số bậc 2**. Sau NTT, "điểm" là **cặp hệ số bậc 1**, và nhân hai
  điểm là nhân 2 đa thức bậc 1 (gọi là **basemul**). **7 tầng** butterfly + bước basemul riêng.

→ Vì vậy trong RTL có `mode` để chọn Kyber (7 tầng, basemul) hay Dilithium (8 tầng, pointwise), và
2 bảng twiddle khác nhau.

### 2.5 Rút gọn modulo nhanh: Montgomery & Barrett

Sau mỗi phép nhân, kết quả có thể lớn, phải **rút gọn về mod q**. Chia lấy dư trực tiếp rất đắt trên
phần cứng. Hai kỹ thuật thay thế:
- **Montgomery reduction:** làm việc trong "miền Montgomery" (mỗi số nhân sẵn `R = 2^16` cho Kyber
  hoặc `2^32` cho Dilithium). Phép rút gọn chỉ còn nhân + dịch bit, không chia. Các bảng twiddle
  được lưu **ở miền Montgomery** để khớp.
- **Barrett reduction:** xấp xỉ phép chia bằng nhân với hằng số tính trước + dịch bit. Dùng ở vài
  chỗ (ví dụ đưa int16 Kyber về mod q).

Kiến thức cần: số học **số nguyên có dấu bù-2 (two's complement)**, **dịch phải số học**, và hiểu
rằng phần cứng phải khớp **từng bit** với cách C tham chiếu làm (nên golden model Python mô phỏng
đúng kiểu int16/int32/int64 của C).

---

## Phần 3. Hàm băm SHAKE / Keccak

Kyber/Dilithium dùng họ hàm **Keccak** (nền của SHA-3) cho mọi thứ "ngẫu nhiên":
- **SHAKE-128 / SHAKE-256**: hàm "đầu ra mở rộng" (XOF) — nhập seed, **vắt ra bao nhiêu byte tùy ý**.
  Dùng để sinh ma trận A, sinh bí mật, sinh mặt nạ...
- **SHA3-256 / SHA3-512**: băm độ dài cố định — dùng tính các giá trị tr, mu, c_tilde...

**Cơ chế (sponge):** có một "bể trạng thái" 1600 bit (ma trận 5×5 lane, mỗi lane 64 bit). Hai pha:
- **Absorb (hấp thụ):** XOR dữ liệu vào state theo từng khối `rate` byte (SHAKE-128: 168B;
  SHAKE-256: 136B), xen giữa là hoán vị **Keccak-f[1600]** (24 vòng, mỗi vòng 5 bước θ, ρ, π, χ, ι).
- **Squeeze (vắt):** đọc ra `rate` byte mỗi lần, lại hoán vị nếu cần thêm.

Kiến thức cần: thao tác bit (XOR, xoay bit — rotation), đọc đặc tả FIPS 202, và hiểu **pad10*1** +
byte phân tách miền (0x1F cho SHAKE). Trong RTL, khối Keccak có cổng **absorb** (nạp) và **squeeze**
(vắt) với tín hiệu bắt tay; điểm "bẫy" là `busy` của Keccak **còn bật suốt cả pha squeeze**.

---

## Phần 4. Lấy mẫu (sampling) — biến byte ngẫu nhiên thành đa thức

Đầu ra SHAKE là luồng byte đều. Cần biến nó thành các đa thức có **phân bố đúng**:
- **Rejection uniform (RejNTTPoly):** lấy 3 byte → số 23 bit; **nhận** nếu < q, **loại** nếu ≥ q.
  Dùng sinh ma trận A của Dilithium (hệ số đều trong [0,q)). (Kyber dùng `kyber_parse` tương tự, 12 bit.)
- **CBD (Centered Binomial Distribution):** đếm số bit 1 ở hai nhóm η bit rồi trừ nhau → số nhỏ quanh
  0. Dùng sinh bí mật/nhiễu của Kyber (η=2/3).
- **Rejection bounded (RejBoundedPoly):** lấy nửa-byte (nibble), nhận nếu < 2η+1, hệ số = η − z.
  Dùng sinh bí mật s1,s2 của Dilithium (η=4).
- **ExpandMask:** cho Dilithium Sign — trích **20 bit/hệ số** từ luồng, map về khoảng
  [−(γ1−1), γ1]. Sinh mặt nạ y.
- **SampleInBall:** cho Dilithium — sinh đa thức "thách thức" c có **đúng τ=49 hệ số ±1**, còn lại 0,
  bằng thuật toán tráo Fisher–Yates.

Kiến thức cần: hiểu **tại sao phải rejection** (để phân bố đúng/đều, an toàn), cách ghép bit từ luồng
byte (little-endian, thanh ghi dịch), và **bắt tay luồng** giữa Keccak (nguồn) và sampler (tiêu thụ).

---

## Phần 5. Thuật toán Kyber (ML-KEM) — chi tiết

Kyber-768 (tham số: n=256, k=3, q=3329, η1=η2=2, du=10, dv=4). Là **KEM** = cơ chế đóng gói khóa.
Gồm 3 thao tác:

### KeyGen (sinh khóa)
1. Từ seed, băm (SHAKE) ra `(ρ, σ)`.
2. Sinh ma trận công khai **Â = ExpandA(ρ)** (k×k, đã ở miền NTT).
3. Sinh bí mật **s** và nhiễu **e** bằng CBD (từ σ).
4. **ŝ = NTT(s)**, ê = NTT(e).
5. **t̂ = Â∘ŝ + ê**. Khóa công khai `pk = (t̂, ρ)`, khóa bí mật `sk = ŝ`.

### Encrypt (mã hóa — đóng gói)
Nhập pk và thông điệp m (32 byte):
1. Sinh `r, e1, e2` (CBD). `r̂ = NTT(r)`.
2. **u = INTT(Âᵀ∘r̂) + e1** ; **v = INTT(t̂∘r̂) + e2 + Decompress(m)**.
3. Nén (Compress) u, v → bản mã `ct`.

### Decrypt (giải mã — mở gói)
1. Giải nén u, v. `û = NTT(u)`.
2. **m' = Compress( v − INTT(ŝ∘û) )** → lấy lại thông điệp.

**Trực giác an toàn:** `t = A·s + e` giấu `s` trong nhiễu; chỉ người có `s` mới khử được nhiễu để lấy
lại m. Nén/giải-nén (Compress d-bit) để bản mã gọn, chấp nhận sai số nhỏ (vẫn giải đúng nhờ nhiễu bé).

Kiến thức cần: đại số tuyến tính trên vành, miền NTT/chuẩn, và **mã hóa/nén bit** (Compress d=1,4,5,
10,11; bit-packing).

---

## Phần 6. Thuật toán Dilithium (ML-DSA) — chi tiết

Dilithium-3 / ML-DSA-65 (n=256, **k=6, l=5**, q=8380417, η=4, τ=49, γ1=2^19, γ2=(q−1)/32=261888,
β=τ·η=196, ω=55, d=13). Là **chữ ký số**. Khó hơn Kyber vì có **vòng lặp rejection** và nhiều phép
làm tròn (rounding).

### KeyGen
1. Băm seed → `(ρ, ρ', K)`.
2. **Â = ExpandA(ρ)** (k×l). Sinh bí mật **s1** (l đa thức), **s2** (k đa thức) bằng RejBounded.
3. **t = INTT(Â∘NTT(s1)) + s2**.
4. **Power2Round(t, d)** tách `t = t1·2^d + t0`. Công khai `pk=(ρ, t1)`, bí mật gồm s1,s2,t0,K.

### Sign (ký) — có vòng lặp rejection
Nhập bí mật và `μ = H(tr || M)` (tr = băm pk, M = thông điệp):
1. `ρ'' = H(K || rnd || μ)`. Đặt bộ đếm `κ = 0`.
2. **Lặp:**
   a. **y = ExpandMask(ρ'', κ)** — mặt nạ ngẫu nhiên (l đa thức).
   b. **w = INTT(Â∘NTT(y))**. Tách **w1 = HighBits(w)** (phần cao), w0 = LowBits.
   c. **c̃ = H(μ || w1Encode(w1))** (48 byte). **c = SampleInBall(c̃)**. `ĉ = NTT(c)`.
   d. **z = y + INTT(ĉ∘NTT(s1))**. Kiểm **‖z‖∞ < γ1−β**? Nếu trượt → κ+=l, lặp lại.
   e. r0 = LowBits(w − c·s2). Kiểm **‖r0‖∞ < γ2−β**? trượt → lặp.
   f. ct0 = c·t0. Kiểm **‖ct0‖∞ < γ2**? trượt → lặp.
   g. **h = MakeHint(−ct0, w − c·s2 + ct0)**. Kiểm **số bit hint ≤ ω**? trượt → lặp.
   Đạt hết → chữ ký `σ = (c̃, z, h)`.

**Tại sao rejection:** z phải "nhỏ" và không lộ bí mật; nếu z rơi ra ngoài biên an toàn thì **bỏ,
thử y khác**. Trung bình ~4 lần lặp. Đây là lý do Sign phức tạp và tốn thời gian debug nhất.
**Hint h** là "gợi ý" nhỏ giúp người verify khôi phục đúng w1 mà không cần t0 đầy đủ.

### Verify (kiểm chứng) — không có vòng lặp
Nhập pk=(ρ,t1), M, σ=(c̃, z, h):
1. **Â = ExpandA(ρ)**. `μ = H(H(pk) || M)`. `c = SampleInBall(c̃)`.
2. **w' = INTT(Â∘NTT(z) − ĉ∘NTT(t1·2^d))**.
3. **w1' = UseHint(h, w')**. **c̃' = H(μ || w1Encode(w1'))**.
4. **Chấp nhận ⟺ c̃' == c̃** (và ‖z‖ hợp lệ, số hint ≤ ω).

**Trực giác:** người ký chứng minh biết s1,s2 mà không lộ chúng; verify tái dựng w1 từ z và pk, nếu
băm ra đúng c̃ thì chữ ký hợp lệ. Hint sửa sai lệch phần thấp do t0 bị giấu.

Kiến thức cần: **Power2Round / Decompose / HighBits / LowBits / MakeHint / UseHint** (các phép làm
tròn modulo — đây là phần tinh tế, dễ sai ở biên), và chuẩn ∞ (giá trị tuyệt đối lớn nhất của hệ số
ở dạng "có tâm" centered).

---

## Phần 7. Kiến trúc phần cứng tổng thể

Triết lý: **một datapath dùng chung + nhiều máy trạng thái điều khiển (control FSM)**.

```
                 ┌───────────────── unified_top (DATAPATH) ─────────────────┐
  Control FSM →  │  Keccak/SHAKE   Samplers   NTT core   Poly ALU   Rounding │
  (mỗi thuật     │       │            │          │   ▲       │          │    │
   toán 1 FSM)   │       └────────────┴──────────┴───┴───────┴──────────┘    │
                 │                   Poly RAM (BRAM) 32 slot × 256 × 23-bit   │
                 │                   NTT–RAM Bridge (chuyển dữ liệu)          │
                 └──────────────────────────────────────────────────────────┘
```

- **Datapath (`unified_top`)**: chứa tất cả khối tính toán + bộ nhớ, **phơi ra các cổng điều khiển**
  (keccak_*, sample_*, ntt_*, alu_*, round_*, brg_*, ram_*). Nó **không tự chạy thuật toán** — chỉ
  thực hiện lệnh đơn lẻ.
- **Control FSM** (một cho mỗi thao tác: kyber_keygen, kyber_encrypt, ..., dil_sign, dil_verify):
  là "nhạc trưởng" — ra lệnh từng bước cho datapath theo đúng trình tự thuật toán. FSM **nằm riêng**,
  được nối với datapath trong testbench (và sau này qua lớp AXI).
- **Poly RAM**: BRAM hai cổng (dual-port), 32 "slot", mỗi slot chứa 1 đa thức (256 hệ số × 23 bit).
  Các đa thức trung gian (s1, A, w, z...) sống ở đây, được tham chiếu bằng **số slot**.
- **NTT–RAM Bridge**: "người chuyển phát" dữ liệu giữa Poly RAM (23 bit) và thanh ghi của NTT core
  (32 bit), kèm việc rút gọn mod q khi cần.

**Vì sao thiết kế thế này:** tái dùng tối đa (NTT, Keccak dùng cho cả Kyber lẫn Dilithium và cho mọi
thao tác), tiết kiệm tài nguyên FPGA, và tách bạch "tính" (datapath) khỏi "điều phối" (FSM) cho dễ
verify từng phần.

Kiến thức cần cho tầng này: **thiết kế RTL Verilog** (always block, FSM hai khối: thanh ghi trạng
thái + logic chuyển trạng thái), **bắt tay (handshake)** start/busy/done/valid/ready, **độ trễ đọc
BRAM 1 chu kỳ**, và **mux chia sẻ cổng** (khi nhiều khối cùng muốn dùng Poly RAM).

---

## Phần 8. Từng khối RTL — file làm gì + cần kiến thức gì

Nhóm theo thư mục. Với mỗi file: *(chức năng)* + *(kiến thức áp dụng)*.

### rtl/ntt/ — nhân đa thức nhanh
- **`butterfly.v`** — một phép con bướm CT (NTT) + GS (INTT) + Montgomery reduce cho 2 modulus.
  *(Kiến thức: NTT butterfly, Montgomery, số có dấu; bẫy: Kyber int16 tràn số qua nhiều tầng → phải
  Barrett reduce.)*
- **`mont_mul.v`** — nhân Montgomery tổ hợp (a·b·R⁻¹ mod q) dùng chung. *(Montgomery.)*
- **`twiddle_rom.v`** — ROM 2 bảng twiddle (Kyber 128 / Dilithium 256) ở miền Montgomery, nạp từ
  `.mem`. *(Căn đơn vị, bảng tra; bẫy sim: phải truyền `-DMEM_DIR` đường dẫn file .mem.)*
- **`ntt_core.v`** — máy NTT 256 điểm, 5 phép: NTT, INTT, FMUL (nhân vô hướng), PMUL (pointwise),
  BASEMUL (Kyber bậc 2). FSM 1 butterfly/chu kỳ. *(Toàn bộ NTT + lịch trình tầng.)*

### rtl/keccak/ — hàm băm
- **`keccak_round.v`** — một vòng θ/ρ/π/χ/ι của Keccak-f[1600]. *(FIPS 202, thao tác bit/xoay.)*
- **`keccak_rconst.v`** — ROM 24 hằng số vòng (iota). *(Hằng số chuẩn.)*
- **`keccak_top.v`** — engine sponge: SHAKE-128/256, SHA3-256/512 (absorb + squeeze). *(Sponge,
  pad10*1, rate; bẫy: `busy` bật suốt squeeze → FSM phải chờ `dout_valid` chứ không chờ `!busy`.)*

### rtl/sample/ — lấy mẫu
- **`cbd_sampler.v`** (Kyber η=2/3), **`kyber_parse.v`** (A của Kyber), **`rej_uniform.v`**
  (A của Dilithium), **`rej_bounded.v`** (s1,s2 Dilithium), **`expand_mask.v`** (mặt nạ y),
  **`sample_in_ball.v`** (thách thức c). *(Phân bố mẫu + ghép bit từ luồng + bắt tay; bẫy: off-by-one
  chỉ số, và đọc "stale" khi nguồn Keccak chưa kịp cập nhật.)*

### rtl/arith/ & rtl/mem/ — số học & bộ nhớ
- **`poly_ram.v`** — BRAM 2 cổng, 32×256×23-bit, đọc trễ 1 chu kỳ. *(Suy luận BRAM Xilinx; bẫy:
  độ trễ đọc 1 chu kỳ — nguồn của nhiều bug.)*
- **`poly_alu.v`** — cộng/trừ/copy/neg đa thức mod q, FSM 3 pha (READ→WAIT→WRITE) vì trễ BRAM.
  *(Số học vành + che giấu độ trễ BRAM.)*
- **`dil_round.v`** — Power2Round, Decompose, HighBits, LowBits, MakeHint, UseHint (γ2=32/88).
  *(Các phép làm tròn Dilithium — phần toán tinh tế nhất.)*

### rtl/codec/ — mã hóa/nén
- **`kyber_compress.v`** (Compress/Decompress d=1,4,5,10,11), **`dil_codec.v`** (encode/decode hệ số
  Dilithium), **`bit_pack.v` / `bit_unpack.v`** (đóng/mở gói bit tổng quát). *(Bit-packing, nén có
  mất mát nhỏ.)*

### rtl/ctrl/ — các máy trạng thái điều khiển (nhạc trưởng)
- **`ntt_ram_bridge.v`** — chuyển dữ liệu Poly RAM ↔ NTT core, rút gọn mod q (Barrett cho Kyber,
  reduce32 cho Dilithium). *(Chuyển miền số + độ rộng bit.)*
- **`kyber_keygen_ctrl.v` / `kyber_encrypt_ctrl.v` / `kyber_decrypt_ctrl.v`** — FSM 3 thao tác Kyber.
- **`dil_keygen_ctrl.v`** (41 state), **`dil_sign_ctrl.v`** (~2300 dòng, có vòng rejection),
  **`dil_verify_ctrl.v`** (531 dòng). *(Dịch thuật toán thành chuỗi lệnh datapath + điều phối
  handshake; đây là nơi tập trung độ phức tạp.)*

### rtl/top/
- **`unified_top.v`** — gắn tất cả khối lại, phơi cổng điều khiển ngoài, mux chia sẻ Poly RAM.
  *(Tích hợp hệ thống, ưu tiên cổng khi nhiều khối tranh chấp.)*

---

## Phần 9. Phương pháp verify — làm sao biết mạch đúng

**Nguyên tắc vàng: golden model bit-exact.** Trước khi (hoặc song song khi) viết RTL, ta viết một
**mô hình Python** tính **đúng y hệt từng bit** như bản tham chiếu chuẩn (pq-crystals C của NIST).
Mô hình này là "đáp án". Sau đó:
1. Golden model sinh **test vector** (đầu vào + kết quả mong đợi, ghi ra file `.hex`).
2. **Testbench** Verilog nạp đầu vào vào RTL, chạy mô phỏng (Icarus Verilog `iverilog`), đọc kết quả
   ra và **so khớp từng hệ số** với kết quả mong đợi.
3. **Chỉ qua khối kế tiếp khi khối hiện tại pass 100% vector.**

Các file liên quan: `model/*.py` (golden cho khối chung), `tb/**/gen_*.py` (sinh vector), `tb/**/
tb_*.v` (testbench). Ví dụ `gen_dil_sign_vectors.py` còn **tự verify** (ký xong tự kiểm bằng Verify)
để chắc golden đúng về mật mã, rồi mới dùng làm chuẩn cho RTL.

**Kỹ thuật debug đã dùng (rất đáng học):**
- **Heartbeat**: in trạng thái FSM mỗi N chu kỳ → biết kẹt ở đâu (deadlock vs chạy chậm).
- **Snapshot bộ nhớ** qua tham chiếu phân cấp (`dut.u_poly_ram.mem[...]`) → đọc giá trị trung gian
  đúng thời điểm mà không cần sửa mạch.
- **Khoanh vùng theo pha**: so khớp y → w → c_tilde → z → hint, dừng ở pha đầu tiên lệch.
- **Trace chu kỳ**: in tín hiệu handshake từng chu kỳ để thấy đọc "stale"/off-by-one.

Kiến thức cần: Verilog testbench (`$readmemh`, `$display`, `fork/join`), mô phỏng sự kiện, và tư duy
"chia để trị" khi debug.

---

## Phần 10. Trình tự hiện thực dự án (vì sao làm theo thứ tự này)

Dự án đi **từ dưới lên (bottom-up), verify-first**:

1. **Nền toán + golden model Python** (`model/`): modular, keccak, ntt_kyber, ntt_dilithium — kiểm
   với pq-crystals. *Phải đúng trước, vì là "đáp án".*
2. **Khối số học/hạ tầng nhỏ**: butterfly → ntt_core → keccak → poly_ram → poly_alu → dil_round.
   *Mỗi khối unit-test riêng tới pass.*
3. **Lấy mẫu + codec**: cbd, rej_*, parse, expand_mask, sample_in_ball; compress, codec, bit_pack.
4. **Bridge + tích hợp datapath** (`ntt_ram_bridge`, `unified_top`).
5. **Control FSM end-to-end** theo độ khó tăng dần: Kyber KeyGen → Encrypt → Decrypt → Dilithium
   KeyGen → **Sign** (khó nhất, vòng rejection) → **Verify**.
6. **(Đang tới) Lên board**: AXI4-Lite → block design → bitstream → PYNQ → đo tài nguyên thật.

Lý do thứ tự: khối trên là "viên gạch" của khối dưới; verify từ nhỏ đến lớn thì khi lỗi dễ khoanh
vùng. Sign làm gần cuối vì nó dùng lại hầu hết mọi khối; Verify làm sau Sign vì tái dùng được các pha
đã kiểm của Sign (nên viết đúng gần như ngay lần đầu).

---

## Phần 11. Bản đồ file đầy đủ (để tra cứu)

```
model/            GOLDEN MODEL Python (đáp án, kiểm với pq-crystals)
  params.py         hằng số q, n, căn đơn vị, Montgomery...
  modular.py        rút gọn Montgomery/Barrett (2 modulus), bit-exact kiểu C
  keccak.py         SHAKE-128/256 (kiểm với hashlib)
  ntt_kyber.py      NTT 7 tầng + basemul (Kyber)
  ntt_dilithium.py  NTT 8 tầng + pointwise (Dilithium)
  _zetas.py         bảng twiddle trích tự động từ reference
  gen_*.py          sinh vector cho các khối chung
rtl/
  ntt/     butterfly, mont_mul, twiddle_rom(+.mem), ntt_core
  keccak/  keccak_round, keccak_rconst, keccak_top
  sample/  cbd_sampler, kyber_parse, rej_uniform, rej_bounded, expand_mask, sample_in_ball
  arith/   poly_alu, dil_round
  mem/     poly_ram
  codec/   kyber_compress, dil_codec, bit_pack, bit_unpack
  ctrl/    ntt_ram_bridge; kyber_{keygen,encrypt,decrypt}_ctrl; dil_{keygen,sign,verify}_ctrl
  top/     unified_top
tb/               TESTBENCH + bộ sinh vector cho từng khối (gen_*.py + tb_*.v)
vectors/          test vector (.hex, .txt)
vivado/           script build + quyết định board (KV260/ZCU106)  ← phần sắp làm
docs/             architecture.md (hằng số chốt) + tài liệu lý thuyết + cẩm nang này
```

**Tài liệu đi kèm trong repo:** `VERIFY-DILITHIUM-SIGN.md`, `VERIFY-DILITHIUM.md`,
`TRANG-THAI-DU-AN.md` (nhật ký verify + trạng thái).

---

## Phần 12. Các bug điển hình đã gặp (học từ lỗi = hiểu sâu nhất)

Đây là những "bài học kiến trúc" quý giá, hiểu chúng là hiểu bản chất thiết kế RTL:

1. **Độ trễ đọc BRAM 1 chu kỳ.** Poly RAM xuất dữ liệu **1 chu kỳ sau** khi đặt địa chỉ. Nếu FSM chốt
   dữ liệu quá sớm → lấy nhầm giá trị cũ. *Cách sửa:* chèn 1 state chờ (READ→RWAIT→LATCH). Gặp ở
   Sign Phase 3 (lệch nibble khi đóng gói w1) và Phase 7 (hint lệch chỉ số).
2. **Keccak `busy` kéo dài qua pha squeeze.** FSM chờ `!busy` để bắt đầu vắt → kẹt mãi. *Sửa:* chờ
   `dout_valid` (= đang ở pha squeeze).
3. **Đọc "stale" khi bắt tay sampler ↔ Keccak.** Sampler tiêu thụ word dày đặc, Keccak chưa kịp
   advance → absorb lại word cũ. *Sửa:* chặn `din_valid` trong lúc đang chuyển word (`~sq_wait`).
4. **Giải mã địa chỉ nạp seed sai.** mu đặt ở địa chỉ 24 (không chia hết 16) khiến hai nửa mu bị hoán
   đổi → toàn bộ sai. *Sửa:* `addr − 24`.
5. **Sai dấu trong MakeHint** (−ct0 thay vì +ct0) → sai vài hint ở biên.
6. **Lỗi golden model** (nonce ExpandMask `L·κ+i` vs đúng là `κ+i`) — bài học: ngay cả "đáp án" cũng
   phải nghi ngờ và đối chiếu; ca nhiều vòng rejection mới lộ ra.

Kiến thức rút ra: luôn tôn trọng **độ trễ pipeline**, **ngữ nghĩa tín hiệu bắt tay**, **biểu diễn số
(có dấu/không dấu, miền Montgomery)**, và **đối chiếu từng bit** với chuẩn.

---

## Phần 13. Lộ trình còn lại — đưa lên phần cứng thật (KV260)

Thuật toán đã xong; phần tiếp theo là **triển khai**:
1. **AXI4-Lite interface**: lớp thanh ghi để CPU (PS - ARM) ra lệnh và trao dữ liệu với accelerator
   (PL - FPGA). Cần hiểu bus AXI (địa chỉ, read/write channel, handshake VALID/READY), bản đồ thanh
   ghi (control/status/data), và cơ chế DMA hoặc nạp đa thức.
2. **Block design + bitstream** (Vivado): ghép PS Zynq + accelerator + AXI, tạo bitstream cho KV260.
3. **Phần mềm PS / PYNQ**: driver Python/C chạy trên ARM gọi accelerator, demo end-to-end.
4. **Synthesis/Implementation thật**: lấy số **LUT/FF/DSP/BRAM** và **Fmax** (tần số tối đa) — con số
   quan trọng nhất để chứng minh "compact, vừa KV260" (hiện mới có số chu kỳ từ sim behavioral).

Kiến thức sẽ cần: **giao thức AXI4-Lite/AXI-Stream**, **Zynq UltraScale+ (PS/PL)**, luồng **Vivado**
(IP packaging, block design, constraints, timing), và **PYNQ** (overlay, nạp bitstream, truy cập
thanh ghi từ Python).

---

### Tóm tắt một dòng
Dự án = **một lõi phần cứng dùng chung (NTT + SHAKE)** điều phối bởi **các máy trạng thái** để chạy
**Kyber (KEM)** và **Dilithium (chữ ký số)** hậu lượng tử, verify **bit-exact** với chuẩn NIST, hướng
tới chạy trên **FPGA edge KV260**. Hiểu NTT + vành đa thức + sponge Keccak + các phép rounding của
Dilithium + tư duy pipeline/handshake RTL là đủ để nắm trọn dự án.
