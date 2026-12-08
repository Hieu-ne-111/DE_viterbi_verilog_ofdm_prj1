"""Khôi phục văn bản UTF-8 từ các bit nhận qua FPGA."""

import argparse
import sys
from pathlib import Path

from compare_ofdm_bits import read_bits


def decode_file(path):
    return decode_bits(read_bits(path))


def decode_bits(bits):
    if not bits or len(bits) % 8:
        raise ValueError(f"Nhận {len(bits)} bit; cần đủ từng nhóm 8 bit để đọc văn bản.")
    data = bytes(int(bits[i:i + 8], 2) for i in range(0, len(bits), 8))
    try:
        return data.decode("utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(f"Dữ liệu không phải UTF-8 hợp lệ (byte {exc.start + 1}).") from exc


def open_window():
    from ofdm_ui import serve

    serve()


def main():
    if len(sys.argv) == 1:
        open_window()
        return
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("received", nargs="?", type=Path, default=Path("ofdm_rx_test.txt"))
    parser.add_argument("-o", type=Path, help="lưu thêm văn bản vào file UTF-8")
    args = parser.parse_args()
    try:
        text = decode_file(args.received)
        if args.o:
            args.o.write_bytes(text.encode("utf-8"))
    except (OSError, ValueError) as exc:
        parser.exit(1, f"Lỗi: {exc}\n")
    print(text)


if __name__ == "__main__":
    main()
