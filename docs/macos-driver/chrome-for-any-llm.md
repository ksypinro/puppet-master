# Chrome for any LLM: what is possible and what to add to the driver

Research and scratch tests, 24 December 2026. **Status: step 1 was built the same day; steps 2 to 4 are not started.** The findings below describe the driver before that work. [Core browsing](../../skills/macos-driver/references/core-browsing.md) describes what it does now. One step 1 item changed: element positions come from screenshots, not from the outline.

Tests ran on Chrome 159.0.8154.113 with the driver's pinned `playwright-core` 1.63.0, without a visible window, on throwaway profiles. No personal profile was touched. Section 10 lists what was not tested.

## 1. Answer

- **Chrome can do almost all of it.** 41 of 43 abilities worked with the Playwright version the driver already ships. No new download is needed for the core.
- **The driver offers 11 of the 43 today**, and 5 more in part. It cannot open an address, read a page's text, or type with real keys.
- **Most of the gap can be added to the driver.** Step 1 below takes it to 29, and step 3 to 38. Step 2 adds the user's signed-in Chrome. A scratch copy of the worker already runs most of step 1.
- **"Any LLM" is realistic for access, not for results.** One small set of tools can serve every model. How often a task succeeds still depends on the model.
- **Safety has to live in the driver.** No model reliably resists hostile web pages, so the driver must limit sites and ask the user before consequential clicks. Today it does neither well enough (sections 3 and 6).

## 2. What works in Chrome, and what the driver offers

"Driver today" comes from running the real worker, its code, and the project's earlier browser qualification.

| Ability | Tested in Chrome | Driver today | Plan |
|---|---|---|---|
| **Reading** | | | |
| Whole page: headings, text, tables and controls, with element refs | Works | Partly: controls only | Step 1 |
| Plain page text | Works | No | Step 1 |
| Frames from other sites | Works | Yes, one chosen frame at a time | Has it |
| Open shadow DOM | Works | Yes | Has it |
| Closed shadow DOM | Works, through Chrome's accessibility tree | No | Step 3 |
| Page screenshot, visible part or full length | Works | Partly: Mac window capture only | Step 1 |
| Element positions on screen | Works | No | Step 1 |
| Text of a PDF opened in Chrome | Did not work | No | Download the file and read that |
| Chrome's own pages: settings, history, bookmarks, extensions, downloads | Works (reading) | No | Keep blocked on purpose |
| **Moving around** | | | |
| Open an address | Works | No | Step 1 |
| Back, forward, reload | Works | No | Step 1 |
| Open and close tabs | Works | No | Step 1 |
| Switch tabs | Works | Yes | Has it |
| Follow a popup | Works | Yes | Has it |
| Work in a background tab | Works | Yes | Has it |
| Separate session without shared cookies | Works | No | Step 3 |
| **Acting** | | | |
| Click a normal button or link | Works | Yes | Has it |
| Click other clickable things: custom checkbox, tab, clickable text | Works | No | Step 1 |
| Checkboxes and radio buttons | Works | Partly: listed as text boxes | Step 1 |
| Double-click and right-click | Works | No | Step 1 |
| Hover menus | Works | No | Step 1 |
| Drag and drop | Works | No | Step 1 |
| Click by position, for canvas apps | Works | No | Step 1 |
| Scroll with the wheel | Works | Partly: only to a listed control | Step 1 |
| Type with real key presses | Works | No | Step 1 |
| Keyboard shortcuts | Works | No | Step 1 |
| Fill text fields and rich text editors | Works | Yes | Has it |
| Dropdowns and date fields | Works | Yes | Has it |
| Press Submit, Send or Post on a real site | Works | No: refused by name | Step 1 |
| Answer page dialogs | Works | Yes | Has it |
| Upload files | Works | Yes | Has it |
| Download files | Works | Yes | Has it |
| Grant a site permission, such as location | Works | No | Step 3 |
| **Deeper tools** | | | |
| Limit the agent to chosen sites | Works, see section 6 | No | Step 1 |
| Console messages and page errors | Works | No | Step 3 |
| Network list and response bodies | Works | No | Step 3 |
| Replace a network response | Works | No | Leave to a debugging tool |
| Run JavaScript in the page | Works | No | Step 3 |
| Performance metrics | Works | No | Leave to a debugging tool |
| Phone-size emulation | Works | No | Step 3 |
| Save the page as PDF | Works | No | Step 3 |
| Record video | Partly: live frames worked; Playwright's recorder needs ffmpeg | Partly: Mac window recording | Use the driver's own recorder |
| Tools a site publishes for agents (WebMCP) | Works, behind a Chrome flag | No | Step 3 |

## 3. The driver's browser part today, measured

**It misses most of the page.** The driver lists visible buttons, links and fields, and returns no headings, paragraphs or tables. Share of the distinct words on each page that the reader returned:

| Page | Driver today | Playwright's page snapshot |
|---|---|---|
| Wikipedia article | 43% (stopped at its 500-item limit) | 99% |
| GitHub repository | 48% | 100% |
| MDN reference page | 35% | 100% |
| Chrome developer docs | 26% | 100% |
| W3C tabs example | 25% | 100% |

**It is slow on large pages.** It makes one round trip per control. One page at a time:

| Page | Driver today | Snapshot of the whole page |
|---|---|---|
| python.org | 157 controls in 1.1 s | 0.05 s |
| GitHub | 286 controls in 2.8 s | 0.13 s |
| Wikipedia | 500 controls in 4.5 s | 0.17 s |

With five to eight heavy pages loading at once, it passed its own 15-second cut-off and returned nothing on four of the eight sites tried.

**Its button guard checks the wrong thing.** It refuses names that start with Send, Submit or Post, and nothing else. In the preparation step, where nothing is clicked:

- Refused: `Send`, `Submit`, `Post`, `Post comment`.
- Allowed: `Pay now`, `Place order`, `Buy now`, `Transfer funds`, `Delete account`, `Publish`, `Reply`, `Confirm`, `Sign up`.
- A `Pay now` button built as `<input type=submit>` was allowed and shown to the model with no name at all.

The skill text tells the model to be careful with consequential actions, but the software does not enforce it. The way round the refusal, `profile.submit`, needs page attributes that only this project's test pages have.

**One instruction is out of date.** `clinerules/17-macos-driver.md` still says browser automation is not implemented, so a model in Cline will report that it cannot use a browser.

## 4. Ways to connect to Chrome

| Way | Signed in? | What the user does | What the agent can reach | Driver work |
|---|---|---|---|---|
| **Separate Chrome profile started by the driver** | Only where the user signs in inside that profile | Sign in once, by hand | That profile only | Small. It attaches the way the driver does now |
| **Playwright Extension in everyday Chrome** | Yes | Install the extension, approve the connection, choose tabs | Chosen tabs and the tabs it opens | Medium. Needs Playwright 1.66 |
| **Chrome's approval mode (144 or newer)** | Yes | Turn on remote debugging, then click Allow for each connection | Every window and tab in the profile | Medium. Needs new discovery and a longer wait |
| Debugging port on the everyday profile | | Not available since Chrome 136 | | |

- **Separate profile.** Chrome 136 and later [ignore the debugging switches on the default profile](https://developer.chrome.com/blog/remote-debugging-port), so a separate folder is required. It is the only way in which the driver can fully enforce a site list, because that needs launch options.
- **Extension.** The client [reaches only its own tabs](https://github.com/microsoft/playwright/blob/main/packages/extension/README.md). It can read cookies but not change them. This fits the driver's rule of naming each tab. Playwright 1.66 [added the `extension://` connection](https://github.com/microsoft/playwright/blob/main/docs/src/release-notes-js.md); the driver pins 1.63. The extension uses `chrome.debugger`, which [offers only some of Chrome's debugging features](https://developer.chrome.com/docs/extensions/reference/api/debugger).
- **Approval mode.** [Google's guide](https://developer.chrome.com/docs/devtools/agents/use-cases/auto-connect) describes the setup. On a throwaway profile, `/json/version` returned 404 and the connection waited for approval. The driver needs tab ids before it connects, which this mode does not list, and it stops waiting after 5 seconds. It cannot use this mode as it stands.
- **Copying cookies into another profile is not a shortcut.** Google is [tying sessions to the device](https://blog.google/security/protecting-cookies-with-device-bound-session-credentials/), first on Windows, with macOS announced.

**Recommendation:** make the separate profile the default, and offer the extension for tasks that need the user's signed-in tabs.

## 5. What to add, in order

### Step 1: core browsing, for any LLM

- **Read:** page snapshot with element refs (visible part, controls only, or whole page, with text search), plain text, and screenshot.
- **Move:** open an address, back, forward, reload, open and close tabs.
- **Act:** click, double-click, right-click, hover, drag, wheel, click by position, real typing and shortcuts.
- **Safety:** a user confirmation step in place of the name check, and a site list enforced by a proxy the driver owns.
- **Start Chrome:** launch a separate, persistent profile. The user currently has to start Chrome and find tab ids by hand.
- **Access:** a small MCP server beside the existing command line and skill.

No download is needed. The work touches the worker, `Models.swift`, the mutation list in `main.swift`, the JSON schema, browser tests, the skill text and the Cline rule. The Phase 4 ledger must be regenerated and the Phase 7 browser tests rerun.

**What the prototype showed.** A scratch copy of the worker gained most of these operations in 32 dense lines plus 4 changed lines, with a 37-line MCP server in front. It used the worker's existing socket and its prepare-then-execute permits. All 24 checks passed twice, including a Wikipedia search from start to finish in 2.7 seconds. It did not include starting Chrome, the proxy, the Swift side, the journal or proper tests, so expect the real change to be many times larger.

Two lessons to keep:

- Wait briefly for the page to settle after each action.
- Before a drag, move to the source and wait. An open hover menu that closes can shift the page and spoil the drag.

### Step 2: the user's signed-in Chrome

- Upgrade `playwright-core` from 1.63.0 to 1.66 (a download) and repeat the browser qualification.
- Add the extension connection, with the user choosing the tabs.
- Playwright 1.64 made the element-ref lookup a public feature. In 1.63 the prototype relied on an undocumented selector, so this upgrade also removes that risk.

### Step 3: deeper tools, off by default

Console, network reading, JavaScript, PDF export, phone size, site permissions, separate sessions, closed shadow DOM and WebMCP. Hide cookies, tokens and authorization headers in anything returned.

[WebMCP](https://developer.chrome.com/docs/ai/webmcp) lets a site publish tools for agents. It is in an origin trial, and [Chrome's tracker](https://chromestatus.com/feature/5117755740913664) proposes shipping it in Chrome 162, while Safari's team opposes it. It worked here behind a flag, so it can wait.

### Step 4: prove "any LLM"

Run the same 10 to 20 tasks with several models, large and small, through the project's evaluation harness. This costs API money and needs the owner's approval.

## 6. Safety the driver must enforce

**Why the model cannot be trusted alone.** Google says [safety cannot be guaranteed inside the model itself](https://developer.chrome.com/docs/agents/security). Published results vary widely. One 2026 benchmark saw [attacks that adapt to the defence succeed about 92% of the time](https://arxiv.org/abs/2611.29268), while another found [none of 140 hand-written attacks worked](https://arxiv.org/abs/2606.05233) on two recent models.

**Site list.** Twelve ways for a page to reach a site outside the list were tried against each method. Without protection, all twelve got through.

| Method | Got through |
|---|---|
| Playwright's `route()` | Redirects, redirects in popups, WebSocket, WebRTC |
| Chrome request interception on every tab, frame and worker | WebSocket, WebRTC |
| Proxy owned by the driver | WebRTC |
| **Proxy owned by the driver, with direct WebRTC turned off** | **None** |
| Host rules fixed when Chrome starts | None |

The proxy is the better choice because its list can change during a session. The proxy and the host rules both need launch options, so signed-in Chrome is limited to request interception and its two gaps. The user should be told that.

**Confirmation.** Ask before paying, ordering, sending, posting, deleting, publishing, agreeing to terms or granting a permission. [Chrome's own agent](https://blog.google/security/architecting-security-for-agentic/) also asks before purchases, payments and messages. The approval must come from the user through the host app, never as an argument the model can set. The prototype ignored a model that tried to confirm for itself.

**Also keep:**

- No passwords or payment details.
- No `file:` or `chrome:` addresses, and no private network addresses unless the user names them.
- Page content marked as untrusted data.

## 7. One driver, three ways in

| The LLM runs in | How it reaches the driver |
|---|---|
| A coding agent with a shell | The existing command line and skill |
| A chat app that supports MCP | The new MCP server |
| The user's own program | The same tool definitions, passed as JSON |

**Reading cost.** Approximate tokens per look, at four characters per token:

| View | Tokens |
|---|---|
| Visible part of the page | 700 to 2,700 |
| Controls only | 700 to 6,400 |
| Plain text of the page | 1,400 to 5,100 |
| Whole-page snapshot | 5,000 to 34,500 |

The visible part should be the default. A whole Wikipedia article would overwhelm a small model. The prototype's ten tool definitions cost about 680 tokens.

**Results depend on the model.** With the same agent software, [one study](https://arxiv.org/abs/2602.02468) measured 53.7% task success with Gemini 3 Pro and 25.7% with the much smaller Qwen-3-VL-8B. Models that cannot see images can use everything except canvas apps and other purely visual pages.

## 8. Build or reuse

| Tool | Strength | Why it does not replace the driver |
|---|---|---|
| [Chrome DevTools MCP](https://github.com/ChromeDevTools/chrome-devtools-mcp) 1.17.0 | Google's own; 68 tools, strongest for debugging and performance | No Mac app control or action journal. Sends usage statistics to Google unless turned off |
| [Playwright MCP](https://github.com/microsoft/playwright-mcp) 0.0.88 | Broad browsing; supports the extension | States that it is not a security boundary, and its site list does not cover redirects |
| [agent-browser](https://github.com/vercel-labs/agent-browser) 0.45.1 | Fast command line, site list, confirmations | Browser only; a second tool to install and trust |

If the only goal were Chrome, one of these would do the job today. Extending the driver is worthwhile for one skill that covers Chrome and Mac apps, with one journal and one set of safety rules. Point to Chrome DevTools MCP for performance work instead of rebuilding it. Anthropic's [browser use tool](https://platform.claude.com/docs/en/agents-and-tools/tool-use/browser-use-tool) is a good checklist for tool names and defaults.

## 9. Limits that remain

- **Signing in.** Google [may refuse sign-in in a browser controlled by software](https://support.google.com/accounts/answer/7675428). The user signs in, then the agent continues.
- **CAPTCHAs and bot checks.** Hand these to the user. Sites can tell that the browser is automated, and one test site refused the requests as too frequent.
- **Prompts outside the page.** Touch ID, Keychain and system dialogs are not part of the page. The driver's Mac side may reach some of them.
- **PDF text in Chrome's viewer.** Download the file instead.
- **Company-managed Chrome.** Policies can turn debugging off.

## 10. Not tested

- A visible Chrome window, or any signed-in account.
- The extension connection, and approval mode past the approval prompt.
- Any real LLM using the prototype.
- WebRTC to a bare IP address, and DNS lookups as a way to leak data.
- Protected video, Google Docs and similar canvas apps, and other Chromium browsers.
