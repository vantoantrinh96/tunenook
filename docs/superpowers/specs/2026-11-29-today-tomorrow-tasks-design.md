# Task chỉ cho hôm nay / ngày mai — design ngắn

## Vì sao
TuneNook dành cho việc ngắn hạn, khác app reminder hay lịch (vốn dài hạn). Người dùng
tập trung giải quyết việc trong ngày và vẫn ghi trước được việc ngày mai. Vì vậy mọi
task phải có deadline là hôm nay hoặc ngày mai, và danh sách chia theo ngày.

## Mục tiêu / không làm
- Mục tiêu: deadline bắt buộc, chỉ Hôm nay / Ngày mai, ở mọi chỗ tạo/sửa task (thanh
  thêm task, sheet Edit, MCP). Danh sách chia nhóm Overdue → Today → Tomorrow, phần Done
  thu gọn. Task đã xong và đã quá hạn thì không bỏ tick được.
- Không làm: sửa dữ liệu task cũ (không migration); đổi model SwiftData hay sync; đổi
  trang Progress.
- Anti-goal: thêm task chậm hơn hiện tại; task quá hạn lẫn vào nhóm Today.

## Các cách đã cân nhắc
- **1. Chia nhóm lúc hiển thị + chặn ở cả 3 chỗ (thanh thêm task, Edit, MCP)** — đã chọn:
  không đổi dữ liệu, qua nửa đêm tự chuyển nhóm, không còn cửa lách luật.
- 2. Như 1 nhưng để nguyên MCP — agent vẫn tạo task không deadline / deadline xa, bỏ tick task đã khoá.
- 3. Như 1 + tự gán deadline cho task cũ — đụng dữ liệu đang sync iCloud, sai khó quay lại.
- Task quá hạn: chọn nhóm "Overdue" riêng (không gom vào Today vì khó phân biệt).

## Thiết kế

### Danh sách task
```
Overdue (2)
  ○ Viết báo cáo            ⚠ Overdue · yesterday
  ○ Task cũ                 ⚠ No deadline
Today (3)
  ○ ...
Tomorrow (1)
  ○ ...
▸ Done
```
- Xếp nhóm cho task chưa xong, so với đầu ngày hôm nay:
  - **Overdue**: deadline trước hôm nay, **hoặc không có deadline** (task cũ, để review lại).
  - **Today**: deadline là hôm nay.
  - **Tomorrow**: deadline từ ngày mai trở đi (deadline xa chỉ có ở task cũ; nhãn hiện ngày cụ thể).
- Tiêu đề nhóm có số task: "Overdue (2)", "Today (3)", "Tomorrow (1)". Done không có số.
- Overdue ẩn khi rỗng. Today/Tomorrow luôn hiện; rỗng thì một dòng gợi ý mờ.
- **Done** thu gọn mặc định (bấm để mở), task mới xong lên đầu.
- Qua nửa đêm hoặc khi đổi múi giờ, danh sách tự xếp lại (`NSCalendarDayChanged`, `NSSystemTimeZoneDidChange`).
- Logic xếp nhóm và luật khoá là hàm thuần để unit test.

### Thanh thêm task
```
[ Add a task…                 ] [ Today | Tomorrow ] [♪ 1 ±] [Add]
```
- Thay nút lịch/popover bằng control 2 lựa chọn, mặc định **Today**. Gõ + Enter vẫn tạo task Today.
- Sau khi Add, giữ nguyên lựa chọn ngày (để ghi liền nhiều việc cho ngày mai); qua nửa đêm reset về Today.

### Sheet Edit
- Deadline là control Today | Tomorrow (bỏ toggle và lịch). Task quá hạn/không deadline mở ra
  thì chưa chọn ngày nào ("Pick a day to move it"); Save chỉ đổi deadline khi người dùng chọn
  một ngày khác ngày hiện tại (sửa sau review, 2026-11-29).
- Task bị khoá (xem dưới): control deadline bị vô hiệu.

### Khoá task đã xong
- Bị khoá khi: đã xong **và** cả ngày deadline lẫn ngày tick xong đều trước hôm nay. Tick nhầm
  một task Overdue vẫn bỏ tick được trong ngày đó (quyết định sau review, 2026-11-29).
- Nút tick bị vô hiệu, có tooltip giải thích. MCP `update_task` với `done: false` trên task
  này trả lỗi.

### Dòng task
- Thêm menu chuột phải "Move to Today" / "Move to Tomorrow" cho task chưa xong, để review
  nhóm Overdue nhanh mà không mở sheet.

### MCP
- `create_task`: `deadline` bắt buộc, phải là hôm nay hoặc ngày mai.
- Timestamp ISO được tính theo ngày ghi trong chính nó (theo offset của nó); lỗi ghi rõ hai ngày hợp lệ.
- `list_tasks` trả thêm `group` (overdue/today/tomorrow/done) và `locked`.
- `update_task`: `deadline: null` bị từ chối; deadline mới phải là hôm nay/ngày mai;
  bỏ tick task bị khoá bị từ chối.
- Cập nhật mô tả trong `MCPToolCatalog`.

## Quyết định của builder (mình chọn, có thể sửa)
- Nhãn giao diện giữ tiếng Anh như phần còn lại của app (Overdue / Today / Tomorrow / Done).
- Task đã xong không có deadline thì khoá theo ngày tick xong.
- Thứ tự trong nhóm: Today/Tomorrow theo `createdAt`; Overdue theo deadline cũ nhất trước,
  task không deadline xếp cuối.
- `DeadlinePreset` bỏ `nextWeek`, chỉ còn `today`, `tomorrow`.
- Menu "Move to Today / Tomorrow" là đề xuất thêm của mình.
