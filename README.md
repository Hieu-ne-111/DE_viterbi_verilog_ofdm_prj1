# Gửi và nhận văn bản OFDM qua FPGA

Nhập một câu tiếng Việt hoặc tọa độ, bấm **Gửi qua FPGA** và xem bit phát (TX), bit nhận (RX), số bit sai và văn bản giải mã. Máy tính mô phỏng tín hiệu OFDM và kênh truyền có nhiễu; bo FPGA giải mã Viterbi và trả bit qua JTAG. Đây không phải đường truyền vô tuyến qua vệ tinh thật.

## Chạy trên Windows

1. **Chuẩn bị phần mềm:** cài Python 3 (có lệnh `py` hoặc `python`), GNU Octave với gói `signal` hoặc MATLAB với Signal Processing Toolbox, và Quartus Prime có `quartus_stp` cùng driver USB-Blaster. Nếu cài ở vị trí riêng, thêm thư mục chứa `octave-cli.exe` (hoặc `matlab.exe`) và `quartus_stp.exe` vào `PATH`.
2. **Nạp bo DE10-Standard:** trong Quartus Programmer, chọn cáp USB-Blaster hoặc DE-SoC rồi nạp tệp `.sof` của thiết kế OFDM/Viterbi có Virtual JTAG cho **Cyclone V 5CSXFC6D6**. Chờ **100% (Successful)** rồi giữ nguyên nguồn và cáp. Bản GitHub không kèm bitstream. Không dùng `output_files/quy_trinh.sof` của cấu hình DE10-Lite (MAX 10) cho bo Standard.
3. **Mở giao diện:** nếu tải từ GitHub, giải nén trước. Nhấn **Windows + E**, mở thư mục dự án trong File Explorer rồi nhấp đúp [Mo_OFDM.cmd](./Mo_OFDM.cmd). Nếu Windows ẩn đuôi tệp, chọn mục có loại **Windows Command Script**. Giữ cửa sổ lệnh mở; nếu trình duyệt không tự bật, mở địa chỉ `http://127.0.0.1:...` được in trong cửa sổ đó.
4. **Gửi thử:** nhập `Xin chào` hoặc `22.501274,103.626136`, rồi nhấn **Enter** hoặc **Gửi qua FPGA**. Dùng **Shift + Enter** để xuống dòng. Muốn thử lại chỉ cần bấm gửi lần nữa, không phải nạp lại bo.

## Đọc kết quả

- **TX** là chuỗi bit UTF-8 của nội dung vừa nhập. **RX** là chuỗi bit thực đọc từ FPGA. Mỗi lần bấm gửi chạy quy trình **một lần**, không tự truyền lại để chọn kết quả đúng.
- Ví dụ, **Sai 14/384 bit** nghĩa là có 14 vị trí RX khác TX trong 384 bit (BER khoảng 3,65%). Với kênh có nhiễu, cùng một câu có thể cho kết quả khác nhau giữa các lượt.
- **Văn bản nhận được** chỉ lấy từ RX. Dấu `�` đánh dấu đoạn byte không giải mã được thành UTF-8; bit sai nhưng vẫn tạo thành ký tự hợp lệ sẽ hiện thành ký tự đó.
- Để xem lại **tệp bit có sẵn** mà không cần bo, mở [Van_ban_nhan.html](./Van_ban_nhan.html) rồi chọn tệp RX. Tệp có thể chứa chuỗi bit liền nhau hoặc mỗi dòng một bit. Muốn **gửi** qua bo thì mở bằng launcher ở bước 3.

## Luồng xử lý

[Bộ mã hóa UTF-8](./text_to_bits.py) → [mô phỏng OFDM trên máy tính](./OFDM.m) → [giao tiếp JTAG với FPGA](./ofdm_jtag.tcl) → [giải mã bit RX thành văn bản](./bits_to_text.py). [Ứng dụng Python](./ofdm_ui.py) điều phối các bước và dùng thư mục tạm riêng cho từng lần gửi. Mỗi khối FPGA mang 50 bit thông tin; phần đệm của khối cuối được cắt trước khi giải mã văn bản.

Nếu giao diện mở được nhưng báo **không tìm thấy phần cứng**, kiểm tra **Hardware Setup** và **Auto Detect** trong Quartus Programmer. Nếu Quartus thấy bo nhưng ứng dụng báo sai chữ ký JTAG, kiểm tra lại bitstream và Virtual JTAG instance của thiết kế.
