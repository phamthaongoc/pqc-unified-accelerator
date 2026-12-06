# Constraints (XDC)

Accelerator (`pqc_axi_wrapper`) là **AXI4-Lite slave thuần**: clock lấy từ PS
(`pl_clk0`, 100 MHz) và mọi I/O đi qua PS. Vì vậy **không cần XDC pin-level** cho
phần PL ở GĐ3 — ràng buộc clock/timing do block design + preset PS sinh ra.

Chỉ thêm `.xdc` ở đây nếu sau này đưa tín hiệu PL ra chân vật lý (LED, PMOD,
GPIO…) hoặc cần timing constraint riêng cho accelerator.
