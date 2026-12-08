"""Compare original and FPGA-decoded OFDM bits in the terminal."""

import argparse
import sys
from pathlib import Path


RED = "\033[31m"
RESET = "\033[0m"
BLOCK_SIZE = 50


def read_bits(path: Path) -> str:
    text = path.read_text(encoding="utf-8-sig")
    bits = "".join(text.split())
    invalid = sorted(set(bits) - {"0", "1"})
    if invalid:
        raise ValueError(f"{path}: ký tự không phải bit 0/1: {invalid}")
    return bits


def highlight(bit: str, different: bool, use_color: bool) -> str:
    if different and use_color:
        return f"{RED}{bit}{RESET}"
    return bit


def compare(original: str, received: str, use_color: bool) -> None:
    if not original:
        raise ValueError("File bit gốc rỗng; không thể tính BER")

    aligned = min(len(original), len(received))
    wrong_positions = [i + 1 for i in range(aligned) if original[i] != received[i]]
    missing_or_extra = abs(len(original) - len(received))
    total_different = len(wrong_positions) + missing_or_extra

    print(f"Bit gốc: {len(original)} | Bit nhận: {len(received)}")
    for start in range(0, max(len(original), len(received)), BLOCK_SIZE):
        end = min(start + BLOCK_SIZE, max(len(original), len(received)))
        print(f"\nVị trí {start + 1}–{end}:")
        for label, bits, other in (
            ("Gốc ", original, received),
            ("Nhận ", received, original),
        ):
            shown = "".join(
                highlight(bits[i] if i < len(bits) else "–",
                          i >= len(bits) or i >= len(other) or bits[i] != other[i],
                          use_color)
                for i in range(start, end)
            )
            print(f"  {label}: {shown}")
        print("  Khác : " + "".join(
            "^" if i >= aligned or original[i] != received[i] else " "
            for i in range(start, end)
        ))

    if wrong_positions:
        print("\nVị trí bit sai: " + ", ".join(map(str, wrong_positions)))
    if missing_or_extra:
        kind = "thiếu" if len(received) < len(original) else "thừa"
        print(f"File nhận {kind} {missing_or_extra} bit ở cuối")
    print(f"Số bit khác nhau: {total_different}")
    if len(original) == len(received):
        print(f"BER: {len(wrong_positions)}/{len(original)} = "
              f"{len(wrong_positions) / len(original):.6f} "
              f"({100 * len(wrong_positions) / len(original):.2f}%)")
    else:
        print("BER: không xác định vì hai file không cùng độ dài; "
              "hãy kiểm tra việc ghép khung/cắt bit đệm")


def main() -> int:
    # Some Windows terminals default to a legacy code page that cannot print Vietnamese.
    for stream in (sys.stdout, sys.stderr):
        if hasattr(stream, "reconfigure"):
            stream.reconfigure(encoding="utf-8")
    root = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("original", nargs="?", type=Path,
                        default=root / "bits_original.txt")
    parser.add_argument("received", nargs="?", type=Path,
                        default=root / "ofdm_rx_test.txt")
    parser.add_argument("--color", choices=("auto", "always", "never"),
                        default="auto", help="tô đỏ bit sai (mặc định: tự động)")
    args = parser.parse_args()
    use_color = args.color == "always" or (args.color == "auto" and sys.stdout.isatty())
    try:
        compare(read_bits(args.original), read_bits(args.received), use_color)
    except (OSError, ValueError) as exc:
        print(f"Lỗi: {exc}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
