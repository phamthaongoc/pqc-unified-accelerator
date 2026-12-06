"""
test_models.py — chạy toàn bộ self-test của golden model.

    cd model && python3 test_models.py

Mỗi module tự kiểm chứng:
    modular.py        reduction khớp định nghĩa toán học (1.0M case)
    keccak.py         SHAKE-128/256 khớp hashlib
    ntt_kyber.py      NTT bit-exact với reference C + polymul == schoolbook
    ntt_dilithium.py  NTT bit-exact với reference C + polymul == schoolbook
"""
import modular, keccak, ntt_kyber, ntt_dilithium

if __name__ == "__main__":
    print("=" * 64)
    modular._selftest()
    keccak._selftest()
    ntt_kyber._selftest()
    ntt_dilithium._selftest()
    print("=" * 64)
    print("TẤT CẢ GOLDEN MODEL PASS. Sẵn sàng làm reference cho RTL testbench.")
