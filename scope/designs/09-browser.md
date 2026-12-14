# 9 · Browser (⌘⇧B)

A browser for development inside KinTerm: see your dev server next to the
agent working on it, inspect it with Chrome's DevTools, and let agents drive
it. It's Chromium (CEF), so pages behave like they do in Chrome.

- **Open:** View › Browser or `⌘⇧B`, or `kinterm-browser open 3000` in any
  KinTerm terminal. `⌘`-clicking a `localhost` link in a terminal opens it
  here too (View › Browser Options › Open Localhost Links Here).
- **Where:** beside the terminal, one browser per terminal tab (drag its edge to
  resize). **In Grid View** it's one more tile in the grid, like the review
  tile; every agent stays on screen.
- **Own window:** the window button in the toolbar (or the grid tile's
  header, or `kinterm-browser window`) moves the browser into a window of
  its own that you can resize and put anywhere; the same button there puts
  it back beside the terminal. The page reloads at the same address on the
  move (Chromium doesn't draw a view moved to another window), and docked
  DevTools come along.
- **Address bar:** a port (`3000`) or `localhost:5173` opens the local dev
  server, a domain gets https, anything else is a search.
- **DevTools** (🔨 or `⌥⌘I`): docked under the page in the panel, with a
  draggable divider, and a **tile of its own** in a grid. The header button
  moves them into a window. All of Chrome's DevTools: Elements, Console,
  Sources, Network, Performance, Memory, Application.
- **Console errors** show as a red count in the toolbar; click it for
  DevTools.

## Tabs

Each browser has tabs of its own: the one beside a terminal, a grid tile,
a browser window. They stay with it when it moves between them.

- **The strip:** over the toolbar once there are two tabs (one tab looks
  as before, with a `+` in the toolbar). Click to switch, × to close, drag
  to reorder, `+` for a new one. Each shows the page's title; a spinner
  while it loads, a warning while it has console errors. Right-click:
  New Tab, Duplicate Tab, Reload Tab, Let Agents Use This Tab, Copy
  Address, Open in Your Default Browser, Close Tab, Close Other Tabs.
- **Keys,** while the page or its address field has the keyboard (as in
  Safari and Chrome; elsewhere they stay the terminal's): `⌘T` a new tab
  (blank, the keyboard in its address), `⌘W` closes the tab (the last
  one closes the browser), `⌘⇧]` / `⌃Tab` the next tab, `⌘⇧[` / `⌃⇧Tab`
  the one before.
- **Links:** `target=_blank` and `window.open` from a click open a tab
  in front, right after the tab they came from; `⌘`-click and
  middle-click open one behind it, as in Chrome. The new page has no
  `window.opener`. A `window.open` without a click opens in the same tab.
  Closing a tab goes back to the one that opened it.
- **⌘-clicked localhost links** from a terminal go to the tab already
  showing that address, else a new tab.
- **Tabs not in front** stay open, hidden: they keep their place and
  state, and Chromium throttles them as it does background tabs. Each is
  a page process of its own. Moving the browser (panel ↔ window) reopens
  every tab at its address.
- **In a grid,** the tile's header shows the tab in front; its DevTools
  tile is that tab's.
- **Agents** use one tab: the one in front when they start, and it stays
  theirs while they work (until about three minutes after their last
  browser call), so switching tabs doesn't change the page under them.
  After that they follow the tab in front again, so "look at this page"
  means the one you see. While they hold a tab other than the one in
  front, it's marked with their cursor (blue while they work). Let Agents
  Use This Tab keeps them on one until you choose again or it closes.
- **CLI:** `kinterm-browser tab URL` opens a new tab in front, which the
  agent then uses (so it doesn't navigate away from your page);
  `tab next|prev|close|N`, `tabs` lists them (`>` in front, `*` the
  agents'). `status` marks each page `front` and `agents`.

## Downloads

- **Where:** straight to the Downloads folder, as in Chrome, without
  asking. A name that's taken gets ` (1)`, ` (2)`…; names are kept inside
  the folder (no paths, no hidden files).
- **The list** is the session's, from every browser, and isn't kept when
  KinTerm quits (the files are in the Downloads folder).
- **Toolbar:** no ⬇ button until something is downloaded this session.
  Then it appears, and the list opens on its own in the browser a download
  starts in. While files download, a ring around it shows how far they've
  got.
- **Menu:** View › Browser Options › Downloads (`⌥⌘L`) opens the list any
  time, in the browser in front; with no browser open, the Downloads
  folder in Finder.
- **In the list:** each file's progress; cancel one that's under way,
  show a finished one in Finder or open it (double-click), copy its
  address. Clear takes the finished ones off the list; the files stay.
  The Dock's Downloads stack bounces when one finishes.
- **Several at once:** a page that starts more downloads without another
  click (a "download all" button) gets a sheet first, as Chrome asks:
  Allow or Block. Chromium remembers the answer for the site.
- **How:** the module's `CefDownloadHandler` (without one, CEF's Alloy
  style cancels every download) and `CefPermissionHandler` for the
  multiple-downloads prompt. Progress reaches KinTerm as
  `KT_EVENT_DOWNLOAD` (JSON); `kt_browser_cancel_download` cancels.

## Devices

See the page as a phone, a tablet or another screen size, as Chrome
DevTools' device mode does:

- **Toolbar:** the 📱 button is a menu of phones (iPhone SE, iPhone 16,
  iPhone 16 Pro Max, Pixel 8, Galaxy S24), tablets (iPad mini, iPad Pro 13",
  Galaxy Tab S9), screen sizes (Laptop 1280×800, Desktop 1920×1080) and
  Custom Size… (width, height, pixel ratio, mobile, touch). While one is on
  the button shows its name and how much it's scaled, with a rotate button
  beside it. Fill the Browser turns it off.
- **What the page gets:** the device's viewport, devicePixelRatio, screen
  size and orientation, mobile mode (the viewport meta tag, overlay
  scrollbars), touch (taps instead of clicks, `maxTouchPoints`), and the
  device's user agent, `navigator.platform` and, for Android, Client Hints.
  The page reloads when the user agent changes, so the server sees it too.
- **How it looks:** the page is drawn at the device's size, centred at the
  top of the browser, scaled down when the browser is smaller. The page
  itself always gets the full size; screenshots are full size too.
- **One per browser**, kept across navigations and when the browser moves
  to its own window and back.
- **CLI:** `kinterm-browser device iphone-16 | 390x844x3,mobile,touch |
  rotate | off | list`, and `kinterm-browser device` for the one on now.
- **Agents:** the MCP server adds `set_device` and `list_devices`, and
  sends Chrome DevTools MCP's `resize_page` and `emulate`'s viewport to the
  same device. So the user always sees the size the agent is checking,
  and the agent's own connection never changes the viewport behind the
  user's back.
- **How:** KinTerm sizes Chromium's view and sets the rest with DevTools
  Protocol methods (`Emulation.setDeviceMetricsOverride`, `…UserAgentOverride`,
  `…TouchEmulationEnabled`) in its own DevTools session (CEF's
  `ExecuteDevToolsMethod`), not an agent's, so they last however agents
  come and go. A new browser for a device starts on a blank page and loads
  its address once the device is on, so the first request already has the
  device's user agent.
- **Chrome DevTools' own device toolbar** (in docked DevTools) sets the same
  things from DevTools' session; use one or the other.

## Agents

- **MCP:** View › Browser Options › Let Agents Use the Browser… adds a
  `kinterm-browser` MCP server to Claude Code (each account) and Codex with
  their own `mcp add` commands. It's Chrome DevTools MCP pointed at this
  browser: pages, clicks, typing, forms, screenshots, accessibility
  snapshots, console, network requests, performance traces, Lighthouse.
  Needs Node.js. Usage statistics and CrUX lookups are turned off.
- **CLI:** `kinterm-browser open|reload|back|forward|devtools|window|tab|tabs|device|close|status|port`
  is on every KinTerm terminal's PATH.
- **Seeing what an agent does:** while an agent's tool call runs, the
  toolbar shows an **Agent** badge, KinTerm blue (`#5CA0FF`) glows in from
  the page's edges, breathing slowly, and a
  blue cursor glides to where the agent moves, ripples where it clicks and
  rings the field it types into. It's drawn only while an agent is active,
  so your own mouse never gets a second cursor, and it's removed from the
  page when the agent finishes.

## Cost

- **Nothing until it's used.** KinTerm doesn't link Chromium; it loads the
  browser module with `dlopen` the first time a browser opens. Before that
  KinTerm only listens on a Unix socket (no CPU).
- **While open:** one page process plus Chromium's GPU and service
  processes; idle pages use no measurable CPU. Closing a browser ends its
  page process. Chromium's GPU and service processes stay until KinTerm
  quits.
- **App size:** about 330 MB more (Chromium). Builds without
  `macos/Browser/build.sh` don't include it and say how to get it.

## Safety

- The profile (cookies, storage) is KinTerm's own, in
  `~/Library/Application Support/<bundle id>/Browser`, not a browser you use
  day to day. Cookies aren't encrypted with a Keychain item.
- Chromium's sandbox is on for every page process.
- The DevTools Protocol port listens on 127.0.0.1 only, on a port picked at
  launch. Any program you run can reach it while the browser is open, as
  with Chrome's remote debugging.
- The control socket can only be used by you (0600).
- Links that would open new windows open as tabs of the same browser.

## Limits

- Apple silicon only for now.
- An agent uses one tab of its terminal's browser at a time; it can't
  open tabs through the MCP tools (`new_page`), only with `kinterm-browser
  tab`.
- Tabs aren't kept when KinTerm quits.
- Chromium updates come with KinTerm updates: bump `CEF_VERSION` in
  `macos/Browser/build.sh`.
