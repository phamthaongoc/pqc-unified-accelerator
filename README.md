# Unified Kyber + Dilithium PQC Accelerator (Kria KV260)

Bộ tăng tốc phần cứng FPGA **hợp nhất** hai thuật toán mật mã hậu lượng tử chuẩn NIST —
**Kyber (ML-KEM, FIPS 203)** và **Dilithium (ML-DSA, FIPS 204)** — dùng chung một datapath
(chung khối NTT và SHAKE/Keccak) để tiết kiệm tài nguyên. Đồ án chuyên ngành KTMT.
Board đích: **Xilinx Kria KV260** (edge); backup: ZCU106.

**Trạng thái:** cả 6 thao tác đã verify **bit-exact** với golden model pq-crystals (mô phỏng
iverilog); giao tiếp **AXI4-Lite** chạy đủ 6 thao tác; có script dựng block design Vivado +
driver PYNQ. *Chưa* chạy synthesis thật (chưa có số LUT/FF/DSP/BRAM/Fmax).

## Tính năng — 6 thao tác (chọn qua thanh ghi OP_SEL)

| OP_SEL | Thao tác            | Nhóm                 |
|--------|---------------------|----------------------|
| 0      | Kyber KeyGen        | trao đổi khóa (KEM)  |
| 1      | Kyber Encrypt       | trao đổi khóa (KEM)  |
| 2      | Kyber Decrypt       | trao đổi khóa (KEM)  |
| 3      | Dilithium KeyGen    | chữ ký số            |
| 4      | Dilithium Sign      | chữ ký số            |
| 5      | Dilithium Verify    | chữ ký số            |

PS (ARM Cortex-A53 cứng trên Zynq UltraScale+ MPSoC) điều khiển accelerator qua AXI4-Lite;
`pqc_top` chọn 1 trong 6 FSM theo OP_SEL, FSM đó điều khiển datapath dùng chung `unified_top`.

## Cấu trúc thư mục

```
rtl/        Verilog RTL: unified_top (datapath) + 6 FSM điều khiển + tầng AXI
tb/         testbench: tb/ctrl (FSM), tb/axi (qua AXI), tb/ntt (khối NTT)
sim/        script chạy: run_ctrl.sh (6 FSM), run_axi.sh (6 thao tác qua AXI)
scripts/    run_sim.sh (butterfly + ntt_core)
vectors/    test vector golden (dùng cho testbench)
vivado/     script dựng block design + constraints (xem vivado/README.md)
sw/         driver PYNQ: pqc_driver.py (điều khiển từ Python trên board)
model/      golden model Python (chuẩn đối chiếu RTL)
reference/  script tải pq-crystals (sinh test vector)
```

## Chạy mô phỏng (cần Icarus Verilog)

```bash
bash scripts/run_sim.sh      # butterfly NTT (nhanh); thêm 'full' để chạy cả ntt_core
./sim/run_ctrl.sh            # 6 FSM lõi, đối chiếu golden
./sim/run_axi.sh <tb>        # 6 thao tác qua AXI, ví dụ tb/axi/tb_pqc_sign_axi.v
```

## Đưa lên board KV260

```bash
# dựng block design + bitstream (cần Vivado 2022.x+ và board file Kria KV260)
vivado -mode batch -source vivado/scripts/create_bd_project.tcl -tclargs kv260 bit
```

Nạp `.bit`/`.hwh` lên KV260 qua **PYNQ-for-Kria**, điều khiển bằng `sw/pqc_driver.py`
(ví dụ `acc.kyber_keygen(seed)`, `acc.dil_sign(...)`). Chi tiết: `vivado/README.md`.

## Tham số

- **Kyber-768:** n=256, q=3329 (12-bit), k=3.
- **Dilithium-3 (ML-DSA-65):** n=256, q=8380417 (23-bit), k=6, l=5.

## Giấy phép

Đồ án học thuật. Thuật toán tham chiếu: NIST FIPS 203 / 204, pq-crystals.
