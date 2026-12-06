# Vivado / target board — hướng dẫn tạo project

## 0. Quyết định board (chốt)

RTL của core viết **board-agnostic** (Verilog thuần, để tool tự infer DSP48/BRAM,
core không nhúng IP riêng board). Cùng một RTL build được cho cả hai target chỉ bằng
đổi `part`:

| Board | Device (part) | LUT | DSP | BRAM(36Kb) | URAM |
|---|---|---|---|---|---|
| **KV260** (headline/deliverable) | `xck26-sfvc784-2LV-c` | ~117K | 1248 | 144 | 64 |
| **ZCU106** (backup/cross-check) | `xczu7ev-ffvc1156-2-e` | ~230K | 1728 | 312 | 96 |

KV260 là board báo cáo chính; ZCU106 là phao dự phòng (đổi `part` là xong). Không
lấy ZCU106 làm headline (mất novelty "unified trên board edge").

---

## QUAN TRỌNG: có 2 "Vivado project" khác nhau, làm ở 2 giai đoạn

| | GIAI ĐOẠN 2 — Sim project | GIAI ĐOẠN 3 — Block design project |
|---|---|---|
| Mục đích | viết & mô phỏng RTL, đối chiếu golden vector | ghép PS (ARM) + accelerator, ra bitstream chạy board |
| Cần có trước | ≥ 1 module RTL | RTL đã verify + wrapper AXI |
| Có PS/Zynq không | **không** | có (Zynq UltraScale+ MPSoC) |
| Output | sóng mô phỏng pass/fail | `.bit` + `.hwh` nạp bằng PYNQ |
| Khi nào | ngay khi có butterfly.v | sau khi 2-3 khối cốt lõi xong |

> **Cập nhật 12/2026:** RTL đã đủ (Kyber KEM + Dilithium chữ ký, 6 thao tác), đã verify
> bit-exact bằng iverilog, và **cả 6 thao tác chạy qua AXI4-Lite** (`pqc_top` + testbench
> AXI master trong `tb/axi/`). GĐ3 (block design) **đã có script tự động** — xem dưới.

---

## GIAI ĐOẠN 2 — Sim project (làm trước, dùng hằng ngày)

### Cách A — bằng Tcl (khuyến nghị, hợp version control)
Từ thư mục gốc repo:
```bash
# tạo project cho KV260 (mặc định)
vivado -mode batch -source vivado/scripts/create_sim_project.tcl
# hoặc cho ZCU106
vivado -mode batch -source vivado/scripts/create_sim_project.tcl -tclargs zcu106
# mở GUI
vivado vivado/unified_sim/unified_sim.xpr
```
Script tự: tạo project đúng `part`, add mọi `.v/.sv` trong `rtl/` làm design source,
add `tb/` làm simulation source, và đặt macro `VEC_DIR` trỏ tới `vectors/tb/` để
testbench đọc test vector bằng `$readmemh`.

### Cách B — bằng GUI (lần đầu cho quen)
1. Vivado → **Create Project** → Next.
2. Project name `unified_sim`, location tùy ý → Next.
3. **RTL Project**, tick "Do not specify sources at this time" → Next.
4. Tab **Parts**: gõ part vào ô Search → chọn `xck26-sfvc784-2LV-c` (KV260) → Next → Finish.
5. **Add Sources** (nút +): Add design sources → chọn các file trong `rtl/`.
6. **Add Sources** → Add or create simulation sources → chọn các file trong `tb/`.
7. Trong panel Sources, set testbench làm **top** cho `sim_1` (chuột phải → Set as Top).
8. **Run Simulation → Run Behavioral Simulation**.

### Đọc test vector trong testbench
xsim chạy trong thư mục con `.sim/...`, nên đường dẫn tương đối dễ sai. Script Tcl
đã đặt macro `VEC_DIR`. Trong testbench viết:
```verilog
reg [15:0] mem [0:255];
initial $readmemh({`VEC_DIR, "ntt_kyber_in.hex"}, mem);
```
(Nếu dùng GUI cách B, tự thêm define `VEC_DIR` trong Settings → Simulation, hoặc
dùng đường dẫn tuyệt đối tới `vectors/tb/`.)

### Không bắt buộc Vivado để mô phỏng
Có thể sim nhanh bằng **Icarus Verilog** (`iverilog`) hoặc **Verilator** (miễn phí,
nhẹ) cho từng module trước, chỉ dùng Vivado khi cần synth/đo tài nguyên. Golden
vector trong `vectors/tb/` dùng chung cho mọi simulator.

---

## GIAI ĐOẠN 3 — Block design + bitstream (chạy trên KV260 qua PYNQ)

Làm sau khi RTL đã verify. **Đã có script tự động `scripts/create_bd_project.tcl`** —
chỉ cần chạy (từ thư mục gốc repo):

```bash
# chỉ dựng block design (KV260 mặc định) rồi mở GUI xem/sửa:
vivado -mode batch -source vivado/scripts/create_bd_project.tcl
vivado vivado/pqc_soc/pqc_soc.xpr
# ZCU106:
vivado -mode batch -source vivado/scripts/create_bd_project.tcl -tclargs zcu106
# dựng BD + chạy tới bitstream + export .xsa (mất nhiều phút):
vivado -mode batch -source vivado/scripts/create_bd_project.tcl -tclargs kv260 bit
```

Script tự: tạo project đúng part, add toàn bộ RTL + file `.mem` (twiddle ROM — để
`MEM_DIR` rỗng, Vivado tự tìm file đã add), dựng block design **Zynq UltraScale+ MPSoC
(PS) + `pqc_axi_wrapper` (accelerator) + AXI SmartConnect + proc_sys_reset**, nối
`M_AXI_HPM0_LPD` → accelerator, gán địa chỉ, validate, tạo HDL wrapper. Thêm `bit` để
chạy synth/impl/bitstream và export `.xsa`.

> `pqc_axi_wrapper.v` (`rtl/axi/`) bọc `pqc_top` với tên cổng chuẩn `s_axi_*` + thuộc
> tính `X_INTERFACE_INFO`, nên IP Integrator tự nhận diện giao diện AXI4-Lite + clock/reset.
> Accelerator là AXI4-Lite slave thuần (clock lấy từ PS `pl_clk0` 100 MHz) nên **không cần
> XDC pin-level** cho PL — mọi I/O đi qua PS.

### Luồng thủ công (nếu muốn làm tay trong GUI)
Tóm tắt:

1. **Đóng gói accelerator thành AXI IP**: viết wrapper AXI4-Lite (control: start, mode,
   status, level) + AXI4 / AXI4-Stream (data). Tools → **Create and Package New IP**,
   hoặc tự viết wrapper rồi add vào block design.
2. **Tạo Block Design** (IP INTEGRATOR → Create Block Design):
   - Add **Zynq UltraScale+ MPSoC** (PS).
   - KV260: dùng **board file "Kria KV260"** (thêm qua Board store) để có preset PS của
     SOM, hoặc dùng Kria extensible platform. Chạy **Run Block Automation** cho PS.
   - Add custom IP (accelerator) + **AXI SmartConnect** + (tùy chọn) **AXI DMA** nếu
     dùng AXI-Stream.
   - **Run Connection Automation** để nối AXI master của PS với IP.
3. **Validate Design** (F6) → chuột phải block design → **Create HDL Wrapper**.
4. **Generate Bitstream**.
5. **Export**: File → Export → Export Hardware (Include bitstream) → ra `.xsa`;
   lấy `.bit` + `.hwh` (hoặc dùng `.xsa`).
6. **Nạp bằng PYNQ** trên board:
   ```python
   from pynq import Overlay, allocate
   ol = Overlay("unified.bit")          # cần unified.hwh cùng tên bên cạnh
   core = ol.unified_top_0              # IP của mình
   # ghi control register, DMA/MMIO dữ liệu, đọc status...
   ```
   KV260 có **PYNQ-for-Kria** chính thức; cài image PYNQ cho Kria rồi copy `.bit/.hwh`.

### Version Vivado
Dùng bản Vivado/Vitis lab đang có (Kria KV260 được hỗ trợ từ 2021.1/2022.1 trở lên).
Quan trọng: **board file / PYNQ image phải cùng dòng version** với bitstream.

---

## Bản đồ thanh ghi AXI4-Lite (để viết driver)

| Offset | Tên | R/W | Mô tả |
|---|---|---|---|
| `0x00` | CTRL | W | bit0=START, [6:4]=OP_SEL, bit8=SOFT_RESET |
| `0x04` | STATUS | R | bit0 busy, 1 done, 2 accept, 3 sign_valid, 4 rejected, [15:8] hint_total |
| `0x08` | SEED_ADDR | W | địa chỉ nạp seed |
| `0x0C` | SEED_DATA | W | ghi → phát seed_wr |
| `0x10` | MEM_ADDR | W | `{slot[4:0], idx[7:0]}` = slot*256+idx |
| `0x14` | MEM_WDATA | W | ghi poly_ram (auto-inc) |
| `0x18` | MEM_RDATA | R | đọc poly_ram (auto-inc) |
| `0x1C` | CTILDE_ADDR | W | chỉ số word c_tilde (Dilithium Sign) |
| `0x20` | CTILDE_DATA | R | c_tilde[addr] |

OP_SEL: 0=KyberKeyGen 1=KyberEncrypt 2=KyberDecrypt 3=DilKeyGen 4=DilSign 5=DilVerify.
**Giao thức:** ghi CTRL đặt OP_SEL trước → nạp seed/MEM → ghi CTRL với START.

## File trong thư mục này
- `scripts/create_sim_project.tcl` — tạo sim project (GĐ2). **Đã có.**
- `scripts/create_bd_project.tcl` — tạo block design PS+accelerator (GĐ3). **Đã có.**
- `constraints/` — XDC pin-level: **không cần** cho AXI4-Lite slave thuần (clock từ PS).
- `../rtl/axi/pqc_axi_wrapper.v` — wrapper AXI4-Lite chuẩn Xilinx của `pqc_top`.
- `../sw/pqc_driver.py` — driver PYNQ (MMIO) cho đủ 6 thao tác, khớp bản đồ thanh ghi trên.
