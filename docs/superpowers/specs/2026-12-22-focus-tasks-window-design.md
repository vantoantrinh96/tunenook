# Cửa sổ Focus + Tasks thay cho popover — design

Mockup: https://claude.ai/artifact/WfSU2zXQbcDFgHjPbjvLvG (các khung không có chữ "(Cũ)").
Chữ tiếng Việt trong mockup chỉ là chú thích; app vẫn dùng tiếng Anh.
Mục đánh dấu **[mình chọn]** là quyết định của người viết, người dùng chưa nói trực tiếp.

## Vì sao
Popover trùng việc với những thứ đã có: macOS có trình phát Now Playing, menu bar đã hiện thời
gian đếm ngược. Người dùng chỉ cần nhìn đếm ngược trên menu bar; mọi thao tác khác nên mở cửa sổ TuneNook.

## Mục tiêu / không làm
- Mục tiêu: bấm icon menu bar ra một menu ngắn; cửa sổ chính có hai mục **Focus** (timer + nhạc)
  và **Tasks** (topic + task + progress); timer là phần nổi bật nhất; tắt hẳn được nhạc để trình
  phát của macOS biến mất; thêm nguồn nhạc mới không phải đổi bố cục.
- Không làm: tích hợp Spotify; shuffle, repeat, lời bài hát, hàng chờ; đổi model SwiftData, sync,
  MCP, luật timer; đổi bố cục cửa sổ Settings.
- Anti-goal: còn hai nơi cùng điều khiển timer/nhạc; bấm ▶ ở task làm cửa sổ tự đóng;
  YouTube Music đang chạy ổn bị hỏng.

## Các cách đã cân nhắc
- **1. Dựng giao diện mới trên phần lõi hiện có** — người dùng chọn. `TimerEngine`, `RadioPlayer`,
  `YouTubeMusicPlayer`, model giữ gần như nguyên. Sau này thêm Spotify vẫn phải sửa vài chỗ ở phần nhạc.
- 2. Làm khung chung cho nguồn nhạc trước — nhiều việc, dễ hỏng YouTube Music, chưa biết Spotify cần gì.
- 3. Hai đợt phát hành, đợt đầu giữ popover — an toàn hơn nhưng có thời gian hai giao diện trùng nhau.

## Thiết kế

### Menu bar
```
Open TuneNook
Sync needs attention…     (chỉ khi sync.status.needsAttention; mở Settings tab Sync)
──────────
Check for Updates…        (mờ khi updater.canCheckForUpdates = false)
Settings…             ⌘,
──────────
Quit TuneNook         ⌘Q
```
- `MenuBarExtra` đổi sang `.menuBarExtraStyle(.menu)`. Nhãn (`MenuBarLabel`: icon, đếm ngược) giữ nguyên.
- Open và Settings phải đưa cửa sổ lên trước app khác, như `OpenSettingsButton` đang làm.
- Phím tắt toàn cục bật/tắt timer giữ nguyên.
- Xoá popover cùng phần chỉ phục vụ nó: `MenuBarView`, `MenuBarWindowFit` và test.

### Cửa sổ và icon Dock
- Sidebar: **Focus**, **Tasks**; nút **Settings** (⌘,) ghim ở đáy. Mở app lần đầu vào Focus; đóng rồi
  mở lại trong cùng lần chạy thì giữ mục đang chọn. **[mình chọn]**
- Cỡ mặc định 1000×820, tối thiểu khoảng 860×600; nhỏ hơn mặc định thì nội dung cuộn, vòng timer co lại. **[mình chọn]**
- Icon Dock chỉ hiện khi cửa sổ chính đang mở (tính cả thu nhỏ), bằng cách đổi activation policy
  `.regular` / `.accessory`; vẫn giữ `LSUIElement`. Đóng cửa sổ: icon ẩn, timer và nhạc chạy tiếp,
  cửa sổ Settings đang mở không bị đóng theo. Chỉ mở Settings thì không hiện icon Dock. Khi khởi động
  app, cửa sổ chính không tự mở (như hiện tại).

### Màn Focus — timer
```
   ╭───────────╮    Focusing on
  │   Focus     │   ○ Ôn bài 20/12                  [≡]
  │   25:00     │   ● Learn   ♪ 5/4
  │   ●○○○      │   [      Start Focus      ] [Stop]
   ╰───────────╯    ◔ Today 125 / 300 min     🔥 0
```
- Vòng tròn đầy lúc bắt đầu và ngắn dần theo thời gian còn lại, màu theo phase (`engine.phase.tint`).
  Trong vòng: tên phase, thời gian, chấm chu kỳ.
- Nút giữ đúng hành vi popover: Start Focus / Start Break / Pause / Resume; **Stop** chỉ hiện khi phiên
  focus đang chạy hoặc tạm dừng; giờ nghỉ thì thay bằng **Skip**.
- Tick xong task, menu [≡] chọn task, Clear Task, hộp xác nhận đổi task: giữ như popover. Chưa chọn task: "No task selected".
- Space bật/tắt timer khi đang ở màn Focus, nhưng gõ dấu cách trong ô tìm nhạc phải ra dấu cách.
- Thẻ Today có cả streak và số freeze (nếu có); bấm vào thì sang Tasks với Progress mở sẵn. **[mình chọn]**

### Màn Focus — nhạc
- Hàng nút chọn nguồn: `Radio`, `YouTube Music`, dựng từ danh sách nguồn nên thêm nguồn là thêm một nút.
  Chọn nút chỉ đổi phần đang xem (`MusicSources.shown`), nhạc đang phát không đổi.
- Không đưa nút "Spotify · sắp có" vào app thật cho đến khi có tính năng. **[mình chọn]**
- **Radio**: lưới mọi trạm trong `stations.json` (icon `symbol`, tên, mô tả). Bấm là phát, kể cả khi trạm đó đang được chọn
  sẵn mà radio tắt; trạm đang phát được đánh dấu.
- **YouTube Music**, từ trên xuống: ô tìm / dán link, rồi hàng 5 ảnh bìa.
  - Đang phát: bìa đang phát (có viền) + tối đa 4 gợi ý. Chưa phát: tối đa 5 gợi ý. Có Refresh, đang tải, lỗi + thử lại như hiện nay.
  - Gõ chữ hoặc dán link: kết quả / thẻ link thay chỗ hàng bìa, hành vi như `ChooseMusicView`. Chọn xong thì
    phát, xoá ô tìm, hàng bìa trở lại. Bỏ cửa sổ "Choose music".
  - Chưa đăng nhập: nút vẫn hiện, nội dung là lời mời kèm nút mở cửa sổ đăng nhập. **[mình chọn]**
  - Hết phiên đăng nhập: thông báo + "Sign in again in Settings"; bài đang phát vẫn điều khiển được.

### Thanh phát nhạc
```
[bìa] Tên bài        (AirPlay) ⏮ ▶ ⏭ 🔊                 [■ Stop]
      Nghệ sĩ         26:56 ━━━━━━━━━●── -2:03
```
- Nổi ở đáy màn Focus, chỉ ở màn này. Phần nhạc cuộn bên trên, không bị che dòng cuối.
- Hiện **nguồn phát gần nhất** (`MusicSources.active`), kể cả khi đang xem danh sách của nguồn kia.
- Hiện từ lúc nhạc được phát cho tới khi bấm Stop, đăng xuất YouTube khi nó là nguồn gần nhất, hoặc thoát app.
  Tạm dừng (bằng tay hoặc do timer) vẫn giữ thanh.
- YouTube: tua được, đang tải thì hiện vòng xoay, lỗi hiện trên thanh. AirPlay chỉ hiện với YouTube và khi có thiết bị, như hiện nay.
- Radio: ⏮ ⏭ đổi trạm, "Live · nguồn" / "Connecting…" / lỗi / trạng thái giờ nghỉ như `RadioPanel`; không tua.
- **Âm lượng** (mới): bấm 🔊 ra thanh trượt 0–100%, dùng chung cho mọi nguồn, nhớ giữa các lần mở, mặc định 100%,
  không sync. Âm lượng thật = mức người dùng × mức của luật giờ nghỉ (30% khi "Lower the volume"), nên hết giờ nghỉ trở về đúng mức đã chọn.
  - Mức của luật phải về 1 khi hết giờ nghỉ và khi Stop, kể cả lúc nhạc đang tắt. Hiện `YouTubeMusicRules` trả `.leaveAlone`
    nếu YouTube bị pause tay trong giờ nghỉ, nên mức 30% bị giữ lại.
  - Nhãn "softer for the break" dựa vào mức của luật, không dựa vào `radio.volume < 0.99` như hiện nay.

### Stop nhạc
- Khác Pause: tắt cả hai nguồn, gỡ TuneNook khỏi Now Playing của macOS, ẩn thanh phát.
  - YouTube: dùng `YouTubeMusicPlayer.stop()` (đưa trang ẩn về `about:blank`; thẻ Now Playing là do trang đó tạo).
  - Radio: `stop()`, rồi xoá `nowPlayingInfo`, đặt `playbackState = .stopped` và bỏ trạng thái `claimed` trong
    `NowPlayingController`. Hiện tại nó báo `.paused` nên thẻ còn nằm lại.
- Xoá trạng thái chờ phát lại của `MusicDirector` (`suspended`, `youtubeSuspended`): timer chạy tiếp cũng không bật lại nhạc.
- Sau Stop, phím media không tự bật nhạc; phải bấm một bài hoặc trạm. Các handler radio trong `NowPlayingController`
  hiện gọi `toggle()`/`play()` vô điều kiện nên cần chặn.
- Đăng xuất YouTube khi nó là nguồn gần nhất cũng bỏ `claimed`, để `resetToRadio()` không làm hiện thẻ radio.
- Không ảnh hưởng timer. Cần thử tay xem thẻ macOS mất ngay không; nếu còn sau vài giây với YouTube thì huỷ hẳn web view ẩn thay vì chỉ `about:blank`.

### Màn Tasks
```
(All) (● Work) (● Learn 1) (+)
[ Add a task…            ] [● Learn ▾] [Today|Tomorrow] [♪ 1 ±] [Add]
Overdue (n)        (ẩn khi rỗng)
Today (n)
  ● Learn
    ○ Ôn bài 20/12                         ♪ 5/4  ▶
  ● Work
    Nothing for today.
Tomorrow (n)
▸ Done
▸ Progress
```
- Nút topic lọc danh sách; mặc định **All**; số là task chưa xong; nhiều topic thì xuống dòng. **+** mở `TopicEditor`.
  Chuột phải: Edit…, Merge into…, Delete… với hộp xác nhận như `TopicSidebar`. Tạo topic thì chọn nó; gộp thì chọn
  topic đích; topic bị xoá (kể cả từ agent hay sync) thì về All.
- **All**: trong mỗi nhóm ngày, task gom theo topic (thứ tự tạo topic). Today hiện mọi topic, topic trống có một dòng mờ;
  Overdue và Tomorrow chỉ hiện topic có task. Done là một danh sách chung, mới xong lên đầu, mỗi dòng có chấm màu topic. **Chọn một topic**: như danh sách hiện tại, không có tiêu đề topic.
- Thêm task khi ở All: có thêm menu chọn topic, mặc định topic vừa được thêm task lần trước, chưa có thì topic đầu tiên. Khi đang chọn
  một topic thì không cần menu. Chưa có topic nào: thay bằng lời mời tạo topic. **[mình chọn]**
- Task không có topic (nếu có trong dữ liệu) hiện dưới nhóm "No topic" ở All, không bị ẩn. **[mình chọn]**
- Bấm ▶ bắt đầu focus và **ở lại màn Tasks**, cửa sổ không đóng (bỏ `dismissWindow` trong `TaskRow`).
- Các luật hiện có giữ nguyên: nhóm ngày, khoá task cũ, Edit, Move to, Delete, đổi ngày lúc nửa đêm.
- **Progress**: khối thu gọn ở cuối, nhớ trạng thái mở, mặc định đóng. Nội dung là `StatsContent` hiện có, tính trên mọi topic
  dù đang lọc, trừ thẻ "Menu bar icons" (Settings → Rewards đã có sẵn `IconCollectionView`).

### Chữ cần sửa theo
Dòng "press play in the menu bar" trong Settings → Music; các chỗ nhắc popover và trang Progress trong README.

## Kiểm tra
- Unit test: danh sách theo topic trong từng nhóm ngày; lựa chọn topic khi xoá/gộp; topic mặc định khi thêm task; chọn bìa
  (5 ô); âm lượng = người dùng × luật; Stop xoá trạng thái chờ và thông tin Now Playing; hiện/ẩn thanh phát. Test cũ liên quan
  popover và `SidebarItem` được bỏ hoặc viết lại.
- Thử tay: thẻ Now Playing biến mất sau Stop với cả hai nguồn; Dock/Cmd+Tab khi mở, thu nhỏ, đóng cửa sổ, và khi
  Settings còn mở; Space trong ô tìm nhạc; menu AirPlay mở đúng chỗ; light và dark mode; cửa sổ ở cỡ nhỏ nhất.

## Để người làm tự quyết
Chia file/view, cách gộp danh sách task và Progress vào một vùng cuộn, hiệu ứng, khoảng cách và màu chính xác
(mockup là hướng, ưu tiên control chuẩn của macOS), vị trí lưu mức âm lượng, thứ tự commit.
