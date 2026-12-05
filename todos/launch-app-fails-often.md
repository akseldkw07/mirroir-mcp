# launch_app fails often on a real iPhone

Found 2026-11-09/10 on a real iPhone (iOS 26, Spanish UI, iPhone Mirroring on macOS 27), on
both `main` and the upstream sync branch (#23). Opening the same apps by hand (Home Screen
search pill, type the name, tap the top-hit icon) worked every time, so the apps and the
keyboard path are fine; `launch_app`'s own steps are what fail.

## Failures seen

| App | Message | What the screen showed |
| --- | --- | --- |
| TikTok (x2) | "Spotlight lists no app as its top result" | Top hit was the TikTok app icon, label OCR'd as "TIkTok" at about (54, 185); messages, links and a Settings row "TikTok / Apps" below |
| Safari | "Spotlight lists no app as its top result" | Top hit was the Safari app icon, label OCR'd as "Satari"; "Google" to its right; a Settings row "Safari / Apps" below |
| Reloj (x3), Clock | "Spotlight did not open (or the screen could not be read)" | Home Screen; the search pill opened Spotlight fine right after |
| Safari, TikTok | "Typed '...' into Spotlight but it never appeared on screen" | iPhone Mirroring was not the Mac's front app; keystrokes were fine once it was (the advice to quit and reopen Mirroring was wrong) |
| Reloj (once) | Launched | — |

## Likely causes to check

- **Top-hit check:** it seems to require the OCR'd label to match the name. A one-letter
  misread ("Satari", "TIkTok") fails it, and the Settings row with the exact name and "Apps"
  under it may be read as the top result instead.
- **Opening Spotlight:** the swipe-down (or shortcut) that opens Spotlight misses often; the
  Home Screen "Buscar" pill tap never did.
- **Front app:** typing while iPhone Mirroring is not frontmost loses the keystrokes, and the
  error blames the session instead of focus.

## To do

1. **Open an issue upstream** in `jfarcand/mirroir-mcp` with the table above (ask before
   posting; no personal data from the screenshots).
2. **Search the web** for other projects that launch iOS apps reliably through iPhone
   Mirroring or Spotlight (other iPhone Mirroring MCP servers or automation tools,
   Appium/XCUITest launchers, Shortcuts-based launchers) and note how they pick the result
   and confirm the launch.
3. Capture the failing Spotlight screens (TikTok, Safari) as fixtures and write failing
   tests for the top-hit check; make it tolerate OCR misreads (e.g. compare against the
   app-icon row position, or fuzzy match) and ignore Settings rows.
   **Partly done 2026-12-05** (the small-window top-hit PR): a top-hit heading misread by one
   letter ("Tap Hit") still counts, and when the window is too small for the icon detector
   (231x512 pt) the named label heading the row under that heading counts as the top hit
   without an icon. Fixture: the English Clock screen of 2026-12-01. Still open here: fixtures
   from the TikTok and Safari screens, and the recheck on the device.
4. ~~Make opening Spotlight fall back to the Home Screen search pill when the first attempt
   shows no search field.~~ Done differently in PR #28 (upstream 0.48): when Spotlight never
   shows the typed name, `launch_app` closes it and taps the app's Home Screen icon.
5. ~~Check focus before typing; when iPhone Mirroring is not frontmost, bring it forward
   instead of telling the user to quit and reopen it.~~ The wrong "quit and reopen" advice
   is gone in PR #28; the focus check itself was not verified.
6. ~~Recheck on the device: `launch_app` for TikTok, Safari and Reloj, five times each.~~
   Done, see below.

## Recheck on the device (PR #28)

| Date | Build | TikTok | Safari | Reloj |
| --- | --- | --- | --- | --- |
| 2026-11-15 | `69ea6e5` (0.48.0) | 5 of 5 | 5 of 5 | 5 of 5 |
| 2026-11-18 | `0228f23` plus the `EnvConfigAppIdentity` split (0.48.0 and the input fixes) | 4 of 5 | 6 of 6 | 5 of 5 |
| 2026-11-22 | `295ddbf` (0.50.3), mirror window 249x552 pt | 0 of 3 | 3 of 3 | 2 of 2 |
| 2026-11-25 | `2fe5c38` (0.51.0, PR #30), mirror window 238x528 pt | not tried | 3 of 7 | 2 of 3 |
| 2026-11-25 | `5d8672d` (`main`, 0.50.3), same window | not tried | 4 of 6 | 2 of 2 |
| 2026-11-27 | `10ad9f2` (PR #30 as merged, upstream's carnet#99 Return check), mirror window 231x512 pt | 1 of 1 | 1 of 1 | 5 of 5 |

The one failure (TikTok, fourth launch in a row, 2026-11-18): "Spotlight did not show
'TikTok' after it was typed ... Opening it from its Home Screen icon failed too: the Home
Screen did not show (its search pill was not found)." The next launch worked. The Mac was in
use by hand at the time, which may have taken the keys.

TikTok on 2026-11-22: Spotlight showed "TikTak - Abrir" in the field and "Tik Tak" as the top
hit's label, so the top-hit check refused it ("Spotlight lists no app as its top result"). The
0.48.0 server gave the same error the same day, so this is the OCR misread from the table at
the top (step 3), not a change in 0.50.3. The mirror window was smaller than on the earlier
dates (249x552 against 259x573 pt), which may be why the misread now happens every time.
Contactos, Calendario and a Home Screen tap on "zoom" opened the first time.

2026-11-25: each build was driven as a fresh server process per batch, and the first
`launch_app` of every process failed (5 of 5 processes, both builds) with "Spotlight lists no
app as its top result for 'Safari', so Return was not pressed", after 13 to 14 s against 8 s
for a launch that works. Later launches in the same process worked, apart from one Safari
launch on `2fe5c38`. So the first launch after a server start is its own failure, present on
`main` and not new in 0.51.0. A Home Screen tap on "citibike" opened Citi Bike the first time.

2026-11-27: every launch from the Home Screen worked, the first of each server process
included, and TikTok opened (read correctly this time). A second `launch_app` for Reloj while
Reloj was already open did not: twice the call said "Launched 'Reloj'" and left the phone on
Spotlight's results with "Reloj - Abrir" in the field (once on `10ad9f2`, once on the build
from before PR #30's last 18 commits), and once it failed with "Spotlight did not open (or the
screen could not be read), so 'Reloj' was not searched for; Return was not pressed."

Still open: steps 1 and 2, the rest of step 3, and the first launch after a server start (2026-11-25 note; not seen
on 2026-11-27). Also open: a launch of the app that is already in front reports "Launched"
while Spotlight stays up (2026-11-27 note above).
