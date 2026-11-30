# YouTube Music trong TuneNook — design

## Vì sao
Focus Radio chỉ có vài kênh SomaFM cố định. YouTube Music có nguồn nhạc đa dạng hơn nhiều, để
user tự chọn nhạc đúng gu của mình khi tập trung. User đăng nhập YouTube Music trong Settings,
mở app là có sẵn vài gợi ý lofi, không ưng thì tự tìm bài khác.

Tham khảo: [Kaset](https://github.com/sozercan/kaset) (MIT) — app YouTube Music native cho macOS.
Được phép đọc và mượn code có ghi nguồn (giữ notice MIT trong file mượn).

## Mục tiêu / không làm / anti-goal
- **Mục tiêu**
  - Đăng nhập / đăng xuất YouTube Music trong Settings → Music.
  - Popover có hai nguồn: Radio và YouTube Music. Mỗi lúc chỉ một nguồn phát.
  - Khoảng 5 gợi ý lofi lấy bằng tìm kiếm thật khi mở app (không chọn sẵn, vì bài có thể bị xoá).
  - Cửa sổ "Chọn nhạc": ô tìm kiếm + danh sách gợi ý; bấm là phát.
  - Điều khiển: play/pause, next, previous, thanh thời gian; phím media và Control Center theo
    nguồn đang phát.
  - Giờ nghỉ: YouTube Music luôn dừng.
- **Không làm (bản này)**: thư viện cá nhân (playlist của user, bài đã thích), like/dislike,
  tạo playlist, lời bài hát, hàng đợi tự sắp xếp, sync lựa chọn nhạc qua iCloud, MCP điều khiển
  YouTube Music (agent hiện cũng không điều khiển radio).
- **Anti-goal**
  - Nhạc tự bật khi user không bấm play (trái nguyên tắc hiện có của app).
  - Radio và YouTube Music cùng kêu một lúc.
  - Lấy media key của app khác khi user chưa từng phát nhạc trong TuneNook.
  - Lưu hay gửi cookie / thông tin tài khoản Google đi bất cứ đâu ngoài các request tới
    `music.youtube.com`.
  - Lỗi YouTube (đổi API, mất mạng) làm hỏng timer hoặc radio.

## Ràng buộc
- macOS 14+, SwiftUI, app sandbox (đã có `network.client`). Phân phối qua GitHub + Sparkle,
  không qua App Store.
- Cách làm không chính thức: dùng API nội bộ InnerTube và DOM của music.youtube.com, có thể vỡ
  bất cứ lúc nào khi YouTube thay đổi. Code phải cô lập phần phụ thuộc YouTube để sửa nhanh, và
  khi vỡ thì báo lỗi gọn chứ không crash.
- Tài khoản không Premium sẽ có quảng cáo (do trang web YouTube Music phát). Chấp nhận.
- Nội dung có DRM chỉ phát được qua WebKit, không qua AVPlayer.

## Các cách đã cân nhắc
- **A. Giống Kaset: InnerTube API cho tìm kiếm + WKWebView ẩn để phát** — **đã chọn**.
  Premium được tính, phát được nội dung DRM, có autoplay bài tương tự, có code tham khảo. Đổi lại
  là phụ thuộc API/DOM không chính thức.
- B. Chỉ WebView, đọc kết quả tìm kiếm từ HTML — không cần tự ký header nhưng còn dễ vỡ hơn, chậm,
  khó lọc playlist/mix.
- C. YouTube Data API + OAuth + IFrame player — hợp lệ nhưng quota cả app ~100 lượt tìm/ngày, OAuth
  phải qua Google duyệt, trình phát là YouTube thường (không Premium, có quảng cáo), nhiều video
  chặn nhúng.
- Loại: lấy link stream phát bằng AVPlayer (kiểu yt-dlp) — vỡ liên tục, không phát DRM, vi phạm rõ nhất.

## Thiết kế

### 1. Đăng nhập (Settings → Music)
- Tab Music thêm section **YouTube Music** phía trên các luật giờ nghỉ.
  - Chưa đăng nhập: dòng giải thích ngắn + nút **Sign in to YouTube Music**.
  - Đã đăng nhập: avatar + tên tài khoản + nút **Sign Out**.
- Bấm Sign in → mở cửa sổ có WKWebView tải trang đăng nhập Google, sau đó chuyển về
  `https://music.youtube.com`. Khi cookie `__Secure-3PAPISID` (hoặc `SAPISID`) xuất hiện trong
  cookie store của domain `.youtube.com`, cửa sổ tự đóng, trạng thái thành *đã đăng nhập*.
- Cookie nằm trong `WKWebsiteDataStore.default()` (bền, trong container sandbox). Cùng data store
  được dùng cho WebView phát nhạc, nên trình phát dùng đúng tài khoản/Premium.
- Tên + avatar lấy từ endpoint InnerTube `account/account_menu` sau khi đăng nhập; lỗi thì chỉ hiện
  "Signed in".
- Sign Out: dừng YouTube Music, xoá dữ liệu website của các domain google/youtube trong data store,
  xoá gợi ý đã cache, popover quay về Radio.
- API trả 401/403 → trạng thái thành *phiên hết hạn*, Settings hiện nút đăng nhập lại; popover
  hiện "Sign in again in Settings".

### 2. Popover
```
┌──────────────────────────────────┐
│ [ Radio | YouTube Music ]        │
│ ▶  Lofi Girl – Snowfall          │
│    1:42 ━━━━━━○──── 3:10         │
│    ⏮   ⏯   ⏭         Choose music │
└──────────────────────────────────┘
```
- Thêm segmented control **Radio | YouTube Music** ở đầu khu nhạc. Lựa chọn được nhớ
  (UserDefaults, không sync). Chưa đăng nhập thì không hiện segmented, giữ nguyên RadioPanel như cũ.
- Tab Radio: RadioPanel hiện tại, không đổi.
- Tab YouTube Music:
  - Chưa chọn bài: dòng "Pick something to play" + nút **Choose music**.
  - Đang có bài: ảnh bìa nhỏ, tên bài, nghệ sĩ; thanh thời gian (kéo để seek); ⏮ ⏯ ⏭;
    nút **Choose music**.
  - Đang tải: spinner nhỏ thay nút ⏯. Lỗi: một dòng lỗi màu đỏ.
- Phát một nguồn sẽ dừng nguồn kia (ví dụ đang nghe radio mà bấm một bài YouTube thì radio stop).
  Chỉ đổi segmented thì không dừng gì.

### 3. Cửa sổ "Choose music"
```
┌─ Choose music ──────────────────────┐
│ 🔍 [ Search songs, artists...     ] │
│                                     │
│ Suggestions for focus               │
│  ▶ lofi hip hop – beats to study    │
│  ▶ Chill lofi – rainy night         │
│  ▶ ...                              │
└─────────────────────────────────────┘
```
- Cửa sổ SwiftUI riêng (`Window` scene), mở từ nút Choose music, đưa lên trước app khác như
  Settings (xem fix `8a755f9`).
- **Gợi ý**: khi app mở và đã đăng nhập (và khi vừa đăng nhập xong), chạy một lượt tìm kiếm
  InnerTube với từ khoá `lofi`, lọc kết quả playlist (dùng `params` filter playlist của
  YouTube Music; nếu không lọc được thì lấy cả song/video). Lấy 5 kết quả đầu, giữ trong bộ nhớ
  suốt phiên chạy app. Lỗi → không có mục gợi ý, chỉ còn ô tìm kiếm, kèm nút "Try again".
- **Tìm kiếm**: gõ xong debounce ~400 ms rồi gọi InnerTube `search`. Kết quả thay chỗ gợi ý; xoá
  ô tìm kiếm thì gợi ý quay lại. Hiện tối đa ~20 kết quả, gồm bài hát và playlist, mỗi dòng có
  ảnh bìa, tên, nghệ sĩ/kênh, thời lượng (bài) và nhãn "Playlist" (playlist).
- Bấm một dòng → phát ngay, chuyển popover sang tab YouTube Music. Cửa sổ vẫn mở.
- Playlist phát từ bài đầu theo thứ tự playlist. Bài lẻ: hết bài thì để autoplay của YouTube Music
  phát tiếp bài tương tự.

### 4. Phát nhạc (WebView ẩn)
- Một `WKWebView` duy nhất, sống suốt đời app (tạo lười khi lần đầu phát), không gắn vào cửa sổ
  nào nhìn thấy được (nếu WebKit đòi view trong window để phát, dùng một window offscreen trong
  suốt — theo cách Kaset làm).
- Phát: lần đầu load `https://music.youtube.com/watch?v=<id>` hoặc `?list=<playlistId>`. Các lần sau
  ưu tiên điều hướng trong SPA (theo Kaset: `resolveCommand` watchEndpoint), lỗi thì load URL đầy đủ.
- Điều khiển bằng `evaluateJavaScript`: play, pause, next, previous, seek (gán `currentTime` của
  thẻ `<video>`), âm lượng.
- Trạng thái: user script inject vào trang, gửi `STATE_UPDATE` qua `webkit.messageHandlers` mỗi khi
  thay đổi và ~1 giây/lần khi đang phát: `isPlaying`, `currentTime`, `duration`, `title`, `artist`,
  `artworkURL`, `videoId`. Native giữ trong một `@Observable YouTubeMusicPlayer`.
- Phát khi chưa có thao tác người dùng: WebView cấu hình
  `mediaTypesRequiringUserActionForPlayback = []`.
- Mọi selector DOM và tên hàm JS nằm trong một file script duy nhất để sửa nhanh khi YouTube đổi.

### 5. Luật nhạc theo timer
- Khi nguồn đang phát là YouTube Music:
  - Bắt đầu nghỉ (`breakTime`): **luôn pause**, bỏ qua luật giờ nghỉ đang chọn. Hết nghỉ không tự
    phát lại; user bấm ▶ để nghe tiếp đúng chỗ đó.
  - Timer pause → pause nhạc và nhớ là "bị tạm dừng theo timer"; timer resume → phát tiếp.
  - Timer stop giữa chừng → pause.
  - `focusReady` khi đang phát → để yên; khi đang bị tạm dừng theo timer → không phát lại.
  - *(quyết định của người viết)* "Luôn pause" chỉ áp dụng lúc giờ nghỉ **bắt đầu**. Nếu user tự bấm
    play trong giờ nghỉ, rồi pause và resume timer, nhạc phát tiếp như timer pause/resume thường.
    `SessionCoordinator.runningScheduled` hiện gửi `.breakTime` cho cả hai trường hợp, nên cần tách
    "nghỉ bắt đầu" và "nghỉ tiếp tục" (thêm case cho `MusicMoment` hoặc cờ trong `MusicDirector`).
- Radio giữ nguyên toàn bộ luật cũ.
- Settings → Music: dưới picker luật giờ nghỉ, thêm footer "YouTube Music always stops when a
  break starts."
- Hiện thực: `MusicDirector` biết nguồn đang hoạt động; logic quyết định cho YouTube Music viết
  thành hàm thuần (như `MusicRules.command`) để test được.

### 6. Phím media & Control Center
- `NowPlayingController` phục vụ nguồn đang hoạt động (nguồn phát gần nhất). Với YouTube Music:
  ⏯ play/pause, ⏭/⏮ next/previous bài; `nowPlayingInfo` có tên bài, nghệ sĩ, ảnh bìa, thời lượng,
  thời điểm hiện tại; hỗ trợ seek từ Control Center.
- WebKit có thể tự đẩy Media Session của trang lên Now Playing và tranh phím media. Builder kiểm
  tra thực tế; nếu tranh nhau thì tắt Media Session của trang (gán `navigator.mediaSession` handler
  rỗng / không dùng) để TuneNook là chủ duy nhất.
- Vẫn giữ nguyên tắc: chưa phát lần nào thì không nhận phím media.

### 7. Sync, MCP, quyền riêng tư
- Không sync gì của YouTube Music (đăng nhập, nguồn đang chọn, bài đang nghe). README cập nhật mục
  "What doesn't sync".
- MCP không thêm tool cho YouTube Music.
- Cookie chỉ ở trong WKWebsiteDataStore của app; chỉ đọc để tính SAPISIDHASH cho request tới
  `music.youtube.com`. Không log cookie hay header Authorization.

### 8. Tầng API (InnerTube)
- `POST https://music.youtube.com/youtubei/v1/{search|account/account_menu}?prettyPrint=false`.
- Body `context.client`: `clientName: WEB_REMIX`, `clientVersion` lấy từ trang (`ytcfg`
  `INNERTUBE_CLIENT_VERSION`) khi có, mặc định một hằng số.
- Header: `Cookie` (từ data store), `Authorization: SAPISIDHASH <ts>_<sha1(ts SAPISID origin)>`,
  `Origin`/`X-Origin: https://music.youtube.com`, `X-Goog-AuthUser: 0`, `Content-Type: application/json`,
  User-Agent Safari.
- Parser kết quả tìm kiếm tách riêng, test bằng JSON fixture lưu trong `TuneNookTests`.
- Không cache ra đĩa.

## Phần để builder quyết
- Cấu trúc thư mục (gợi ý `TuneNook/YouTubeMusic/`), tên type, cách tách protocol cho test.
- Chi tiết JS điều khiển và observer (tham khảo Kaset `SingletonPlayerWebView`, ghi nguồn).
- Kích thước cửa sổ Choose music, cách hiện ảnh bìa (AsyncImage là đủ).
- Thời gian debounce chính xác, số kết quả.

## Kiểm thử
- Unit: tính SAPISIDHASH, parser search (fixture bài, playlist, kết quả rỗng/lạ), luật nhạc
  YouTube Music theo từng `MusicMoment`, chọn nguồn đang hoạt động, dừng nguồn kia khi phát.
- Thủ công: đăng nhập/đăng xuất; gợi ý hiện sau khi mở app; tìm & phát bài lẻ và playlist;
  pause/next/prev/seek từ popover, phím media, Control Center; vào giờ nghỉ thì dừng và không tự
  phát lại; tài khoản Premium không có quảng cáo; mất mạng thì báo lỗi gọn.
