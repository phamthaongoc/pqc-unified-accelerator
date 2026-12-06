#!/usr/bin/env python3
"""
Generate test vectors for keccak_top.v verification.
Produces hex files for Verilog $readmemh testbench.

Test cases:
  1. SHAKE-128: absorb 32 bytes, squeeze 64 bytes
  2. SHAKE-256: absorb 32 bytes, squeeze 64 bytes
  3. SHA3-256:  absorb 32 bytes, get 32-byte hash
  4. SHA3-512:  absorb 32 bytes, get 64-byte hash
  5. SHAKE-128: multi-block absorb (200 bytes), squeeze 168 bytes
  6. SHAKE-256: short input (3 bytes), squeeze 32 bytes
  7. SHAKE-128: exact rate boundary (168 bytes), squeeze 32 bytes
"""

import hashlib
import struct
import os

OUT_DIR = os.path.join(os.path.dirname(__file__), '..', 'tb', 'keccak')
os.makedirs(OUT_DIR, exist_ok=True)


def bytes_to_words32(data):
    """Convert bytes to list of 32-bit words (little-endian)."""
    # Pad to multiple of 4
    padded = data + b'\x00' * ((4 - len(data) % 4) % 4)
    return [struct.unpack('<I', padded[i:i+4])[0] for i in range(0, len(padded), 4)]


def write_hex_file(filename, words):
    """Write list of 32-bit words as hex file for $readmemh."""
    path = os.path.join(OUT_DIR, filename)
    with open(path, 'w') as f:
        for w in words:
            f.write(f'{w:08x}\n')
    print(f'  Wrote {path} ({len(words)} words)')


def gen_test_case(name, func, msg, out_len, func_sel):
    """Generate one test case."""
    print(f'\n--- {name} ---')
    print(f'  func_sel={func_sel}, msg_len={len(msg)}, out_len={out_len}')

    # Compute reference output
    if func in ('shake_128', 'shake_256'):
        h = hashlib.new(func)
        h.update(msg)
        ref_out = h.digest(out_len)
    else:
        h = hashlib.new(func)
        h.update(msg)
        ref_out = h.digest()

    print(f'  ref_out[0:8] = {ref_out[:8].hex()}')

    # Input words
    in_words = bytes_to_words32(msg)
    # Output words
    out_words = bytes_to_words32(ref_out)

    # Write files
    write_hex_file(f'{name}_in.hex', in_words)
    write_hex_file(f'{name}_out.hex', out_words)

    # Write metadata
    path = os.path.join(OUT_DIR, f'{name}_meta.hex')
    # Format: func_sel, msg_len_bytes, num_in_words, num_out_words, last_word_valid_bytes
    msg_len = len(msg)
    num_in = len(in_words)
    num_out = len(out_words)
    last_valid = msg_len % 4
    if last_valid == 0 and msg_len > 0:
        last_valid = 4
    # din_num encoding: 0=4bytes, 1=1byte, 2=2bytes, 3=3bytes
    din_num = 0 if last_valid == 4 else last_valid
    with open(path, 'w') as f:
        f.write(f'{func_sel:08x}\n')
        f.write(f'{msg_len:08x}\n')
        f.write(f'{num_in:08x}\n')
        f.write(f'{num_out:08x}\n')
        f.write(f'{din_num:08x}\n')
    print(f'  Wrote {path} (meta: func={func_sel}, bytes={msg_len}, '
          f'in_w={num_in}, out_w={num_out}, din_num={din_num})')

    return ref_out


def main():
    print('=== Keccak/SHAKE/SHA3 Test Vector Generator ===')

    # Test 1: SHAKE-128, 32-byte input, 64-byte output
    msg1 = bytes(range(32))
    gen_test_case('t1_shake128', 'shake_128', msg1, 64, 0)

    # Test 2: SHAKE-256, 32-byte input, 64-byte output
    msg2 = bytes(range(32))
    gen_test_case('t2_shake256', 'shake_256', msg2, 64, 1)

    # Test 3: SHA3-256, 32-byte input
    msg3 = bytes(range(32))
    gen_test_case('t3_sha3_256', 'sha3_256', msg3, 32, 2)

    # Test 4: SHA3-512, 32-byte input
    msg4 = bytes(range(32))
    gen_test_case('t4_sha3_512', 'sha3_512', msg4, 64, 3)

    # Test 5: SHAKE-128, multi-block (200 bytes > rate 168), squeeze 168 bytes
    msg5 = bytes(range(200))
    gen_test_case('t5_shake128_multi', 'shake_128', msg5, 168, 0)

    # Test 6: SHAKE-256, short input (3 bytes), squeeze 32 bytes
    msg6 = bytes([0xAB, 0xCD, 0xEF])
    gen_test_case('t6_shake256_short', 'shake_256', msg6, 32, 1)

    # Test 7: SHAKE-128, exact rate boundary (168 bytes), squeeze 32 bytes
    msg7 = bytes(range(168))
    gen_test_case('t7_shake128_exact', 'shake_128', msg7, 32, 0)

    # Test 8: NIST empty-ish test - single byte input for SHA3-256
    msg8 = b'\x00'
    gen_test_case('t8_sha3_256_1byte', 'sha3_256', msg8, 32, 2)

    print('\n=== All test vectors generated ===')


if __name__ == '__main__':
    main()
