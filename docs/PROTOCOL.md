# Ultimate Guitar Tabs 2.1.0 — wire protocol

This file is recovered by static analysis of the app binary (armv7 slice of
`Tabs.app/Tabs`, bundle `com.ultimateguitar.tabs100`, archive.org item
`Ultimate_Guitar_Tabs_2.1.0_ios_3.1.2`). It describes request and response
shapes only. It contains no tab or lyric content, and none should ever be
committed here.

Status as of 2026-12-02: every host below answers `301` to
`https://www.ultimate-guitar.com/`. Nothing is live, so the tweak must answer
every route itself.

Anything marked **(verify)** was inferred from strings and call order and still
needs confirming with an on-device request log.

## Architecture notes

- PureMVC: networking lives in `*Proxy` classes (`CORESearchProxy`, `TabProxy`,
  `CORETop100Proxy`, `COREAccountProxy`, `COREFavoritesProxy`,
  `CORETabPackProxy`, `CORENewsProxy`, ...).
- HTTP goes through `NSURLConnection` (async delegate and
  `sendSynchronousRequest:` for tabs). An `NSURLProtocol` sees all of it.
- **Search suggestions use a raw TCP socket** (`AsyncSocket`), not HTTP. An
  `NSURLProtocol` will not see it, so it needs a separate hook (see below).
- Responses are XML, parsed with `NSXMLParser`. Everything that matters is
  carried in **attributes**, except tab bodies (CDATA) and chord diagrams
  (child elements).
- No request signing. `UrlFormat createMD5Code:` is only used to hash
  passwords for login and registration.

## Common query parameters

`+[UrlFormat formatRequest:withRequestType:withData:withParam:withContentType:autodetectProject:tabProRequest:]`
builds every request. It appends one of these suffixes (with `?` or `&`):

```
device_id=<UDID>&app_platform=iphone&app_version=<CFBundleVersion>&app_name=tabs
device_id=<UDID>&app_platform=iphone&app_version=<v>&tab_type=tab_pro&app_name=tabs
device_id=<UDID>&app_platform=iphone&app_version=<v>&tab_type_group=all&app_name=tabs
device_id=<UDID>&app_platform=iphone&app_version=<v>&tab_type=tab_pro&app_name=tab_pro
```

Then it appends `&name=value` for each param. GET puts everything in the
URL. POST sends `withData` as an `application/x-www-form-urlencoded` body.
The tweak can ignore `device_id`, `app_*` and `tab_type*` except to filter
result types.

## Routes

### Search — `GET http://app.ultimate-guitar.com/search.php` (confirmed on device)

Built by `-[CORESearchProxy createRequestWithPage:sortMode:ToType:]`.

| param | values |
|---|---|
| `search_type` | `title` (also `band` for artist drill-down, **verify**) |
| `value` | the search text |
| `page` | `%d`, 1-based |
| `iphone` | `1` |
| `band_id` | when listing one artist's songs |
| `order` | `title_srt` (with `order_mode=ASC`) or `myweight` |
| `tab_type_group` | `text`, `tabpro`, `all` |
| `type[]` | from advanced search: `200`, `300`, `400`, `500`+`600`, `700`. Which UI choice maps to which code is not resolved from the binary yet **(verify)**. |

Random tab (`-[TabProxy getRandomTab]`) uses the same URL with `iphone=1&random=1`.

Response (`CORESearchParser`):

```xml
<results page="1" total="N" bands_found="0|1">
  <band name="" url="" tabs_count="" id=""/>            <!-- artist hits -->
  <result name="" artist="" type="" type_2="" version=""
          url="" rating="" votes="" tuning="" id=""
          date="YYYY-MM-dd HH:mm:ss"/>                   <!-- tab hits -->
</results>
```

`url` is what later gets passed to the tab route. `UrlFormat getTabIdFromUrl:`
pulls the id out of it by splitting on `id=` and `&app_version`. So `url`
must look like `...tab.php?id=<ID>&app_version=...` **(verify)**.

### Search suggestions — TCP `msuggest.ultimate-guitar.com:6666`

`-[CORESearchProxy createSocket]` connects to port `0x1a0a` (6666).
`sendSocketRequest:` writes `field=title&title=<text>`.
`parserResponse:` reads a JSON-ish array, `["a","b",...]`, splitting on
`[`, `]`, `,`, `"`.

Hook point: `-[CORESearchProxy createSocket]` / `sendSocketRequest:`. Answer
locally by calling `onSocket:didReadData:withTag:` with a synthesized
payload, or no-op it to disable suggestions.

### Tab — `GET http://app.ultimate-guitar.com/iphone/tab.php?id=<ID>` (confirmed on device: body and chord diagrams render)

Fetched synchronously by `-[TabProxy getTabContentFromUrl:]`. The whole XML
string is stored as `tabXml`/`tabData` (and written to `<id>.txt` when the
tab is a favorite). Then `ChordsData initWithXMLContent:` reparses it.

Exact shape. `-[CORETabPackProxy createXMLForChordsParser:]` builds the same
document locally for offline tab packs, which confirms the layout:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<tab id="" tab_id="" name="" artist="" type="" type_2="" version=""
     only_vesion="" rating="" votes="" url="" username="" userid=""
     gp_url="" midi_url="" date="YYYY-MM-dd HH:mm:ss">
  <content><![CDATA[<pre>…tab body…</pre>]]></content>
  <chords>
    <chord>
      <name>Am</name>
      <variations>
        <variation><txt/><app/><fret/></variation>
      </variations>
    </chord>
  </chords>
</tab>
```

Notes:
- `only_vesion` is misspelled in the binary. Some parsers also read
  `only_version`/`onlyversion`, so emit all three.
- Chords inside the body are marked up as
  `<font color="#xxxxxx" class="chord">Am</font>` (see
  `-[TabProxy prepareChordsUrls:]`). The app rewrites those into tappable
  `chord:` links.
- `<variation>` element meaning: `txt` = per-string fret text, `app`
  = fingering, `fret` = base fret **(verify)**. `fillChordsSet` expands
  `x`/`0`/numbers per `string`/`fret`/`finger`.
- `tab.php?iphone=1&get_demo=1` (from `BackgroundLoaderProxy`) asks for the
  bundled Tab Pro demo. `tab.php?ids[]=...` (from `COREFavoritesProxy
  createTabContentRequest`) bulk-fetches favorites as `<tab_item>`s
  **(verify)**.

### Vote — `GET http://app.ultimate-guitar.com/iphone/vote.php`

Params: `action=vote&tab_id=&rating=%d&session_id=&revote=0|1`.
Response: `<response><tab_item id="" votes="" rating=""/>` with optional
`previous_rating` and `error_code`. Can be answered locally.

### Top 100 — `GET http://app.ultimate-guitar.com/iphone/top.php` (confirmed on device)

Query: `tab_type_group=all` plus the common params.

`CORETop100Proxy initializeProxy` builds 7 element paths with
`arrayWithObjects:@"top_tabs", <category>, @"result", nil`. The parser
matches the current element path against them, so entries are `<result>`
elements nested two levels deep:

```xml
<top_tabs>
  <all>              <result name="" name_art="" url="" hits="" type="" rating=""
                             version="" type2="" only_version=""/> …</all>
  <all_with_tab_pro> … </all_with_tab_pro>
  <chords> … </chords>
  <tabs> … </tabs>
  <tab_pro> … </tab_pro>
  <bass_tabs> … </bass_tabs>
  <drum_tabs> … </drum_tabs>
</top_tabs>
```

`name_art` is stored as `artist`, and `only_version` as `onlyversion`.

Rules learned on device:
- `connectionDidFinishLoading:` rejects the whole response if **any category
  has 1–99 entries**: it shows "service unavailable" and falls back to the
  bundled seed list. Each category needs 0 or at least 100 entries.
- After a fetch (even a failed one) the app writes `Documents/top100v2.plist`
  and sets `current_date_time` in `Documents/settings.plist`. It then won't
  ask again for 24h (`is24HoursHavePassed`). The tweak should hook that to
  return YES, or write the plist itself.
- The Top 100 screen opens on `all_with_tab_pro` (index 1, chosen by
  `isTabProNeeded`). If that list is empty the screen is blank, even when the
  other lists are full.
- The app ships a seed `top100v2.plist` (7 lists of 100 dicts with keys
  `artist, onlyversion, rating, type2, version, hits, type, name, url`).

### Account — `POST http://app.ultimate-guitar.com/iphone/user.php`

Bodies:
- `action=get_session&user_name=&password=<md5>`
- `action=verify_session&session_id=`
- `action=log_out&session_id=`

Response: `<response session_id="" user_id="" error_message="" error_code=""/>`.
Register: `POST www.ultimate-guitar.com/forum/app_register.php`. Forgot:
`GET www.ultimate-guitar.com/forum/app_emailpassword.php?email=`. As with
imdb-revival, plan to accept any login locally.

### Favorites sync — `http://app.ultimate-guitar.com/iphone/favorites.php`

- `POST action=sync&session_id=…&log[i][tab_id]=…&log[i][action]=…&log[i][date]=…`
- `POST action=union&tabs=…&session_id=…`
- `GET action=device_save_favorites&tabs=…` (backup) /
  `GET action=<restore>` **(verify)**

Responses: `<response error_message=""><tab_item tab_id="" name="" artist="" version="" url="" rating="" votes="" type="" type_2="" username="" userid="" only_version="" .../></response>`.
Favorites themselves are stored on the device (`<id>.txt`), so the first
version can stub sync as "nothing to sync".

### Tab packs — `http://app.ultimate-guitar.com/iphone/packs.php`

- `GET list` gives `<tabpacks number_of_packs="" number_of_tabs=""><item hash="" version="" group="" name="" artist="" new=""/>…`
- `GET tabs[<hash>]=1&items` gives `<item><data><![CDATA[<pre>…</pre>]]></data><chords><name/><txt/><app/><fret/></chords></item>`
- `POST update` with `tabs[<hash>]=<version>&…`

Optional. Stub with an empty list.

### Other routes (stub or disable)

| route | caller | plan |
|---|---|---|
| `GET my.ultimate-guitar.com/app_rss/` | `CORENewsProxy` (RSS `item/title/description/guid`) | empty RSS, or a feed source later |
| `GET app.ultimate-guitar.com/iphone/report.php?tabid&comment&os_version&device_type&app_name=tabs` | `ReportProxy` (`status`, `status_description`) | answer success locally |
| `GET app.ultimate-guitar.com/iphone/mobile_contest.php?...` | `ContestProxy` (`<contest id name appstore_url url status current_time seconds_left>`) | empty |
| `GET app.ultimate-guitar.com/iphone/add_device_token.php?device_token=` | push registration | empty `<result/>` |
| `app.ultimate-guitar.com/iphone/check_transaction.php` | `COREPurchaseProxy` (IAP receipts: gtools, pack, tabpro) | out of scope |
| `app.ultimate-guitar.com/iphone/save_statistic.php` | stats | swallow |
| `GET www.ultimate-guitar.com/src/ajax/ajax.get_applicatures.php?app_name=tabs&<chord>=<chord>&…&tuning=E+A+D+G+B+E&iphone=1&app_version=&app_platform=iphone` | `-[TabProxy tranposeChords:]`: fetches chord diagrams after transposing (`#` sent as `%23`) | answer locally from a chord table; the app also bundles a `ChordLibrary` |
| Tab Pro `gp_url` / `midi_url` (JSON + .mid) | `GPSearchProxy` | out of scope for v1 |
| Hoptoad crash notifier `/notifier_api/v2/notices` | `HTNotifier` | swallow |
| Google Analytics (`GANTracker`) | — | swallow |

## Local assets (no route needed)

The tab viewer's `ugt.css`, `ugt.js`, `json-serialization.js` and
`fonts.css` ship inside `Tabs.app` and load locally. The only use of
`http://app.ultimate-guitar.com/ugt/iphone/` is printed text in the print
footer (`-[UIPrintPageRendererFooter drawFooterForPageAtIndex:inRect:]`), not
a base URL.

## Ground truth checked

- Wayback Machine: the only archived captures of `iphone/tab.php` and
  `search.php` are an empty body and a web search page. No archived XML
  responses exist.
- App bundle: no sample tab or search XML ships. `top100v2.plist` and
  `demoTabPro.plist` are the only seeded data.

## Observed on device (2026-12-02, iPad 2, iOS 6.1.3)

At launch: `tab.php?tab_type=tab_pro&iphone=1&get_demo=1`, `save_statistic.php?session_id=&os_version=&device_type=`,
`my.ultimate-guitar.com/app_rss/`, `add_device_token.php?device_token=`, and repeated
`favorites.php?action=device_restore_favorites` / `action=device_save_favorites&tabs=0`.

Search: typing sends each partial string over the suggest socket (`k`, `ke`, `ker`, ...).
Submitting sends `search.php?value=the&search_type=title&page=1&iphone=1&tab_type_group=all`.
Tapping a result sends `tab.php?id=<id>`, with `id` taken from the result's `url`.

Fixtures in `tweak/layout/Library/UGRevival/fixtures/` (placeholder text only) render for
search, tab and Top 100.

## Next: confirm on device

The servers are dead, so there are two kinds of check:

1. **Request side.** A logging-only tweak (an `NSURLProtocol` that records
   URL, method and body) plus a hook on `-[CORESearchProxy
   sendSocketRequest:]` confirms the URLs and params.
2. **Response side.** Most **(verify)** marks are about responses. Those can
   only be confirmed by serving a hand-made fixture for one route at a time
   and checking that the app renders it: search, then tab, then top 100.
   Fixtures must use placeholder text, never real tab content.

## Tools

`tools/re/` holds the scripts used here:

```sh
lipo Tabs -thin armv7 -output Tabs.armv7
otool -oV Tabs.armv7 > objc.txt
python3 tools/re/objc2h.py objc.txt > classes.txt      # class/method/ivar listing
otool -tV Tabs.armv7 > disasm.txt
python3 tools/re/annot.py Tabs.armv7 disasm.txt objc.txt > ann.txt  # resolves selrefs/cfstrings
python3 tools/re/meth.py ann.txt 'TabProxy getTabContentFromUrl'    # strings per method
```

`annot.py` hard-codes the section addresses of this exact binary (2.1.0
armv7). Re-read them from `otool -l` for any other build.

## Bridge status (2026-12-02, confirmed on iPad 2)

The tweak (`tweak/Tweak.xm`) answers these from UG's public pages (js-store JSON):

| app route | source | notes |
|---|---|---|
| `search.php` | `www.ultimate-guitar.com/search.php` | numeric `type[]` passes through; `<band>` rows come from distinct artists in the results; when the query names an artist, that artist's page is appended |
| `search.php?band_id=` | artist page | band ids are FNV-1a hashes of the artist path, mapped in `Documents/ug-revival-urls.plist` |
| suggest socket | `/static/article/suggestions/<c>/<key>.js` | key = lowercase, spaces→`_`, ≤5 chars; delivered via `-onSocket:didReadData:withTag:` |
| `iphone/tab.php?id=` | tab page (full `tab_url` required, `/tab/<id>` 404s) | `applicature` is `null` for plain tablature |
| `iphone/top.php` | `explore?order=hitstotal_desc` (2 pages per category) | `all_with_tab_pro` mirrors `all` |
| `iphone/packs.php` | explore charts by genre/difficulty | 6 packs × 10 chord sheets; content cached per id in `Documents/ug-revival-packs/` |

Packs protocol:
- `list` / POST `update`: `<tabpacks number_of_packs number_of_tabs><item hash version group name artist new/>`. `group` is the pack name.
- `items&tabs[<hash>]=1…`: `<item hash …><data><![CDATA[<pre>…</pre>]]></data>`, then one `<chords><name/><txt/><app/><fret/></chords>` per variation. The app re-wraps `data` in its own CDATA.
- The app's request timeout is 30 s (`UrlFormat` sets `setTimeoutInterval:30`).
- `-[TabPacksList getTimeOut:]` messages a released `progressTimer` once a load completes. The tweak replaces it to invalidate only the firing timer.

Unlocked: Guitar Tools / Tools pack / GTools (`purchaseFlag`, `getToolsPackFlag`, `getGToolsFlag`); these products can no longer be bought. Tab Pro stays locked.

## iPad layout (2026-12-03)

The app is iPhone-only (`UIDeviceFamily` 1). On iPad hardware it still runs in
iPad mode: `UGRevivalSB` (loaded into SpringBoard only) returns NO from
`-[SBApplication isClassic]` for `com.ultimateguitar.tabs100`, and in the app
`-[UIApplication _isClassic]` returns NO and `-[UIDevice userInterfaceIdiom]`
returns iPad. Both check the hardware (`hw.machine`), so iPhones, where
"classic" is the 3.5-inch letterbox, are unaffected. No Info.plist edit or
reinstall is needed. The tweak then fixes the 2012 code's 320x480 assumptions (all of it
gated to iPad where it would differ on iPhone):

| problem | cause | fix |
|---|---|---|
| taps dead outside the top-left corner, landscape unusable | root `UGTABSProApplicationView` stays 320x480; touches outside a parent's bounds are dropped | keep its frame *and* bounds at the window size (the app resets bounds when it shows a tool) |
| tab bar missing at launch | autoresizing grew the tab bar controller's view to 1216x1568 when the root grew | resize the root with child autoresizing off, then set full-size children directly |
| Tab Pro player visible on the right | parked just off a 320 pt screen | hidden unless `isPlayerShowing` |
| screens oversized / lists 320 or 480 wide | the app's rotation math; rotation callbacks don't reach screens inside the tab bar's navigation stacks | fit each screen to its container on appear, on push, and from the orientation notification; tables follow their screen on `setFrame:` and reload after rotation |
| chord drawer in the middle of tab pages | positioned for a 480 / 320 pt screen | hidden (tapping a chord already shows its diagram) |
| tab toolbar 320 / 480 wide | `-[Tab widthForButtonWithNumber:andOrientation:]` splits exactly 320 / 480 pt | split the real width the same way; widen `upperPanel` |
| home in a narrow column | iPhone portrait layout | always the app's landscape design, laid out as a centered 2-column grid |
| Tools / menu columns | 300 pt buttons with per-width artwork | centered, artwork never stretched |
| metronome, tuner, chords library, Extras | iPhone-only content | moved into one container, scaled up (max 1.8x) and centered on a dark background |
| metronome opened from a tab | "one tool" views added to the root in a 320x480 space | moved into a 320x480 container, scaled and centered; shown only while the tool view is in it |
| transpose slow / failing | `ajax.get_applicatures.php` is sent synchronously on the main thread | answered locally at once: the tab's own chord shapes moved by the transpose interval |
| "What's new" rows cut off | rows laid out for 320 pt | chevron to the right edge, title labels widened |
| Tab Pro "How to use" screen sideways in landscape | `AboutBuyingTabPro` turns itself only for iPhone orientations | upright in the scaled 320x480 container, which turns to the status bar orientation |
| favorites search bar 480 wide, dimming view in one corner | `SizedUISearchBar` lays out for 320 / 480 pt | stretched to the bar's width; the dimming view covers the table |
| Tools, Extras, metronome, tuner, chords library stuck in portrait | portrait-only `shouldAutorotateToInterfaceOrientation:` (own or UIKit's default) | every screen rotates on iPad |
| seam in the Tools background | iPhone-sized `bg_new` / `bg_new_90` pattern tiles | the matching image stretched to the view |

Hidden by request: the rating bar (both the CoreText `RatingComponent` and the
web view's `<div id="rateMe">` block), "Now playing", the big search button,
the "What's new" badge and the app icon badge. On iPhone, tool screens stay
portrait-only, as in the original app.

Both devices: the favorites search bar stays visible (the app scrolls it out
of view, leaving only the section index's tiny magnifier). Tools pack, GTools
and Tab Pro report as purchased; these one-time purchases are no longer sold.
The Tab Pro player is unlocked, but Pro (Guitar Pro / MIDI) tabs are not
fetched.

### Test harness

`make UGDEBUG=1` compiles a command channel into the tweak; `tweak/ugtest.sh`
drives it over SSH (launch via `tools/uglaunch`, tabs, search, rows, rotation,
screenshots). Release builds (`make`) contain none of it.
