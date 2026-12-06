#!/usr/bin/env bash
# Tải reference C của NIST (pq-crystals) — chạy 1 lần sau khi clone repo này.
# Không commit mã nguồn pq-crystals vào repo của nhóm (đã .gitignore).
set -e
cd "$(dirname "$0")"
[ -d kyber ]     || git clone --depth 1 https://github.com/pq-crystals/kyber.git
[ -d dilithium ] || git clone --depth 1 https://github.com/pq-crystals/dilithium.git
echo "Đã có kyber/ và dilithium/."
echo "Build dump golden vectors:"
echo "  (Kyber)     cd kyber/ref     && cc -O2 -DKYBER_K=2 -I. -o /tmp/kdump ../../kyber_dump.c poly.c ntt.c reduce.c cbd.c verify.c fips202.c symmetric-shake.c && /tmp/kdump > ../../../vectors/kyber_ntt_vectors.txt"
echo "  (Dilithium) cd dilithium/ref && cc -O2 -DDILITHIUM_MODE=2 -I. -o /tmp/ddump ../../dilithium_dump.c poly.c ntt.c reduce.c rounding.c fips202.c symmetric-shake.c && /tmp/ddump > ../../../vectors/dilithium_ntt_vectors.txt"
echo "Sinh KAT KEM Kyber-512:"
echo "  cd kyber/ref && make nistkat/PQCgenKAT_kem512 && ./nistkat/PQCgenKAT_kem512  # -> PQCkemKAT_1632.rsp"
