# Hướng dẫn đọc waveform (Vivado) để hiểu dự án

> Mục tiêu: dùng mô phỏng behavioral + waveform trong Vivado để **nhìn tín hiệu
> vào/ra của từng submodule**, từ đó hiểu logic dự án. Không cần board, không cần
> tổng hợp — chỉ mô phỏng.

---

## 0. Bức tranh lớn (đọc 1 phút)

Accelerator này làm **6 thao tác** hậu lượng tử, dùng chung một datapath:
- **Kyber (ML-KEM)** — trao đổi khóa bí mật: `KeyGen`, `Encrypt`, `Decrypt`.
- **Dilithium (ML-DSA)** — chữ ký số: `KeyGen`, `Sign`, `Verify`.

Mọi thứ quy về phép toán trên **đa thức 256 hệ số**. Hai khối lõi dùng chung:
- **NTT** (biến đổi để nhân đa thức nhanh) và
- **Keccak/SHAKE** (hàm băm sinh số ngẫu nhiên).

`mode = 0` → Kyber (q = 3329, 12-bit). `mode = 1` → Dilithium (q = 8380417, 23-bit).

---

## 1. Cây phân cấp (ai chứa ai)

```
pqc_top                         rtl/top/pqc_top.v        ← TOP khi lên board (AXI + lõi + 6 FSM)
├── axi_lite_pqc               rtl/axi/axi_lite_pqc.v    ← thanh ghi AXI4-Lite (PS điều khiển)
├── unified_top                rtl/top/unified_top.v     ← gom mọi khối tính toán dùng chung
│   ├── ntt_core               rtl/ntt/ntt_core.v        ← FSM NTT/INTT + bộ nhớ 256 hệ số
│   │   ├── butterfly          rtl/ntt/butterfly.v       ← 1 phép bướm (combinational)
│   │   │   └── mont_mul       rtl/ntt/mont_mul.v        ← nhân Montgomery mod q
│   │   └── twiddle_rom        rtl/ntt/twiddle_rom.v     ← ROM 2 bảng zeta
│   ├── keccak_top             rtl/keccak/keccak_top.v   ← SHAKE-128/256, SHA3-256/512
│   ├── cbd_sampler            rtl/sample/cbd_sampler.v  ← lấy mẫu nhị thức (Kyber)
│   ├── rej_uniform            rtl/sample/rej_uniform.v  ← lấy mẫu đều (ma trận A Dilithium)
│   ├── rej_bounded            rtl/sample/rej_bounded.v  ← lấy mẫu khóa bí mật (Dilithium)
│   ├── kyber_parse            rtl/sample/kyber_parse.v  ← lấy mẫu ma trận A (Kyber)
│   ├── expand_mask            rtl/sample/expand_mask.v  ← mặt nạ y khi ký (Dilithium)
│   ├── sample_in_ball         rtl/sample/sample_in_ball.v ← thách thức c (Dilithium)
│   ├── kyber_compress         rtl/codec/kyber_compress.v ← nén/giải nén hệ số (Kyber)
│   ├── dil_codec              rtl/codec/dil_codec.v     ← mã hóa gói bit (Dilithium)
│   ├── bit_pack / bit_unpack  rtl/codec/bit_*.v         ← đóng/mở gói chuỗi bit
│   ├── ntt_ram_bridge         rtl/ctrl/ntt_ram_bridge.v ← cầu chuyển dữ liệu RAM ↔ NTT
│   ├── poly_alu               rtl/arith/poly_alu.v      ← cộng/trừ/sao chép đa thức mod q
│   └── dil_round              rtl/arith/dil_round.v     ← Power2Round/Decompose/Hint (Dilithium)
├── (6 FSM điều khiển)         rtl/ctrl/*_ctrl.v         ← điều phối từng thao tác
└── poly_ram                   rtl/mem/poly_ram.v        ← bộ nhớ đa thức (32 × 256 × 23-bit)
```

Các FSM trong `rtl/ctrl/`: `kyber_keygen_ctrl`, `kyber_encrypt_ctrl`, `kyber_decrypt_ctrl`,
`dil_keygen_ctrl`, `dil_sign_ctrl`, `dil_verify_ctrl`. Mỗi FSM là "nhạc trưởng" ra lệnh
cho các khối trong `unified_top` theo đúng thứ tự của thuật toán.

---

## 2. GIAO THỨC CHUNG — hiểu cái này là đọc được hầu hết waveform

Gần như mọi khối tính toán (sampler, codec, round...) đều theo cùng một kiểu bắt tay.
Nhìn 5 nhóm tín hiệu này trên waveform là hiểu khối đang làm gì:

| Tín hiệu | Hướng | Ý nghĩa |
|---|---|---|
| `clk`, `rst_n` | vào | Xung nhịp; reset tích cực mức 0 |
| `start` | vào | Xung 1 chu kỳ để **bắt đầu** |
| `busy` / `done` | ra | `busy`=đang chạy; `done`=xung báo **xong** |
| `din[31:0]`, `din_valid` | vào | Dữ liệu đầu vào (thường là byte-stream từ Keccak) |
| `din_next` | ra | Khối **xin dữ liệu kế** (kiểu "kéo"/pull) |
| `coeff[..]`, `coeff_valid` | ra | Một **hệ số kết quả** vừa tính xong |
| `coeff_idx[7:0]` | ra | Chỉ số hệ số (0..255) — đang ở hệ số thứ mấy |

Cách đọc một lần chạy điển hình trên waveform:
1. `start` nảy 1 nhịp → `busy` lên 1, `done` = 0.
2. Khối kéo dữ liệu: mỗi khi `din_next`=1 thì testbench đưa `din` + bật `din_valid`.
3. Kết quả bắn ra từng hệ số: mỗi lần `coeff_valid`=1, đọc `coeff` tại `coeff_idx`.
4. Khi đủ 256 hệ số → `busy` xuống 0, `done` nảy 1 nhịp. Xong.

> Mẹo: trên waveform cứ **tìm `start` → theo `busy` → đếm các `coeff_valid`**. Đó là
> nhịp thở của mọi khối.

---

## 3. Bảng input/output từng submodule (tra nhanh khi xem sóng)

### Nhóm NTT
- **mont_mul** (thuần tổ hợp, không clock): vào `mode, a[31:0], b[31:0]` → ra `result[31:0]`
  = a·b·R⁻¹ mod q. Đây là viên gạch nhân mod q.
- **butterfly** (thuần tổ hợp): vào `mode, gs, a, b, zeta` → ra `a_out, b_out`.
  CT (`gs=0`): `a_out=a+zeta·b`, `b_out=a−zeta·b`. GS (`gs=1`): dùng cho INTT.
- **ntt_core** (có FSM): vào `mode, op[1:0], start` + cổng nạp `ext_we/ext_sel/ext_addr/ext_wdata`,
  ra `done, ext_rdata`. `op`: NTT / INTT / FMUL / PMUL / BASEMUL. Nạp 256 hệ số qua `ext_*`,
  `start`, chờ `done`, đọc lại qua `ext_*`.

### Nhóm Hash
- **keccak_top**: vào `func_sel[1:0]` (chọn SHAKE128/256, SHA3-256/512), `start`,
  `din[31:0]/din_valid/din_last/din_num`, `dout_next`; ra `busy, din_ready, dout[31:0], dout_valid`.
  Nuốt input theo word 32-bit, nhả output theo word khi `dout_next`.

### Nhóm Sampler (đều theo giao thức chung mục 2)
- **cbd_sampler** (Kyber): `eta_sel` chọn η=2/3; ra `coeff[11:0]`.
- **kyber_parse** (Kyber): ma trận A; ra `coeff[11:0]`.
- **rej_uniform** (Dilithium): ma trận A; ra `coeff[22:0]`.
- **rej_bounded** (Dilithium): khóa bí mật s, `eta_sel` η=2/4; ra `coeff[22:0]`.
- **expand_mask** (Dilithium Sign): mặt nạ y (γ1); ra `coeff[22:0]`.
- **sample_in_ball** (Dilithium Sign): thách thức c (τ hệ số ±1); ra `coeff[22:0]`.

### Nhóm Codec
- **kyber_compress**: `d_val[3:0]` số bit, `mode` nén/giải; vào/ra `din/dout[11:0]`.
- **dil_codec**: `enc_mode[2:0]`, `direction` (mã/giải); vào/ra `din/dout[22:0]`.
- **bit_pack / bit_unpack**: `bit_width[4:0]`, `num_coeffs[8:0]`; đóng hệ số ↔ word 32-bit.

### Nhóm Bộ nhớ / Số học
- **poly_ram**: BRAM 2 cổng. Mỗi cổng: `en/we/addr[12:0]/wdata[22:0]` → `rdata[22:0]`.
- **poly_alu**: `op[1:0]` ADD/SUB/COPY/NEG, `poly_a_id/b_id/dst_id[4:0]` chọn đa thức trong RAM.
- **dil_round**: `mode[2:0]` chọn Power2Round/Decompose/HighBits/LowBits/MakeHint/UseHint.
- **ntt_ram_bridge**: `cmd[1:0]` chuyển đa thức giữa `poly_ram` và `ntt_core`.

### Nhóm Tích hợp
- **unified_top**: không có FSM — chỉ "bày" tất cả cổng điều khiển của các khối trên ra ngoài
  để FSM lái. Xem như bảng điều khiển tổng.
- **axi_lite_pqc / pqc_top**: PS ghi/đọc thanh ghi để điều khiển (xem register map ở
  `docs/architecture.md` và doc Project). `op_sel[2:0]` chọn 1 trong 6 thao tác.

---

## 4. THỨ TỰ HỌC ĐỀ XUẤT (dễ → khó)

Đừng mở thẳng FSM (50+ cổng) — sẽ loạn. Đi theo thứ tự này:

1. **mont_mul / butterfly** — tổ hợp thuần, xem input đổi → output đổi ngay. Hiểu "nhân mod q".
2. **keccak_top** — làm quen giao thức din/dout + busy/done.
3. **Một sampler** (ví dụ `cbd_sampler`) — nắm vững giao thức chung mục 2.
4. **ntt_core** — nạp 256 hệ số, chạy NTT, đọc ra. Trái tim của dự án.
5. **poly_alu / dil_round** — các phép trên đa thức.
6. **Một FSM** (ví dụ `kyber_keygen_ctrl` qua `tb_kyber_keygen`) — xem nhạc trưởng ra lệnh.
7. **pqc_top qua AXI** (`tb/axi/tb_pqc_*`) — toàn hệ thống qua giao diện PS.

Bảng testbench tương ứng:

| Module | Testbench | Vector cần |
|---|---|---|
| butterfly | `tb/ntt/tb_butterfly.v` | `vectors/tb/butterfly_*.txt` |
| keccak_top | `tb/keccak/tb_keccak_top.v` | `tb/keccak/t*_*.hex` |
| cbd_sampler | `tb/sample/tb_cbd_sampler.v` | `tb/sample/vectors/cbd_*.hex` |
| ntt_core | `tb/ntt/tb_ntt_core.v` | `vectors/tb/ntt_*.hex` |
| poly_alu | `tb/arith/tb_poly_alu.v` | `tb/arith/vectors/alu_*.hex` |
| kyber_keygen_ctrl | `tb/ctrl/tb_kyber_keygen.v` | `tb/ctrl/vectors/` (nhiều) |
| pqc_top (6 thao tác) | `tb/axi/tb_pqc_*_axi.v` | `tb/ctrl/vectors/` + `vectors/tb/` |

---

## 5. CÁC BƯỚC CHẠY WAVEFORM TRONG VIVADO (GUI)

### 5.1 Tạo project mô phỏng
Có sẵn script: `vivado/scripts/create_sim_project.tcl` (chỉ gồm khối NTT). Để xem đủ
mọi module, nhanh nhất là tạo project mới và add hết source:
1. Vivado → **Create Project** → RTL Project → **Do not specify sources now** → chọn part
   `xck26-sfvc784-2LV-c` (KV260) hoặc bất kỳ part Zynq US+ (chỉ mô phỏng nên part không quan trọng).
2. **Add Sources → Add or create design sources** → add cả thư mục `rtl/` (tick *Add directories*).
3. **Add Sources → Add or create simulation sources** → add file testbench muốn chạy
   (ví dụ `tb/ntt/tb_butterfly.v`). Đặt nó làm **simulation top** (chuột phải → Set as Top).

### 5.2 Xử lý ĐƯỜNG DẪN VECTOR (lỗi hay gặp nhất)
Testbench đọc vector bằng `$readmemh` theo **đường dẫn tương đối**. Khi Vivado chạy sim,
thư mục làm việc là `<project>.sim/sim_1/behav/xsim/`, nên đường dẫn tương đối **không trỏ
đúng** → báo "cannot open file". Cách xử lý (chọn 1):
- **Cách A (dễ nhất):** copy các file vector cần dùng vào thẳng thư mục
  `<project>.sim/sim_1/behav/xsim/` (nơi xsim chạy). Chạy thử 1 lần để Vivado tạo thư mục đó trước.
- **Cách B:** với testbench dùng macro đường dẫn (như `VEC_DIR`, các `*_DIR`), vào
  **Settings → Simulation → Elaboration → xsim.elaborate.xelab.more_options**, thêm
  `-d VEC_DIR="C:/Users/PTNgoc/DACN/vectors/tb/"` (dùng **dấu / thuận**, kể cả trên Windows).
  Xem danh sách macro cần thiết của mỗi tb trong `sim/run_ctrl.sh` (đã liệt kê sẵn đúng cặp macro→file).
- **Cách C:** sửa tạm `$readmemh` trong tb thành đường dẫn tuyệt đối (chỉ để xem sóng).

> Khối tổ hợp butterfly/mont_mul nếu muốn né hẳn vector: xem mục 6 (tôi có thể tạo
> testbench demo tự nhập tay vài giá trị, không cần file).

### 5.3 Chạy và xem sóng
1. **Flow → Run Simulation → Run Behavioral Simulation.** Cửa sổ waveform mở ra.
2. Mặc định chỉ có vài tín hiệu top. Để xem bên trong: panel **Scope** (trái) chọn khối
   con (ví dụ `u_dut`), panel **Objects** (giữa) hiện cổng của nó → kéo tín hiệu vào waveform.
3. **Restart** (nút ⟲) rồi **Run All** (hoặc `run 10us`) để chạy lại từ đầu với các tín hiệu mới thêm.
4. Nhìn **Tcl Console** phía dưới: testbench in `PASS/FAIL`, số hệ số khớp... ở đó.

### 5.4 Đọc giá trị cho đúng
- Chuột phải tín hiệu → **Radix**: chọn **Signed Decimal** cho hệ số đa thức (vì chúng có dấu),
  **Hexadecimal** cho din/dout/word, **Binary** cho tín hiệu 1-bit điều khiển.
- Chuột phải → **Group** / **New Group** để gom din/din_valid/din_next lại cho gọn.
- Dùng **marker** (nhấp lên waveform) để đo khoảng cách giữa `start` và `done` = số chu kỳ.

---

## 6. Gợi ý khởi đầu nhanh nhất

Nếu chỉ muốn **thấy ngay input/output** mà không vướng vector, bắt đầu với **mont_mul**
hoặc **butterfly** (tổ hợp thuần): chỉ cần một testbench nhỏ gán tay vài bộ (a, b, zeta)
và `$dumpvars` — load lên là thấy output đổi theo input, hiểu phép nhân mod q trong 5 phút.

> Có thể nhờ tạo sẵn các testbench demo "tự nhập tay" (không cần file vector) cho
> butterfly/mont_mul/một sampler, kèm `$dumpfile` — rất hợp để học đọc sóng.

---

*Tài liệu này mô tả cách khảo sát thiết kế bằng mô phỏng. Phần số liệu tài nguyên
(LUT/FF/DSP/Fmax) và đọc tín hiệu THẬT trên board KV260 (dùng ILA) thuộc giai đoạn lên
board — khác với waveform mô phỏng ở đây.*
