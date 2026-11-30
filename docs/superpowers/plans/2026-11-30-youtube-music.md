# YouTube Music Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Sign in to YouTube Music in Settings → Music, then pick from 5 live lofi suggestions or search, and play in TuneNook with popover controls, media keys and timer-aware pausing.

**Architecture:** Kaset-style. A pure InnerTube layer (`SAPISIDHASH` auth, request building, JSON parsers) calls `music.youtube.com/youtubei/v1/*` with cookies from the shared `WKWebsiteDataStore.default()`. One hidden `WKWebView` plays `music.youtube.com` and is driven by a single injected JS bridge. Timer rules for YouTube are a pure function next to `MusicRules`; a small `MusicSources` object keeps radio and YouTube from sounding together and tells Now Playing which source is active.

**Tech Stack:** Swift 6, SwiftUI, WebKit (`WKWebView`, `WKHTTPCookieStore`), CryptoKit (`Insecure.SHA1`), MediaPlayer, Swift Testing, XcodeGen, xcodebuild.

**Spec:** `docs/superpowers/specs/2026-11-30-youtube-music-design.md`

## Global Constraints

- Branch `feat/youtube-music` (exists; spec already committed). Commit style `feat(music): …`, ending with the attribution line `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- New code lives in `TuneNook/YouTubeMusic/`. After adding/removing files run `xcodegen generate`.
- Tests: `xcodebuild -scheme TuneNook -destination 'platform=macOS' -derivedDataPath build test` (scope with `-only-testing:TuneNookTests/<Suite>`).
- macOS 14 floor; no new package dependencies; sandbox entitlements unchanged (`network.client` already present).
- InnerTube: `POST https://music.youtube.com/youtubei/v1/<endpoint>?prettyPrint=false`, `context.client = { clientName: "WEB_REMIX", clientVersion: <constant>, hl: "en", gl: "US" }`. Headers: `Cookie`, `Authorization: SAPISIDHASH <ts>_<sha1("<ts> <SAPISID> https://music.youtube.com")>`, `Origin` and `X-Origin: https://music.youtube.com`, `X-Goog-AuthUser: 0`, `Content-Type: application/json`, Safari `User-Agent`.
- Never log cookies or the `Authorization` header. Cookies only go to `music.youtube.com`. Nothing YouTube-related syncs (don't add keys to sync settings lists).
- Code borrowed from Kaset (MIT, https://github.com/sozercan/kaset) keeps a header comment: `// Adapted from Kaset (https://github.com/sozercan/kaset), MIT License, Copyright (c) Sertac Ozercan.`
- UI copy (English, exact): `Sign in to YouTube Music`, `Sign Out`, `Signed in`, `Radio`, `YouTube Music`, `Choose music`, `Pick something to play`, `Suggestions for focus`, `Search songs, artists…`, `Playlist`, `Try again`, `Sign in again in Settings`, `Your session expired.`, Settings footer `YouTube Music always stops when a break starts.`
- Rules never start music the user didn't have on. Only one source sounds at a time.

## Review Focus

1. Session revoked while signed in (search/account returns 401 or 403) → account becomes `.expired`, popover shows `Sign in again in Settings`, no crash, radio unaffected. (Tests in Task 2 and Task 3.)
2. YouTube changes its JSON shape → parser returns `[]` instead of throwing/crashing; UI shows empty state. (`parsesUnknownShapeAsEmpty` in Task 1.)
3. Pressing play on YouTube while radio is buffering (or the reverse) → the other source stops at once; never both audible. (`playingOneStopsTheOther` in Task 4.)
4. Signing out while a song plays → playback stops, popover falls back to Radio, suggestions cleared. (`signOutStopsAndClears` in Task 3 via fake player.)
5. Search text that is empty/whitespace, or Vietnamese/emoji → whitespace shows suggestions without a request; unicode sent verbatim in JSON. (Tests in Task 6.)

---

### Task 1: Item model and search-results parser

**Files:**
- Create: `TuneNook/YouTubeMusic/YTMItem.swift`, `TuneNook/YouTubeMusic/SearchResultsParser.swift`
- Create: `TuneNookTests/Fixtures/ytm-search-lofi-playlists.json`, `TuneNookTests/Fixtures/ytm-search-songs.json`
- Test: `TuneNookTests/SearchResultsParserTests.swift`

**Interfaces:**
- Produces:
  - `struct YTMItem: Identifiable, Equatable, Sendable { enum Kind: Sendable { case song, video, playlist }; let kind: Kind; let title: String; let subtitle: String; let durationText: String?; let thumbnailURL: URL?; let videoID: String?; let playlistID: String?; var id: String { playlistID ?? videoID ?? title }; var watchURL: URL }`
    - `watchURL`: playlist → `https://music.youtube.com/watch?list=<playlistID>`; else `https://music.youtube.com/watch?v=<videoID>`.
  - `enum SearchResultsParser { static func parse(_ data: Data) -> [YTMItem] }` — never throws; unknown shape → `[]`.

Parsing rules (paths as in ytmusicapi): walk `contents.tabbedSearchResultsRenderer.tabs[0].tabRenderer.content.sectionListRenderer.contents[]`, take every `musicShelfRenderer.contents[].musicResponsiveListItemRenderer` (ignore `musicCardShelfRenderer`). Per item: title = `flexColumns[0]…text.runs[0].text`; subtitle runs = `flexColumns[1]…text.runs[].text`; `durationText` = last subtitle run matching `^\d+(:\d+)+$`; subtitle = remaining runs joined, dropping a leading `Song`/`Video`/`Playlist` run and ` • ` separators, joined with ` · `; thumbnail = last of `thumbnail.musicThumbnailRenderer.thumbnail.thumbnails[].url`. Kind: `navigationEndpoint.browseEndpoint.browseId` starting `VL` → playlist with `playlistID` = browseId minus `VL`; else `videoID` from `playlistItemData.videoId` (fallback: overlay `…watchEndpoint.videoId`) and kind song if `…watchEndpointMusicConfig.musicVideoType == "MUSIC_VIDEO_TYPE_ATV"`, else video. Skip items with neither id (artists, albums).

- [ ] **Step 1: Capture fixtures (guest search, no login needed)**

Get the current client version: `curl -s https://music.youtube.com -A '<Safari UA>' | grep -o '"INNERTUBE_CLIENT_VERSION":"[^"]*"'`. Note it — Task 2 hardcodes it. Search params come from ytmusicapi `get_search_params` (featured playlists filter for the lofi fixture, songs filter for the songs fixture). Then for each:

```bash
curl -s 'https://music.youtube.com/youtubei/v1/search?prettyPrint=false' \
  -H 'Content-Type: application/json' -H 'Origin: https://music.youtube.com' -A '<Safari UA>' \
  --data '{"context":{"client":{"clientName":"WEB_REMIX","clientVersion":"<ver>","hl":"en","gl":"US"}},"query":"lofi","params":"<params>"}' \
  | jq -c '{contents}' > TuneNookTests/Fixtures/ytm-search-lofi-playlists.json
```

Expected: the file contains `musicResponsiveListItemRenderer` and at least 5 `VL…` browseIds. Repeat with a song query (e.g. `"query":"nujabes"`, songs params) into `ytm-search-songs.json`. If the playlist filter returns no playlists, record that in the commit message; Task 6 falls back to an unfiltered search.

- [ ] **Step 2: Write failing tests** (`struct SearchResultsParserTests`, load fixtures via `Bundle(for: FixtureToken.self)` with a private `final class FixtureToken {}`)

```swift
@Test func parsesPlaylists() {
    let items = SearchResultsParser.parse(fixture("ytm-search-lofi-playlists"))
    #expect(items.count >= 5)
    #expect(items.allSatisfy { $0.kind == .playlist && $0.playlistID?.hasPrefix("VL") == false && !$0.title.isEmpty })
    #expect(items[0].watchURL.absoluteString.hasPrefix("https://music.youtube.com/watch?list="))
}
@Test func parsesSongs() {
    let items = SearchResultsParser.parse(fixture("ytm-search-songs"))
    #expect(items.contains { $0.kind == .song && $0.videoID != nil && $0.durationText != nil })
    #expect(items.allSatisfy { !$0.subtitle.hasPrefix("Song") })
}
@Test func parsesUnknownShapeAsEmpty() {
    #expect(SearchResultsParser.parse(Data("{}".utf8)).isEmpty)
    #expect(SearchResultsParser.parse(Data("not json".utf8)).isEmpty)
}
```

- [ ] **Step 3: Run, expect FAIL** (`-only-testing:TuneNookTests/SearchResultsParserTests`, after `xcodegen generate`): build error, `SearchResultsParser` undefined.
- [ ] **Step 4: Implement** `YTMItem` and `SearchResultsParser` (`JSONSerialization` + small `[String: Any]` path helpers; no Codable mirror of the whole response).
- [ ] **Step 5: Run, expect PASS.**
- [ ] **Step 6: Commit** `feat(music): parse YouTube Music search results`

---

### Task 2: InnerTube auth and client

**Files:**
- Create: `TuneNook/YouTubeMusic/InnerTubeAuth.swift`, `TuneNook/YouTubeMusic/InnerTubeClient.swift`, `TuneNook/YouTubeMusic/AccountMenuParser.swift`
- Create: `TuneNookTests/Fixtures/ytm-account-menu.json` (hand-written, minimal: only the path below)
- Test: `TuneNookTests/InnerTubeClientTests.swift`

**Interfaces:**
- Consumes: `SearchResultsParser.parse`, `YTMItem` (Task 1).
- Produces:
  - `enum InnerTubeAuth { static let origin = "https://music.youtube.com"; static func sapisid(in cookies: [HTTPCookie]) -> String?; static func authorization(sapisid: String, timestamp: Int) -> String; static func cookieHeader(_ cookies: [HTTPCookie]) -> String }`
    - `sapisid`: value of `SAPISID`, else `__Secure-3PAPISID`, only from cookies whose domain ends in `youtube.com`.
    - `cookieHeader`: `name=value` pairs joined by `; `, only `youtube.com`-domain cookies.
  - `enum InnerTubeError: Error, Equatable { case signedOut, authExpired, http(Int), transport }`
  - `struct YTMAccount: Equatable, Sendable { let name: String; let photoURL: URL? }`
  - `enum AccountMenuParser { static func parse(_ data: Data) -> YTMAccount? }` — path `actions[0].openPopupAction.popup.multiPageMenuRenderer.header.activeAccountHeaderRenderer` → `accountName.runs[0].text`, `accountPhoto.thumbnails[0].url`.
  - `enum SearchFilter: Sendable { case songs, featuredPlaylists; var params: String }` (values from ytmusicapi, the same ones used in Task 1 Step 1).
  - `final class InnerTubeClient: Sendable { typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse); typealias CookieSource = @Sendable () async -> [HTTPCookie]; static let clientVersion = "<value from Task 1 Step 1>"; init(cookies: @escaping CookieSource, transport: @escaping Transport = InnerTubeClient.urlSession, now: @escaping @Sendable () -> Date = Date.init); func search(_ query: String, filter: SearchFilter?) async throws(InnerTubeError) -> [YTMItem]; func account() async throws(InnerTubeError) -> YTMAccount; func makeRequest(endpoint: String, body: [String: Any], cookies: [HTTPCookie]) throws(InnerTubeError) -> URLRequest }`
    - No SAPISID cookie → `.signedOut` without a network call. Status 401/403 → `.authExpired`; other non-2xx → `.http(code)`; thrown transport error → `.transport`. Timestamp = `Int(now().timeIntervalSince1970)`.
    - A `static let live: CookieSource` reading `WKWebsiteDataStore.default().httpCookieStore.allCookies()` on the main actor.

- [ ] **Step 1: Write failing tests** (`struct InnerTubeClientTests`)

```swift
@Test func authorizationMatchesKnownHash() {
    // sha1("1700000000 abc/DEF https://music.youtube.com")
    #expect(InnerTubeAuth.authorization(sapisid: "abc/DEF", timestamp: 1_700_000_000)
        == "SAPISIDHASH 1700000000_" + sha1Hex("1700000000 abc/DEF https://music.youtube.com"))
}
@Test func picksSapisidFromYouTubeOnly() {
    let c = [cookie("SAPISID", "g", ".google.com"), cookie("__Secure-3PAPISID", "y", ".youtube.com")]
    #expect(InnerTubeAuth.sapisid(in: c) == "y")
    #expect(InnerTubeAuth.cookieHeader(c) == "__Secure-3PAPISID=y")
}
@Test func requestHasHeadersAndBody() throws {
    let request = try client(cookies: signedIn).makeRequest(endpoint: "search", body: ["query": "lofi"], cookies: signedIn)
    #expect(request.url?.absoluteString == "https://music.youtube.com/youtubei/v1/search?prettyPrint=false")
    #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("SAPISIDHASH ") == true)
    #expect(request.value(forHTTPHeaderField: "X-Goog-AuthUser") == "0")
    #expect(request.value(forHTTPHeaderField: "Origin") == "https://music.youtube.com")
    let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
    #expect((body["context"] as? [String: Any]).flatMap { $0["client"] as? [String: Any] }?["clientName"] as? String == "WEB_REMIX")
}
@Test func signedOutSkipsNetwork() async { /* cookies: [] → throws .signedOut, transport never called */ }
@Test func unauthorizedBecomesAuthExpired() async { /* transport returns 401 and 403 → .authExpired; 500 → .http(500) */ }
@Test func searchReturnsParsedItems() async throws { /* transport returns ytm-search-songs fixture → non-empty [YTMItem] */ }
@Test func parsesAccountMenu() { /* ytm-account-menu fixture → YTMAccount(name: "Test User", photoURL: …) ; {} → nil */ }
```

- [ ] **Step 2: Run, expect FAIL** (undefined symbols).
- [ ] **Step 3: Implement** the three files. SHA-1 via `CryptoKit.Insecure.SHA1`, lowercase hex.
- [ ] **Step 4: Run, expect PASS.**
- [ ] **Step 5: Commit** `feat(music): InnerTube client with SAPISIDHASH auth`

---

### Task 3: Account, sign-in window, Settings section

**Files:**
- Create: `TuneNook/YouTubeMusic/YouTubeAccount.swift`, `TuneNook/YouTubeMusic/YouTubeSignInView.swift`
- Modify: `TuneNook/Views/Settings/SettingsView.swift` (`MusicSettingsTab`, ~line 202), `TuneNook/App/TuneNookApp.swift` (create + inject, new `Window` scene, `WindowID.youtubeSignIn = "youtube-sign-in"`)
- Test: `TuneNookTests/YouTubeAccountTests.swift`

**Interfaces:**
- Consumes: `InnerTubeClient`, `InnerTubeError`, `YTMAccount` (Task 2).
- Produces:
  - `@MainActor @Observable final class YouTubeAccount { enum State: Equatable { case signedOut, checking, signedIn(YTMAccount?), expired }; private(set) var state: State; let client: InnerTubeClient; var onSignedIn: (() -> Void)?; var onSignedOut: (() -> Void)?; init(client: InnerTubeClient, cookies: @escaping InnerTubeClient.CookieSource, clearWebsiteData: @escaping @MainActor () async -> Void); var isSignedIn: Bool; func refresh() async; func cookiesChanged() async; func signOut() async; func report(_ error: InnerTubeError) }`
    - `refresh`: no SAPISID → `.signedOut`; else `.checking` then `client.account()` → `.signedIn(account)`; `.authExpired` → `.expired`; other errors → `.signedIn(nil)` (shows `Signed in`).
    - `cookiesChanged`: if not signed in and SAPISID now present → `refresh()` then `onSignedIn?()`.
    - `report(.authExpired)` → `.expired` (used by search and suggestions).
    - `signOut`: `onSignedOut?()` first (stops player, clears suggestions), then `clearWebsiteData()`, then `.signedOut`.
    - Live `clearWebsiteData`: fetch `WKWebsiteDataStore.default()` records of all types, remove those whose `displayName` contains `google` or `youtube`.
  - `YouTubeSignInView`: `NSViewRepresentable` `WKWebView` on `WKWebsiteDataStore.default()`, loads `https://accounts.google.com/ServiceLogin?service=youtube&continue=https://music.youtube.com`; a `WKHTTPCookieStoreObserver` calls `account.cookiesChanged()`; when `account.isSignedIn` becomes true the view calls `dismissWindow(id: WindowID.youtubeSignIn)`. Window size 480×640.
  - Settings → Music: new first `Section("YouTube Music")`: signed out → one footnote line + `Button("Sign in to YouTube Music")` that does `openWindow(id:)` + `activateApp()`; checking → `ProgressView`; signed in → `AsyncImage` photo (24pt circle) + name (or `Signed in`) + `Button("Sign Out")`; expired → `Your session expired.` + the sign-in button. Under the existing "Smart rules" footer add the sentence `YouTube Music always stops when a break starts.`
  - App launch: `Task { await account.refresh() }`.

- [ ] **Step 1: Write failing tests** with a fake cookie source, a fake transport (`InnerTubeClient(cookies:transport:)`) and a recording `clearWebsiteData`:

```swift
@Test func noCookieMeansSignedOut() async { /* refresh → .signedOut */ }
@Test func cookieAndAccountMeansSignedIn() async { /* account fixture → .signedIn(YTMAccount(name: "Test User", …)) */ }
@Test func revokedSessionBecomesExpired() async { /* transport 401 → .expired */ }
@Test func accountFailureStillSignedIn() async { /* transport 500 → .signedIn(nil) */ }
@Test func cookieArrivalSignsInOnce() async { /* cookiesChanged twice after cookie appears → onSignedIn called exactly once */ }
@Test func signOutStopsAndClears() async { /* order recorded: ["onSignedOut", "clear"], state .signedOut */ }
```

- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** `YouTubeAccount`, then the sign-in view, Settings section and app wiring.
- [ ] **Step 4: Run, expect PASS**; then full suite PASS.
- [ ] **Step 5: Manual check:** run the app, Settings → Music → Sign in, log in with a Google account → window closes, name and photo show. Quit and relaunch → still signed in. Sign Out → signed out; relaunch → still signed out.
- [ ] **Step 6: Commit** `feat(music): sign in to YouTube Music from Settings`

---

### Task 4: Timer rules for YouTube and one-source-at-a-time

**Files:**
- Modify: `TuneNook/Audio/MusicRules.swift` (add rules + director routing), `TuneNook/Audio/RadioPlayer.swift` (add `onWillPlay`)
- Create: `TuneNook/Audio/MusicSources.swift`
- Test: `TuneNookTests/YouTubeMusicRulesTests.swift`, `TuneNookTests/MusicSourcesTests.swift`; extend `TuneNookTests/MusicRulesTests.swift` only if director signatures change.

**Interfaces:**
- Produces:
  - `@MainActor protocol YouTubePlayback: AnyObject { var isPlaying: Bool { get }; func resume(); func pause() }` (in `MusicSources.swift`; Task 5's player conforms).
  - `enum YouTubeMusicCommand: Equatable { case leaveAlone, pause, suspend, resume }` and `enum YouTubeMusicRules { static func command(for moment: MusicMoment, playing: Bool, suspended: Bool) -> YouTubeMusicCommand }`. Table (spec §5; "suspended" = paused by the timer):

    | moment | playing | suspended | otherwise |
    |---|---|---|---|
    | `.focus` | leaveAlone | resume | leaveAlone |
    | `.breakTime` | pause | resume (a paused break resumed) | leaveAlone |
    | `.focusReady` | leaveAlone | pause | leaveAlone |
    | `.paused` | suspend | leaveAlone | leaveAlone |
    | `.stopped` | pause | pause | leaveAlone |

    This settles the spec's break-start vs break-resume case without a new `MusicMoment`: a break resume always arrives with `suspended == true`.
  - `MusicDirector.init(radio: RadioPlayer, youtube: YouTubePlayback?, rules: …)`; `handle(_:)` applies the radio rules exactly as today and the YouTube rules independently with its own `youtubeSuspended` flag (`.pause` clears it, `.suspend` sets it and calls `pause()`, `.resume` clears it and calls `resume()`).
  - `enum MusicSource: String { case radio, youtube }`
  - `@MainActor @Observable final class MusicSources { static let shownKey = "music.shownSource"; var shown: MusicSource /* persisted in defaults */; private(set) var active: MusicSource /* last played, default .radio */; init(defaults: UserDefaults = .standard, stopRadio: @escaping () -> Void, pauseYouTube: @escaping () -> Void); func willPlay(_ source: MusicSource) }` — `willPlay(.youtube)` calls `stopRadio()` and sets `active`; `willPlay(.radio)` calls `pauseYouTube()`. `shown` is not added to any sync list.
  - `RadioPlayer.onWillPlay: (() -> Void)?`, called at the top of `play(stationID:volume:)` only when the radio is not already on (rule-driven volume fades must not pause YouTube).

- [ ] **Step 1: Write failing tests**

```swift
// YouTubeMusicRulesTests
@Test func breakStartPauses() { #expect(YouTubeMusicRules.command(for: .breakTime, playing: true, suspended: false) == .pause) }
@Test func breakResumeResumes() { #expect(YouTubeMusicRules.command(for: .breakTime, playing: false, suspended: true) == .resume) }
@Test func neverStartsMusic() {
    for m in [MusicMoment.focus, .breakTime, .focusReady, .paused, .stopped] {
        #expect(YouTubeMusicRules.command(for: m, playing: false, suspended: false) == .leaveAlone)
    }
}
@Test func timerPauseAndResume() {
    #expect(YouTubeMusicRules.command(for: .paused, playing: true, suspended: false) == .suspend)
    #expect(YouTubeMusicRules.command(for: .focus, playing: false, suspended: true) == .resume)
}
@Test func stopAndSkippedPausedBreakStayOff() {
    #expect(YouTubeMusicRules.command(for: .stopped, playing: true, suspended: false) == .pause)
    #expect(YouTubeMusicRules.command(for: .focusReady, playing: false, suspended: true) == .pause)
}
@Test func directorPausesYouTubeAtBreakAndIgnoresRadioRule() { /* fake YouTubePlayback playing, breakAction .keepPlaying → pause() called once; radio untouched */ }

// MusicSourcesTests
@Test func playingOneStopsTheOther() { /* willPlay(.youtube) → stopRadio called, active == .youtube; willPlay(.radio) → pauseYouTube called, active == .radio */ }
@Test func shownSourceIsRemembered() { /* TestDefaults.make(); set shown = .youtube; new instance reads .youtube */ }
```

- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** rules, director routing, `MusicSources`, `RadioPlayer.onWillPlay`. Wire in `TuneNookApp`: `MusicSources(stopRadio: radio.stop, pauseYouTube: {})` for now (Task 5 fills in YouTube), `radio.onWillPlay = { sources.willPlay(.radio) }`, `MusicDirector(radio: radio, youtube: nil)`.
- [ ] **Step 4: Run, expect PASS** (new suites + existing `MusicRulesTests`).
- [ ] **Step 5: Commit** `feat(music): timer rules for YouTube Music and one source at a time`

---

### Task 5: Hidden WebView player

**Files:**
- Create: `TuneNook/YouTubeMusic/YouTubeMusicPlayer.swift`, `TuneNook/YouTubeMusic/PlayerBridgeScript.swift`, `TuneNook/YouTubeMusic/PlayerState.swift`
- Modify: `TuneNook/App/TuneNookApp.swift` (create player, conform it into `MusicSources`/`MusicDirector`, `account.onSignedOut`)
- Test: `TuneNookTests/PlayerStateTests.swift`

**Interfaces:**
- Consumes: `YTMItem.watchURL` (Task 1), `YouTubePlayback`, `MusicSources.willPlay` (Task 4).
- Produces:
  - `struct PlayerState: Equatable, Sendable { var isPlaying = false; var currentTime: Double = 0; var duration: Double = 0; var title = ""; var artist = ""; var artworkURL: URL?; var videoID: String?; init(); init?(message body: Any) }` — `init?(message:)` decodes the bridge dictionary `{type: "state", isPlaying, currentTime, duration, title, artist, artworkURL, videoId}`; returns nil for other `type`s or missing `isPlaying`; non-finite numbers become 0.
  - `@MainActor @Observable final class YouTubeMusicPlayer: YouTubePlayback { enum Status: Equatable { case idle, loading, ready, failed(String) }; private(set) var status: Status; private(set) var state: PlayerState; private(set) var current: YTMItem?; var isPlaying: Bool { state.isPlaying }; var onWillPlay: (() -> Void)?; func play(_ item: YTMItem); func resume(); func pause(); func togglePlayPause(); func next(); func previous(); func seek(to seconds: Double); func stop() }`
    - `stop()`: pause, clear `current`, `state = PlayerState()`, `status = .idle` (used by sign-out).
    - `play(_:)` and `resume()` call `onWillPlay?()` first.
  - `enum PlayerBridgeScript { static let handlerName = "tunenook"; static let observer: String /* injected at documentEnd, main frame */; static let disableMediaSession: String /* injected at documentStart */; static func play() -> String; pause(); next(); previous(); seek(_ seconds: Double) -> String; navigate(videoID: String?, playlistID: String?) -> String }` — the only place with DOM selectors / page internals.

Decisions:
- WebView created lazily on first `play(_:)`, `WKWebsiteDataStore.default()`, `mediaTypesRequiringUserActionForPlayback = []`, Safari user agent, hosted in a borderless `NSWindow` at alpha 0 positioned off-screen (`ignoresMouseEvents = true`, never key), kept for the app's lifetime.
- Observer posts `state` on `<video>` events `play`, `pause`, `loadedmetadata`, `ended` and every 1 s while playing; title/artist/artwork from the player bar (read Kaset `Sources/Kaset/Views/MiniPlayerWebView.swift` for current selectors).
- `play(_:)`: if the page is loaded, run `navigate(...)` (Kaset's `resolveCommand` watch/playlist endpoint); if it returns false/throws, `load(URLRequest(url: item.watchURL))`. Status `.loading` until the first state with `duration > 0`, then `.ready`. Navigation failure → `.failed("Couldn't load YouTube Music")`.
- next/previous click the player-bar buttons; seek sets `video.currentTime`; pause/play call `video.pause()/play()`.
- `disableMediaSession` replaces `navigator.mediaSession.setActionHandler` with a no-op and blanks `metadata`, so TuneNook owns Now Playing (Task 7 verifies).

- [ ] **Step 1: Write failing tests** (`PlayerStateTests`): full valid dictionary decodes every field; `["type": "other"]` → nil; missing `isPlaying` → nil; `duration: Double.nan` → 0; `artworkURL: ""` → nil.
- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** `PlayerState`, script, player. Wire: `MusicSources(pauseYouTube: player.pause)`, `player.onWillPlay = { sources.willPlay(.youtube) }`, `MusicDirector(radio:, youtube: player)`, `account.onSignedOut = { player.stop(); sources.shown = .radio }` (suggestions cleared in Task 6).
- [ ] **Step 4: Run, expect PASS**; full suite PASS.
- [ ] **Step 5: Manual check** (temporary debug call or Task 6 UI if done together): play a known song id and a playlist id → audio plays, `state` title/time update; pause/resume/next/seek work; Premium account hears no ads; starting radio pauses YouTube and vice versa.
- [ ] **Step 6: Commit** `feat(music): play YouTube Music in a hidden web view`

---

### Task 6: Suggestions, search window and popover panel

**Files:**
- Create: `TuneNook/YouTubeMusic/MusicSearchModel.swift`, `TuneNook/Views/Music/ChooseMusicView.swift`, `TuneNook/Views/MenuBar/YouTubeMusicPanel.swift`
- Modify: `TuneNook/Views/MenuBar/MenuBarView.swift` (replace `RadioPanel()` at line 18 with a `MusicPanel` that hosts the segmented control + `RadioPanel` / `YouTubeMusicPanel`), `TuneNook/App/TuneNookApp.swift` (`Window("Choose music", id: WindowID.chooseMusic)` with `WindowID.chooseMusic = "choose-music"`, inject environment objects, load suggestions on launch and on sign-in, clear on sign-out)
- Test: `TuneNookTests/MusicSearchModelTests.swift`

**Interfaces:**
- Consumes: `InnerTubeClient.search`, `SearchFilter` (Task 2), `YouTubeAccount.report`, `.isSignedIn`, `onSignedIn` (Task 3), `MusicSources.shown` (Task 4), `YouTubeMusicPlayer` (Task 5).
- Produces:
  - `@MainActor @Observable final class MusicSearchModel { enum Load: Equatable { case idle, loading, loaded, failed }; private(set) var suggestions: [YTMItem]; private(set) var suggestionsLoad: Load; private(set) var results: [YTMItem]; private(set) var resultsLoad: Load; var query: String; init(search: @escaping (String, SearchFilter?) async throws(InnerTubeError) -> [YTMItem], onError: @escaping (InnerTubeError) -> Void, debounce: Duration = .milliseconds(400)); func loadSuggestions() async; func clear(); var showsSuggestions: Bool }`
    - `loadSuggestions`: `search("lofi", .featuredPlaylists)`; if that yields 0 items, `search("lofi", nil)` filtered to `.playlist` first then any; keep first 5. Error → `.failed`, `onError(error)`.
    - Setting `query`: trimmed empty → cancel pending search, `results = []`, `showsSuggestions == true`, no request. Otherwise debounce then `search(query, nil)`, keep first 20; a newer query cancels an older in-flight one (stale results never overwrite newer).
    - `clear()`: empties suggestions, results, query; loads back to `.idle`.
  - `ChooseMusicView`: search field (`Search songs, artists…`), section `Suggestions for focus` or results; rows = 40pt `AsyncImage` + title + subtitle + trailing `durationText` or `Playlist`; tapping calls `player.play(item)` and sets `sources.shown = .youtube`. `suggestionsLoad == .failed` → `Button("Try again")`. Window default size 420×520; opened with `openWindow(id:)` + `activateApp()`.
  - `MusicPanel`: if `account.isSignedIn` (or `.expired`), a segmented `Picker` bound to `sources.shown` with `Radio` / `YouTube Music`; else plain `RadioPanel`. `YouTubeMusicPanel`: expired → `Sign in again in Settings` + `OpenSettingsButton`; no `current` → `Pick something to play`; else artwork 36pt, title, artist, `Slider` over `0...duration` (seek on release) with `m:ss` labels, ⏮ ⏯ ⏭ (⏯ replaced by small `ProgressView` while `.loading`), `.failed(msg)` as red caption; always a `Choose music` button.

- [ ] **Step 1: Write failing tests** with a recording fake `search` closure:

```swift
@Test func suggestionsAreFirstFiveLofiPlaylists() async { /* fake returns 8 playlists → 5, first call ("lofi", .featuredPlaylists) */ }
@Test func suggestionsFallBackToUnfiltered() async { /* filtered → [], unfiltered mixed → playlists first, 5 max */ }
@Test func suggestionFailureReportsAndAllowsRetry() async { /* throws .authExpired → .failed, onError(.authExpired); second load succeeds → .loaded */ }
@Test func blankQueryShowsSuggestionsWithoutRequest() async { /* query = "   " → no call, showsSuggestions */ }
@Test func unicodeQueryIsSentVerbatim() async { /* query = "nhạc lofi 🎧" → fake receives exactly that string */ }
@Test func newerQueryWins() async { /* first call slow, second fast → results from second only */ }
```

Use `debounce: .zero` in tests.

- [ ] **Step 2: Run, expect FAIL.**
- [ ] **Step 3: Implement** model, views, wiring (`account.onSignedIn` → `Task { await search.loadSuggestions() }`; launch → load if signed in; `onSignedOut` additionally `search.clear()`).
- [ ] **Step 4: Run, expect PASS**; full suite PASS.
- [ ] **Step 5: Manual check:** launch signed in → popover shows `Radio | YouTube Music`; Choose music lists 5 lofi playlists; tap one → plays, popover shows title/time; type a song name → results replace suggestions; clear → suggestions back; offline launch → `Try again` works after reconnecting.
- [ ] **Step 6: Commit** `feat(music): choose YouTube Music from suggestions or search`

---

### Task 7: Now Playing and media keys for both sources, docs

**Files:**
- Modify: `TuneNook/Audio/NowPlaying.swift`, `TuneNook/App/TuneNookApp.swift`, `TuneNook/Views/Settings/SettingsView.swift` (General footer text mentions radio only → `Media keys and AirPods control the music that is playing.`), `README.md`

**Interfaces:**
- Consumes: `MusicSources.active`, `YouTubeMusicPlayer` (Tasks 4–5).
- Produces: `NowPlayingController.init(radio: RadioPlayer, youtube: YouTubeMusicPlayer, sources: MusicSources)`.

Decisions:
- Commands route to `sources.active`: YouTube → toggle/play/pause → `togglePlayPause/resume/pause`; next/previous → `next/previous`; add `changePlaybackPositionCommand` → `seek(to:)` (enabled only while YouTube is active).
- `update()` observes radio, player and sources. YouTube active: title, artist, `MPMediaItemPropertyPlaybackDuration`, `MPNowPlayingInfoPropertyElapsedPlaybackTime`, `MPNowPlayingInfoPropertyPlaybackRate` (1/0), artwork loaded once per `artworkURL` via `URLSession` into `MPMediaItemArtwork`. Radio active: unchanged. `claimed` rule unchanged (either source playing claims).
- If manual testing shows WebKit still publishes its own Now Playing entry despite `disableMediaSession`, do not fight it: skip setting `nowPlayingInfo` while YouTube is active and note it in the PR.

- [ ] **Step 1: Implement** the routing and info update (UI/system integration; covered by manual checks).
- [ ] **Step 2: Build and full suite PASS.**
- [ ] **Step 3: Manual check:** YouTube playing → Control Center shows song, artwork, progress; ⏯/⏭/⏮ keys and AirPods work; scrubbing in Control Center seeks; switch to radio → Control Center shows the station and ⏭ changes station; launch app without playing → media keys still go to other apps; start a focus session with YouTube playing, let it finish → music pauses and does not restart after the break; pause/resume timer → music pauses/resumes.
- [ ] **Step 4: Docs:** README Features: add a **YouTube Music** bullet (sign in under Settings → Music, 5 lofi suggestions or search, stops at breaks, Premium needed for no ads, unofficial and may break when YouTube changes); "What doesn't" sync list: add YouTube Music sign-in and what's playing; credit Kaset. Update the **Smart music rules** bullet to say YouTube Music always stops at breaks.
- [ ] **Step 5: Commit** `feat(music): media keys and Now Playing for YouTube Music`
