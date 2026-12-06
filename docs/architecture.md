# Kiến trúc — các số đã chốt cứng

Tài liệu lý thuyết đầy đủ (bức tranh, 2 thuật toán, khối chia sẻ, khảo sát, sơ đồ
khối, thách thức, kế hoạch): xem Claude Doc "Unified Kyber + Dilithium Accelerator
— Lý thuyết và kiến trúc hệ thống".

File này chỉ liệt kê **các hằng số/quyết định cụ thể** mà RTL và golden model phải
thống nhất.

## Tham số thuật toán
| | Kyber (ML-KEM) | Dilithium (ML-DSA) |
|---|---|---|
| q | 3329 (12-bit) | 8380417 (23-bit) |
| n | 256 | 256 |
| NTT | incomplete, 7 tầng, basemul bậc 2 | complete, 8 tầng, pointwise |
| căn đơn vị | 17 (bậc 256) | 1753 (bậc 512) |
| Montgomery R | 2^16 | 2^32 |
| MONT (R mod q) | -1044 | -4186625 |
| QINV (q^-1 mod R) | -3327 | 58728449 |
| hệ số f cuối invntt | 1441 | 41978 |

## Datapath
- Dùng chung **23-bit có dấu** cho butterfly/reducer (đủ Dilithium; Kyber bỏ phí).
- Nhân Dilithium: 23×23 → 46-bit, map vào DSP48; cẩn thận bit growth.
- Twiddle ROM: 2 bảng, chọn theo `mode`. Giá trị ở **miền Montgomery** — lấy từ
  `model/_zetas.py` (trích tự động từ reference `ntt.c`, không chép tay).

## Miền số (quan trọng để khớp KAT)
Golden model port **bit-exact** reference pq-crystals:
- NTT nhận hệ số miền chuẩn, nhân với zeta (đã ở Montgomery) qua `fqmul`/`montgomery_reduce`
  → đầu ra miền chuẩn.
- Chuỗi nhân đa thức đầy đủ (đã kiểm chứng bằng C == schoolbook negacyclic):
  - Kyber: `ntt(a), ntt(b), basemul_montgomery, invntt_tomont, reduce` → tích chuẩn.
  - Dilithium: `ntt(a), ntt(b), pointwise_montgomery, invntt_tomont, reduce, caddq` → tích chuẩn.

Nếu RTL chọn Barrett với twiddle miền chuẩn thay vì Montgomery, phải quy đổi bảng
twiddle và điều chỉnh hệ số cuối — khi đó so với golng model ở mức "cùng giá trị mod q"
chứ không phải cùng biểu diễn trung gian.

## mode bit
`mode = 0` → Kyber (q=3329). `mode = 1` → Dilithium (q=8380417).
