"""Giao diện cục bộ cho quy trình OFDM → FPGA → văn bản."""

import json
import shutil
import subprocess
import sys
import tempfile
import time
import webbrowser
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path

from bits_to_text import decode_bits
from compare_ofdm_bits import read_bits
from text_to_bits import encode_text

ROOT = Path(__file__).resolve().parent


def run_stage(name, command, folder, timeout):
    try:
        proc = subprocess.run(command, cwd=folder, capture_output=True, timeout=timeout,
                              creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    except subprocess.TimeoutExpired:
        raise ValueError(f"{name}: quá thời gian chờ.") from None
    if proc.returncode:
        detail = (proc.stderr or proc.stdout).decode(errors="replace").strip()
        raise ValueError(f"{name}: {detail[-900:]}")


def transmit(message):
    if not message:
        raise ValueError("Hãy nhập văn bản cần gửi.")
    octave = shutil.which("octave-cli") or next(Path("D:/Octave").glob("*/mingw64/bin/octave-cli.exe"), None)
    matlab = shutil.which("matlab") if not octave else None
    if not octave and not matlab:
        raise ValueError("Không tìm thấy Octave hoặc MATLAB.")
    stp = shutil.which("quartus_stp") or ROOT.parent / "23.1/quartus/bin64/quartus_stp.exe"
    if not Path(stp).is_file():
        raise ValueError("Không tìm thấy Quartus STP.")
    with tempfile.TemporaryDirectory() as work:
        folder = Path(work)
        bits = encode_text(message)
        (folder / "input.txt").write_text(bits, encoding="ascii")
        project = ROOT.as_posix().replace("'", "''")
        expr = f"addpath('{project}'); OFDM(fileread('input.txt'),'ofdm_tx.txt');"
        command = [octave, "--quiet", "--eval", expr] if octave else [matlab, "-batch", expr]
        tx = folder / "ofdm_tx.txt"
        rx = folder / "ofdm_rx_test.txt"
        jtag = [stp, "-t", ROOT / "ofdm_jtag.tcl", "run", tx.as_posix(), rx.as_posix()]
        run_stage("OFDM", command, folder, 180)
        run_stage("FPGA/JTAG (kiểm tra bo và USB-Blaster)", jtag, folder,
                  60 + 35 * ((len(bits) + 49) // 50))
        received = read_bits(rx)
        reply = {"rx_bits": received}
        if len(received) != len(bits):
            reply["error"] = f"RX có {len(received)} bit, TX có {len(bits)} bit; không thể tính BER."
            return reply
        reply["bit_errors"] = sum(tx_bit != rx_bit for tx_bit, rx_bit in zip(bits, received))
        try:
            reply["text"] = decode_bits(received)
        except ValueError as exc:
            reply["error"] = str(exc)
        return reply


class Handler(BaseHTTPRequestHandler):
    # pythonw has no stderr.
    def log_message(self, *args):
        pass

    def respond(self, status, mime, data):
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def do_GET(self):
        if self.path != "/":
            self.send_error(404)
            return
        self.respond(200, "text/html; charset=utf-8", (ROOT / "Van_ban_nhan.html").read_bytes())

    def do_HEAD(self):
        self.respond(200, "text/plain", b"")

    def finish(self):
        self.server.last_active = time.monotonic()
        super().finish()

    def do_POST(self):
        origin = f"http://127.0.0.1:{self.server.server_port}"
        if self.path != "/transmit" or self.headers.get("Origin") != origin:
            self.send_error(403)
            return
        try:
            size = int(self.headers.get("Content-Length", "0"))
            if not 0 < size <= 65536:
                raise ValueError("Vui lòng gửi một đoạn văn ngắn (tối đa 64 KiB).")
            message = self.rfile.read(size).decode("utf-8")
            reply = transmit(message)
            code = 400 if "error" in reply else 200
        except (ValueError, OSError) as exc:
            reply = {"error": str(exc)}
            code = 400
        self.respond(code, "application/json", json.dumps(reply).encode())


def serve():
    with HTTPServer(("127.0.0.1", 0), Handler) as server:
        server.timeout = 5
        url = f"http://127.0.0.1:{server.server_port}/"
        if sys.stdout is not None:
            print(f"Mo giao dien OFDM: {url}", flush=True)
        webbrowser.open(url)
        # A page heartbeat keeps the launcher alive while the tab is open.
        server.last_active = time.monotonic()
        while time.monotonic() - server.last_active < 300:
            server.handle_request()


if __name__ == "__main__":
    serve()
