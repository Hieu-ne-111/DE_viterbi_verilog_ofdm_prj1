"""Mã hóa văn bản UTF-8 thành chuỗi bit cho OFDM."""

import argparse
from pathlib import Path


def encode_text(text):
    return "".join(format(byte, "08b") for byte in text.encode("utf-8"))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("text", nargs="?", help="đoạn văn cần gửi")
    parser.add_argument("-o", type=Path, default=Path("ofdm_input_bits.txt"),
                        help="file bit đầu ra")
    args = parser.parse_args()
    text = args.text if args.text is not None else input("Nhập văn bản: ")
    if not text:
        parser.error("Văn bản rỗng; OFDM cần ít nhất một bit.")
    bits = encode_text(text)
    args.o.write_text(bits + "\n", encoding="ascii")
    print(f"Đã ghi {len(bits)} bit vào {args.o}")


if __name__ == "__main__":
    main()
