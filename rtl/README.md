# rtl/ — RTL Verilog

## Cây phân cấp hiện tại (đã chạy & verify)

```
unified_top                         rtl/top/unified_top.v      ← TOP (điểm tích hợp)
└── ntt_core                        rtl/ntt/ntt_core.v         ← FSM + bộ nhớ 256 hệ số
    ├── butterfly                   rtl/ntt/butterfly.v        ← CT butterfly + Montgomery (2 modulus)
    └── twiddle_rom                 rtl/ntt/twiddle_rom.v      ← ROM 2 bảng zeta
        ├── kyber_zetas.mem         rtl/ntt/kyber_zetas.mem    (128 giá trị)
        └── dilithium_zetas.mem     rtl/ntt/dilithium_zetas.mem (256 giá trị)
```

Mở Vivado sẽ thấy đúng cây này trong panel **Sources → Hierarchy**. Đây là phần
"kiến trúc" để hình dung; các khối sau nối thêm vào `unified_top`.

Trạng thái: **butterfly + twiddle_rom + ntt_core đã PASS** mô phỏng đối chiếu golden
(butterfly 1000 vector; NTT core 2048 hệ số, cả Kyber lẫn Dilithium, khớp mod q với
reference NIST). Mô phỏng nhanh không cần Vivado: `bash scripts/run_sim.sh`.

## Kế hoạch các module tiếp theo (xây dần)

| Thư mục | Module | Golden tham chiếu | Trạng thái |
|---|---|---|---|
| `ntt/` | `butterfly`, `twiddle_rom`, `ntt_core` | `model/ntt_*.py` | ✅ xong + verify |
| `ntt/` | `ntt_core` thêm chế độ INTT (invntt) + `basemul`/`pointwise` | `model/ntt_*.py` | ⏳ kế tiếp |
| `modular/` | tách `mont_reduce` thành module riêng (hiện nằm trong butterfly) | `model/modular.py` | tùy chọn |
| `keccak/` | `keccak_round`, `keccak_f1600` (round-based), `sponge` (SHAKE-128/256) | `model/keccak.py` | ⏳ |
| `sampler/` | `cbd` (Kyber), `uniform_reject` (Dilithium) | (GĐ3) | ⏳ |
| `control/` | `ctrl_fsm` (mode, orchestrate), AXI4-Lite regs | — | ⏳ |
| `top/` | `unified_top` + AXI wrapper | — | 🟡 khung |

## Quy ước (xem docs/architecture.md)
- Datapath 32-bit dùng chung; Kyber dùng 16-bit thấp. `mode`: 0=Kyber, 1=Dilithium.
- Twiddle ở miền Montgomery (file .mem trích từ reference).
- Bản ntt_core hiện tại: **1 butterfly/chu kỳ, bộ nhớ thanh ghi** — ưu tiên đúng &
  dễ đọc. Tối ưu sau (BRAM thật, nhiều butterfly, pipeline sâu) ở giai đoạn 4.
- Quy tắc verify: không qua module kế nếu module hiện tại chưa pass hết golden vector.
