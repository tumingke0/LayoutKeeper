<p align="center"><img src="docs/images/icon.png" width="128" alt="Biểu tượng LayoutKeeper"></p>

# LayoutKeeper

[English](README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · **Tiếng Việt**

**Cắm lại màn hình ngoài, các cửa sổ tự trở về đúng chỗ cũ, kể cả đúng màn hình nền (Space) như trước.**

<p align="center"><img src="docs/images/main-window.png" width="720" alt="Cửa sổ chính: bố cục dùng chung, bố cục có tên và lịch sử"></p>

<p align="center">
  <img src="docs/images/menu.png" width="300" alt="Thanh menu: thanh trượt độ sáng và các mục chia theo nhóm">
  <img src="docs/images/brightness-hud.png" width="520" alt="Chỉ báo độ sáng ở phía trên màn hình">
</p>

## Ứng dụng giải quyết vấn đề gì

Bạn dùng một màn hình ngoài ở công ty và một cái khác ở nhà. Mỗi lần rút cáp, macOS dồn hết cửa sổ sang màn hình laptop. Khi cắm lại, bạn phải kéo từng cửa sổ về chỗ cũ, từng màn hình nền một.

LayoutKeeper nằm trên thanh menu và ghi nhớ vị trí từng cửa sổ trên màn hình ngoài, **kể cả cửa sổ nằm ở màn hình nền (Space trong Mission Control) nào**. Khi cắm màn hình lại, mọi thứ trở về chỗ cũ chỉ với một cú nhấp, hoặc tự động.

> Ảnh chụp dùng dữ liệu mẫu. Ứng dụng có giao diện tiếng Anh và tiếng Trung giản thể, tự theo ngôn ngữ hệ thống.

## Tính năng

- **Mỗi màn hình một bố cục.** Màn hình được nhận diện theo phần cứng (EDID: hãng, model, số sê-ri). Màn hình ở nhà và ở công ty có bố cục riêng, không cần chọn tay.
- **Hoặc dùng chung một bố cục.** Nếu mỗi lần bạn chỉ cắm một màn hình ngoài, hãy chọn "mọi màn hình ngoài dùng chung một bố cục". Ở công ty hay ở nhà đều có cùng các màn hình nền và cửa sổ. Vị trí được lưu theo tỉ lệ màn hình nên khác độ phân giải vẫn khớp.
- **Đưa cửa sổ về đúng màn hình nền** (macOS 26 trở lên). Các cửa sổ từng ở chung một màn hình nền sẽ về lại chung một màn hình nền, giữ nguyên thứ tự, và hai nhóm không bao giờ bị dồn vào cùng một màn hình nền. Trên macOS cũ hơn, vị trí và kích thước vẫn được khôi phục trên màn hình nền hiện tại.
- **Tự thêm màn hình nền** (chế độ dùng chung, bật sẵn). Khi cắm vào, ứng dụng thêm các màn hình nền còn thiếu trong Mission Control. Ứng dụng chỉ xóa màn hình nền khi bạn cho phép. Nếu có gì không khớp, nó dừng lại và nhắc bạn làm tay. Không cần tắt SIP.
- **Phím độ sáng và âm lượng.** Phím độ sáng chỉnh màn hình đang có con trỏ chuột (tích hợp hoặc ngoài) và hiện chỉ báo trong suốt ở phía trên màn hình. Bạn cũng có thể bật "Độ sáng màn hình ngoài tự thay đổi theo màn hình tích hợp" để khi màn hình MacBook tự tăng giảm theo ánh sáng môi trường, màn hình ngoài sẽ tự tăng giảm cùng biên độ mà vẫn giữ độ lệch độ sáng riêng của từng màn hình. Phím âm lượng chỉnh âm lượng hệ thống của máy Mac (thiết bị phát âm thanh hiện tại) theo từng bước 3%, dù con trỏ chuột ở màn hình nào. Nếu bật "Phím âm lượng chỉnh loa màn hình" trong Cài đặt → Màn hình → Bàn phím (tính năng thử nghiệm, mặc định tắt), khi âm thanh phát qua HDMI hoặc DisplayPort của màn hình ngoài và macOS không chỉnh được âm lượng, phím âm lượng và phím tắt tiếng sẽ chỉnh loa của màn hình đó qua DDC. Điều khiển độ sáng bằng phần cứng (DDC) **chỉ hỗ trợ máy Mac Apple Silicon**. Nếu màn hình không phản hồi, ứng dụng làm tối bằng phần mềm. Khi BetterDisplay, MonitorControl hoặc Lunar đang chạy, LayoutKeeper nhường các phím cho chúng.
- **Đổi nguồn vào của màn hình từ thanh menu (thử nghiệm, mặc định tắt).** Sau khi bật trong Cài đặt → Màn hình → Thanh menu, mục "Chuyển nguồn vào" trong menu gửi lệnh DDC để đổi nguồn vào của màn hình (mặc định có DisplayPort 1/2, HDMI 1/2 và USB-C). Trong Cài đặt → Màn hình, bạn có thể đổi tên, ẩn nguồn vào, nhập giá trị theo sách hướng dẫn của màn hình hoặc dùng lệnh thay thế cho LG. Lần đổi đầu tiên trên mỗi màn hình sẽ hỏi xác nhận, và lần nào đổi màn hình duy nhất đang sáng của Mac cũng hỏi. Nhiều màn hình không nhận lệnh từ nguồn vào đang không dùng, nên có thể bạn cần dùng nút trên màn hình để đổi lại.
- **Nhiều bố cục có tên cho một màn hình**, ví dụ "Lập trình" và "Họp". Bạn đổi qua lại ngay trên thanh menu.
- **Lịch sử phiên bản.** Giữ 5 phiên bản gần nhất của mỗi màn hình để bạn quay lại.
- **Xem trước, hoàn tác bất cứ lúc nào.** Bạn thấy trước từng cửa sổ sẽ di chuyển thế nào, và mọi lần khôi phục đều hoàn tác được bằng một cú nhấp.
- **Không đoán mò.** Sau khi di chuyển mỗi cửa sổ, ứng dụng kiểm tra lại xem nó đã tới đúng chỗ chưa và hoàn lại nếu thất bại. Nếu không phân biệt được hai cửa sổ cùng tên, nó sẽ hỏi bạn.
- **Sắp xếp màn hình.** Nếu cùng một màn hình ngoài lúc đặt phía trên MacBook, lúc đặt bên cạnh, chỉ cần chọn vị trí (ngay phía trên / phải / dưới / trái) từ thanh menu, không cần kéo trong Cài đặt hệ thống. Các vị trí khác (căn trái, lệch…) có thể lưu thành vị trí tùy chỉnh. Bạn cũng có thể gắn từng cách sắp xếp với cổng vật lý trên thân máy Mac (như cổng USB-C bên trái, bên phải hoặc HDMI) để khi cắm vào cổng đó thì tự động chuyển sang vị trí tương ứng. Sau khi chuyển tay, bạn có 15 giây để bấm **Keep**, nếu không sẽ tự quay lại như cũ. Màn hình chính và độ phân giải giữ nguyên, và không kích hoạt khôi phục cửa sổ.
- **Chống ngủ (Keep Awake).** Thanh menu có 4 mức kèm chú thích ngắn gọn về điều kiện ngủ: **Tắt**, **Chỉ giữ hệ thống thức** (cho phép tắt màn hình; mở nắp rút sạc vẫn không ngủ, gập nắp khi cắm sạc hoặc màn hình ngoài thì không ngủ), **Giữ cả màn hình và hệ thống luôn bật**, và **Gập nắp rút sạc vẫn không ngủ** (giữ máy chạy ngay cả khi gập nắp, rút sạc và tháo màn hình ngoài; tự động khôi phục cài đặt ngủ mặc định khi tắt chế độ này hoặc thoát ứng dụng).
- **Lau bàn phím (Clean Keyboard).** Chọn **Lau bàn phím** trên thanh menu để khóa bàn phím rồi lau. Trong lúc khóa, các phím, phím đa phương tiện và phím tắt đều không có tác dụng, mỗi màn hình hiện đồng hồ đếm ngược. Bấm **Xong**, chờ hết giờ (30 giây đến 5 phút, mặc định 1 phút) hoặc giữ Esc 3 giây để mở khóa. Trong Cài đặt có thể khóa thêm cú nhấp chuột và bàn di chuột. Nút nguồn và Touch ID không khóa được.
- **Độ phân giải.** Lưu độ phân giải và tần số quét của từng màn hình ngoài từ mục **Độ phân giải** trên thanh menu. Khi cắm màn hình có thể không làm gì (mặc định), hỏi bạn trước hoặc tự chuyển. Sau khi chuyển, nếu không bấm **Giữ** trong 15 giây thì sẽ trở lại như cũ. Không tự chuyển khi BetterDisplay, MonitorControl hoặc Lunar đang chạy.
- **Sắp xếp cửa sổ.** ⌃⌥⌘T xếp các cửa sổ trên màn hình có con trỏ chuột thành lưới, ⌃⌥⌘U trả về chỗ cũ. Bật **Tự sắp xếp** cho một màn hình trong Cài đặt → Bố cục để cửa sổ được xếp lại mỗi khi mở, đóng hoặc thu nhỏ. Kéo một cửa sổ lên cửa sổ khác để đổi chỗ. Mặc định tắt.
- **Cảnh (Scenes).** Thoát một số ứng dụng, mở ứng dụng khác và đặt cửa sổ theo bố cục đã lưu trong một lần, từ thanh menu hoặc khi cắm màn hình.
- **Cửa sổ về chỗ cũ khi mở lại ứng dụng** (mặc định tắt, Cài đặt → Bố cục). Thoát ứng dụng rồi mở lại, cửa sổ quay về vị trí cũ.
- **Dọn màn hình nền trống.** Ở chế độ dùng chung, khi màn hình ngoài vừa rút để lại các màn hình nền trống trên màn hình tích hợp, LayoutKeeper hỏi bạn có muốn xóa không, hoặc tự xóa nếu bạn chọn như vậy trong Cài đặt → Bố cục. Chỉ xóa màn hình nền không có cửa sổ.
- **Phím tắt toàn cục:** ⌃⌥⌘S lưu, ⌃⌥⌘R khôi phục, ⌃⌥⌘Z hoàn tác. Có thể đổi hoặc tắt.
- **Tự động cập nhật** qua Sparkle. Bản cập nhật được kiểm tra chữ ký và giữ nguyên quyền Trợ năng.

<p align="center">
  <img src="docs/images/settings-layout.png" width="440" alt="Cài đặt: trang Bố cục, chế độ bố cục dùng chung và quản lý màn hình nền">
  <img src="docs/images/settings-display.png" width="440" alt="Cài đặt: trang Màn hình, sắp xếp màn hình và độ phân giải">
</p>

<p align="center">
  <img src="docs/images/display-arrangement-menu.png" width="520" alt="Thanh menu: sắp xếp màn hình">
  <img src="docs/images/display-arrangement-confirm.png" width="380" alt="Giữ cách sắp xếp này? Tự quay lại sau 15 giây">
</p>

## Cài đặt

1. Tải tệp `.dmg` từ [Releases](https://github.com/tumingke0/LayoutKeeper/releases/latest): chọn **AppleSilicon** cho chip dòng M, **Intel** cho Mac chip Intel.
2. Kéo LayoutKeeper vào thư mục Ứng dụng.
3. **Lần đầu mở**, nhấp chuột phải vào ứng dụng và chọn **Mở**. Bạn cũng có thể bấm "Vẫn mở" trong Cài đặt hệ thống → Quyền riêng tư & Bảo mật. Cần bước này vì ứng dụng tự ký, chưa được Apple công chứng.
4. Làm theo hướng dẫn 3 bước: cho phép **Trợ năng**, chọn có khởi động cùng máy không, rồi lưu bố cục đầu tiên.

**Cập nhật:** dùng thanh menu → "检查更新…" (Kiểm tra cập nhật). Mặc định ứng dụng tự kiểm tra mỗi ngày một lần. Mọi phiên bản đều ký bằng cùng một chứng chỉ, nên sau khi cập nhật bạn không phải cấp quyền lại.
Nếu bạn đang dùng 0.6.0 hoặc cũ hơn, hãy cài tay bản mới một lần cuối và cấp lại quyền Trợ năng. Nếu công tắc đã bật mà không hoạt động, hãy xóa LayoutKeeper bằng nút "−" rồi thêm lại.

## Cách dùng

1. Sắp xếp cửa sổ trên các màn hình nền của màn hình ngoài.
2. Biểu tượng trên thanh menu → "保存当前布局" (Lưu bố cục hiện tại), hoặc nhấn ⌃⌥⌘S.
3. Lần sau cắm màn hình đó, một thông báo nhỏ hiện ở góc trên bên phải. Bấm "恢复布局" (Khôi phục bố cục), hoặc nhấn ⌃⌥⌘R.
4. Không ưng ý? Nhấn ⌃⌥⌘Z để hoàn tác.

Khi cắm màn hình (Cài đặt → Bố cục):
- **Hỏi trước** (mặc định): một thông báo có thể đóng hiện ở góc trên bên phải, và không có gì di chuyển cho tới khi bạn bấm.
- **Tự động khôi phục**: đợi màn hình và cửa sổ ổn định rồi mới khôi phục.
- **Tắt**: chỉ khôi phục thủ công.

Chi tiết xem [docs/USABILITY.md](docs/USABILITY.md) (tiếng Trung).

## Yêu cầu

- macOS 14 trở lên. Đưa cửa sổ về đúng màn hình nền cần **macOS 26 trở lên** (đã thử trên macOS 27.0).
- Quyền Trợ năng. Không cần quyền Ghi màn hình hay Giám sát đầu vào.
- Mỗi lúc chỉ **một** màn hình ngoài.
- Bật "Màn hình có các Space riêng biệt" trong Cài đặt hệ thống → Màn hình nền & Dock (mặc định đã bật).

## Hạn chế

- Việc chuyển cửa sổ giữa các màn hình nền dùng API riêng của macOS, có thể ngừng hoạt động sau khi cập nhật hệ thống. Ứng dụng tự kiểm tra khi khởi động và tắt tính năng này nếu cần. Khôi phục trên cùng màn hình nền không bị ảnh hưởng.
- Cửa sổ Finder không chuyển được sang màn hình nền khác, nhưng vị trí và kích thước vẫn được khôi phục.
- Ứng dụng không mở hay thoát ứng dụng khác, không khôi phục tab hay thứ tự chồng cửa sổ. Cửa sổ toàn màn hình, Split View và thu nhỏ sẽ bị bỏ qua.
- Chỉnh độ sáng bằng phần cứng chỉ có trên Apple Silicon. Một số màn hình, bộ chuyển đổi, dock và cổng HDMI không hỗ trợ DDC. Đổi nguồn vào và âm lượng loa màn hình cũng cần DDC, và một số màn hình không phản hồi các lệnh này.

## Câu hỏi thường gặp

**Ứng dụng có thu thập dữ liệu không?** Chỉ một lượt đếm ẩn danh mỗi ngày. Mỗi ngày một lần, ứng dụng gửi một yêu cầu tới GoatCounter gồm phiên bản và số bản dựng, loại chip, phiên bản macOS, số màn hình (1, 2 hoặc từ 3 trở lên) và một mã ngẫu nhiên tạo trên máy Mac của bạn. Ứng dụng không gửi tiêu đề cửa sổ, tên ứng dụng, bố cục, tên màn hình hay số sê-ri. Truy cập mạng còn lại chỉ là kiểm tra cập nhật, chỉ kết nối tới GitHub và có thể tắt trong Cài đặt. Bố cục chỉ lưu trên máy Mac của bạn tại `~/Library/Application Support/LayoutKeeper/`.

**Vì sao có cửa sổ bị đánh dấu "cần xác nhận"?** Một ứng dụng có nhiều cửa sổ cùng tiêu đề, và LayoutKeeper không đoán. Hãy chọn đúng cửa sổ trong phần xem trước.

**Vì sao macOS 14/15 không khôi phục được giữa các màn hình nền?** Giao diện hệ thống cũ bị chặn từ macOS 14.5, còn giao diện mới chỉ có từ macOS 26.

**Gỡ cài đặt thế nào?** Thoát ứng dụng, xóa `LayoutKeeper.app` và `~/Library/Application Support/LayoutKeeper/`, rồi chạy `defaults delete local.layoutkeeper.app`. Cuối cùng gỡ nó khỏi Mục đăng nhập và Trợ năng trong Cài đặt hệ thống.

**Trước đây tên là SpacePort?** Đúng vậy. Ứng dụng đổi tên ở bản 0.4.0 và sao chép dữ liệu cũ trong lần chạy đầu tiên.

## Tự build từ mã nguồn

Cần Xcode 16 trở lên (Swift 6).

```sh
git clone https://github.com/tumingke0/LayoutKeeper.git
cd LayoutKeeper
./scripts/test.sh     # tùy chọn: chạy kiểm thử
./scripts/build.sh    # tạo build-products/LayoutKeeper.app
open build-products/LayoutKeeper.app
```

Nếu keychain có chứng chỉ "LayoutKeeper Self-Signed", bản build sẽ dùng nó để ký. Nếu không, bản build được ký ad-hoc, và sau mỗi lần build lại bạn cần xóa rồi thêm lại ứng dụng trong Trợ năng. Chi tiết kỹ thuật xem [docs/DEVELOPMENT.md](docs/DEVELOPMENT.md).

## Đóng góp

Hoan nghênh Issue và Pull Request, xem [CONTRIBUTING.md](CONTRIBUTING.md). Khi báo lỗi, vui lòng ghi phiên bản macOS (kèm số build) và đính kèm báo cáo từ Cài đặt → 诊断 → 一键自检 (tự kiểm tra). Báo cáo không chứa tiêu đề cửa sổ.

## Ghi nhận

- [AltTab](https://github.com/lwouis/alt-tab-macos) (GPL-3.0): ý tưởng tìm cửa sổ trên các màn hình nền khác. Phần cài đặt là độc lập.
- [yabai](https://github.com/koekeishiya/yabai) (MIT): ý nghĩa các cờ cửa sổ của WindowServer.
- [MonitorControl](https://github.com/MonitorControl/MonitorControl) (MIT): tham khảo cho điều khiển DDC.
- [m1ddc](https://github.com/waydabber/m1ddc) (MIT): tham khảo cách ghép màn hình với kênh DDC và lệnh nguồn vào của LG.
- SnapBack: ý tưởng khôi phục khi cắm màn hình.

Xem thêm [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Giấy phép

[GPL-3.0-only](LICENSE). Copyright (C) 2026 LayoutKeeper contributors.
