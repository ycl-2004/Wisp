# Wisp release notes

## Unreleased

### Added

- Questions can be copied like answers. A long error opens in full with a copy button.
- Settings → Capture can exclude an app picked from the ones running, without first
  summoning Wisp over it.
- The history list opens on its search field with the most recently used conversation
  first. Esc closes the list before the panel.
- Recording a shortcut refuses keys another Wisp shortcut already uses.

### Changed

- Apple Passwords and Bitwarden join the apps excluded out of the box. They are added once
  to an edited list as well.
- The empty conversation says what sending will attach: it follows the screenshot switch,
  the response mode, the capture mode, and whether the app in front is excluded.
- Context captured from an app excluded since is no longer sent with later questions. The
  questions and answers stay.
- Captions and Hold to Ask also stop when the screen locks, the displays turn off, or
  another user takes over the session.
- Streamed text reaches the screen about 25 times a second, and the conversation is saved
  every 3 seconds while an answer is written.
- A long answer is laid out as it scrolls into view. Writing a 40,000-character answer takes
  about half of one CPU core instead of all of it, and about a third of the memory.
- The panel reads Codex's model list from disk only when that file changed, not on every
  redraw.
- Caption commands ask through the panel's connection while no API key is stored, instead
  of failing with "no API key".
- Wording: shorter explanations and tooltips, "CLI" spelled the same everywhere, English
  buttons in title case, and one way of saying that a deletion cannot be undone. The welcome
  page says that settings stay on this Mac, not "everything".

### Fixed

- Answers: an answer in progress is saved with the "incomplete" mark, so quitting or a
  crash no longer leaves half an answer that reads as finished or a bubble that thinks
  forever. Stopping captions stops the answer being generated for the caption
  conversation. Answers over 40,000 characters keep their formatting. Table separators
  with one or two dashes render. Redrawing during a streamed answer no longer wipes an
  input method's composition. A question that got no answer, because the request failed or
  was stopped before any text arrived, is taken out of the conversation instead of piling
  up, and what it took from the input box returns there: the typed or spoken question, or
  the draft a command carried. It stays in the conversation when that text cannot go back
  (something else was typed meanwhile, another conversation is open, or Wisp is quitting).
  Deep re-answer tells apart two pages whose long URLs share their first 500 characters.
- Hold to Ask: words spoken while an answer is being written go to the input box instead
  of being discarded. A sentence whose ending was not recognized waits in the input box
  instead of being sent. Releasing before the microphone is ready says so.
- Enhanced shortcuts: a modifier used to click or scroll, or held for more than half a
  second, is not a tap. Key chords keep the modifiers held at key-down, so the release
  order no longer changes what is matched or recorded. The standard shortcut keeps working
  until an enhanced key is recorded and Accessibility is granted, and the island, the menu
  and Settings show the shortcut that actually works. Recording pauses Wisp's global
  shortcuts, so a combination another Wisp shortcut uses can be pressed and is refused with
  an explanation instead of firing. A modifier pressed in the middle of a drag is not a tap.
  Granting or revoking Accessibility takes effect without switching back to Wisp. Closing
  Settings or switching to another app ends a recording. A shortcut on an F key, an arrow
  or another navigation key is compared correctly with Wisp's other shortcuts.
- Commands: the default commands keep their shortcuts across launches. Shortcut records
  that belong to no command are removed.
- Panel: the collapsed panel no longer cuts off the input box when a notice row is shown.
  A dragged height survives collapsing and restarting, and a panel pushed down to fit
  returns to the edge you chose. A position remembered on the presentation display no
  longer puts the panel or the island under its cover.
- Opening Wisp again from Finder, Launchpad or Spotlight aims the panel at the app behind
  it instead of "Unknown app" with no screenshot.
- Screen sharing: the presentation display leaves out excluded apps and apps hidden from
  entire-screen captures. Entire-screen captures cut those apps by application, so a
  window opened just before the capture stays out. Changing either list while the
  presentation display is on takes effect at once.
- API: a timeout or disconnect after text arrived is reported as a cut answer, not as
  being offline. A reply that is a web page or another API points at the Base URL, 404 and
  redirects mention `/v1`, and 403 keeps the server's message. Test Connection accepts a
  gateway that answers with an event stream. A slow or unreachable Ollama is no longer called "not
  running", in answers or in Settings. Errors that say to check the Base URL offer Open Settings.
- Agent CLIs: stray or half-written output lines are skipped and a run is judged by its
  stop reason, exit status and output, the same way for all three CLIs. Timeouts carry the
  CLI's last output. Quitting or stopping an answer stops the CLI together with the processes
  it started (MCP servers and other helpers), and quitting deletes the temporary directories.
  A version or model-list check that times out does the same.
- Prompt: titles, URLs, selected text and page text can no longer close the context block
  or speak as the user. Selected text has the same length limit as page text. Page text sits
  between its own tags, so a line of dashes in a page reaches the model unchanged, and every
  section of the prompt given to a CLI starts with a label.
- Settings: the Capture page says when macOS refused to let Wisp read a browser's
  settings, instead of "no Chromium profile". The two switches on the Privacy page can be
  operated with VoiceOver and Voice Control. A model switched elsewhere updates the custom
  model fields. A connection test whose settings changed while it ran is discarded, and
  Settings says so. The
  first-run page shows the enhanced shortcut in use. The Model page says when a typed CLI
  path cannot be run and another copy is used instead. The General page no longer shows
  "Login Items: Setup Required" before Launch at Login was ever turned on. Capture mode
  says it applies in Deep mode, window capture says it falls back to the whole screen, and
  the language note matches the menu.
- Quitting: Wisp quits when asked while the welcome page or another sheet is open.
- Data: Conversation files keep at most 500 characters of a page URL. Delete All Data &
  Settings also turns off Launch at Login. Release builds ignore
  the diagnostic-file switch left on by a Debug build and delete its files at launch.
- English: counts use the singular for one, and the notch pill's "generating" text is
  translated.

### Documentation

- `PRIVACY.md`: when captions stop, what the 30-second caption window counts, the default
  exclusion list, what the presentation display leaves out, how CLI temporary directories
  are cleaned up, that AGY's `--sandbox` does not limit reads, that a folder permission
  prompt caused by a CLI names Wisp, and what the enhanced shortcut listener receives.

### Tests

- Unit tests no longer launch the installed `agy`, write this Mac's settings to
  `/private/tmp`, or leave fake-server directories in the temporary folder.

## 0.5.1 — 2026-11-27

### Fixed

- Enhanced shortcuts: a modifier used while typing (`Shift+A`, `⌘C`) or held as part of a
  chord no longer summons the panel on release. Caps Lock no longer breaks key
  combinations such as `Shift+Space`, and the left and right copies of a modifier match
  the same shortcut.
- Hold to Ask keeps the last words spoken before the release. If recognition fails after
  some words arrived, they are left in the input box. Sleep or locking the screen stops it.
- Captions no longer crash when they stop with audio still queued. The sleep notice no
  longer appears while captions are off. Soniox gives up after 15 seconds when the
  connection does not open, and stopping during the connection returns at once.
- Agent CLIs: a CLI that exits early can no longer terminate Wisp through a broken pipe,
  and error output left after it exits no longer blocks for seconds. Claude Code answers
  split by a tool call keep a paragraph break. AGY 1.5's `print_timeout` is reported as a
  timeout. Test Connection and the CLI version check could occasionally stay on "Testing…"
  forever after the command had already exited; they now return. Codex's default model is read from the top-level `model` key only (not from a
  profile table), and `CODEX_HOME` is honored.
- Deep mode keeps a chosen `-xhigh` AGY model instead of lowering it to `-high`. The
  built-in AGY suggestions list the models AGY 1.5.18 offers.
- API: Test Connection works with OpenAI reasoning models (`max_completion_tokens`).
  Errors inside a stream (`finish_reason: "error"`, an error on the choice) are shown as
  errors. A 400 that does not mention images is no longer reported as "model does not
  accept images". Gemini 4 models get the Quick and Deep reasoning levels.
- Page text from a page just over the length limit is marked as truncated. An empty tab
  title or URL no longer reaches the prompt as "missing value". Arc's JavaScript hint no
  longer points to Safari's menu.
- Whole-screen capture skips the Presentation Display.
- Delete All Data & Settings also hides the panel and resets the open Settings pages, the
  model lists, the island, the update notice and an unfinished shortcut recording. An open
  Settings page can no longer write a deleted API key back.
- Conversations: archiving a file from a newer version twice within one second works.
  Corrupt-file backups are pruned oldest first by number (`-10` is newer than `-2`).
  Unsaved caption conversations never become the conversation reopened at launch.
- Panel: it no longer auto-dismisses while a sheet, onboarding or a question being
  prepared is open. Hiding it cancels a question still being prepared; the text stays in
  the input box. Resizing stays on screen and no longer adds the caption row's height each
  time. The notch island resizes when displays change. First-run setup opened again from
  Settings, and the panel's confirmation alerts, now appear above the Settings window instead
  of under it.
- Window layering: the Settings window stays above the panel only while you are using it.
  Click the panel, another app or System Settings (opened from Wisp to grant a permission)
  and Settings becomes an ordinary window, so it no longer covers them, and the panel's
  popovers are no longer hidden under it. While first-run setup waits and you are in another
  app, the panel steps back too, so System Settings is not covered while you grant a
  permission.
- Markdown: a code block opened with ```` ``` ```` is no longer closed by `~~~`, an
  unfinished block shows while it streams, and Windows line endings render.
- English: "清除" reads "Clear" (it read "Reset"), and accessibility values follow the
  interface language. With no summon shortcut set, the island says "Not Set" and the menu
  item shows no shortcut, instead of `⌃⌥Space`.

### Documentation

- README, README.zh-CN and PRIVACY use the current Settings section and menu names.

## 0.5.0 — 2026-11-20

### Added

- **Presentation Display:** an optional virtual display mirrors regular app windows while
  filtering Wisp out, providing a separate screen to share. See the privacy section in
  the README for requirements and limitations.
- First-run onboarding: a sheet that connects a model, grants screen capture and teaches
  the summon shortcut. Readiness is judged on the connection actually selected.
- **Live captions**, replacing live listening. The captions button in the panel header
  (shown while voice is enabled) or `⌃⌥R` captions everything this Mac plays (the other
  side of a meeting, a video, music) as two lines under the panel header. Captions never
  use the microphone, keep only the last 30 seconds in memory and write nothing to disk;
  hiding the panel stops them. See [docs/live-listening.md](docs/live-listening.md).
- **Commands can attach the other side's words.** Any command can carry 0–30 seconds of
  captions, with or without a screenshot. Two are built in: Quick Ask (`⌃⌥A`, 10 seconds,
  no screenshot) and Ask About Screen (`⌃⌥D`, 30 seconds plus a screenshot). The answers
  go into a conversation that is never saved and is discarded when captions stop. By
  default these questions use the API connection even when the panel uses an agent CLI.
- **Soniox cloud recognition** as an option beside Apple on-device recognition, on your
  own API key (Keychain). What the Mac plays is sent to Soniox only while captions run
  and only if you choose it. Apple recognizes one language at a time; Soniox takes the
  chosen language plus English.
- **Answer automatically (experimental, off by default):** when the other side ends a
  sentence with a question mark and pauses for a second, Quick Ask runs by itself.
- **Quit Wisp from Settings → General and from the island's right-click menu.** With the
  menu bar icon turned off there used to be no visible way to quit. The notch-style island
  now has the same right-click menu as the desktop one (it had none).

### Changed

- **Wisp now requires macOS 26.** Captions use Apple's streaming `SpeechAnalyzer`.
- **Any spot on the panel that is not a control drags it**: gaps, margins, the title, the
  caption words, also on the first press from another app. The window now follows the mouse by Wisp's
  own arithmetic and cannot be dragged off screen: on a trackpad the system's window-drag
  entry points (`performDrag`, `WindowDragGesture`) did not move this panel at all, so the
  header's title, the only declared drag area, never worked.
- The pointer no longer changes shape over the panel's resize edges; the blue guide inside
  the border shows where it resizes. The top edge moves the panel instead of resizing it.
- The panel header is one row, and the collapsed panel is shorter. New conversation and
  the conversation and turn counts moved into the history list, the time the context was
  read moved into the title's tooltip, and capture details show only when something needs
  your attention.
- Settings → Audio is three groups: captions, the two voice shortcuts, and the permissions
  still missing.
- Page text is read once, without scrolling the page, and the script leaves nothing behind
  in the page.
- Diagnostic files appear in Settings → Data only in development builds.
- The interface ships in English and Simplified Chinese only. The machine-converted
  Traditional Chinese localization, never reviewed, is removed; the Chinese README is
  now Simplified Chinese (`README.zh-CN.md`).
- Anthropic presets move to the current models: Claude Haiku 5.5, Sonnet 5.5 and
  Opus 5.5. A model already saved in Settings is kept.
- KeyboardShortcuts 3.1.0 (its recorder works on macOS 26 and later); CI builds on
  macos-26 with Xcode 26.
- Conversations are stored as compact JSON instead of pretty-printed.
- The Settings window can be resized.

### Removed

- **Recording sessions**: transcripts and audio saved to disk, Stop & analyze, Add to
  draft, the transcript view, microphone and two-source capture for listening, and
  Settings → Data → Listening records. Live captions replace them and save nothing.
  "Delete all data and settings" still removes records an earlier version left behind.
- **Local speech models** (SenseVoice, Qwen3-ASR). sherpa-onnx and ONNX Runtime are no
  longer bundled.
- **Privacy cursor lock (experimental)**, with its probe and tests.
- **Scroll collection** for virtual-scrolling pages. A saved choice falls back to reading
  the page text.

### Fixed

- Panel: sending from the conversation list now shows the answer instead of streaming it
  behind the list; the list closes when the panel hides. "Context" on a question opens
  that question's context (it only changed its label). Return pressed while the panel
  re-captures after a click is sent when the capture finishes; Return pressed during an
  answer says why nothing was sent. At the turn limit a **New conversation** button
  (`⌘N`) appears and the placeholder says so; "New conversation" reuses an empty one.
  Deleting the conversation being answered stops the answer. Errors fixable in Settings
  (missing key, CLI not found, Ollama not running) get an **Open Settings** button.
  Streaming no longer pulls you back to the bottom while you scroll up to reread.
- Settings: picking "No built-in suggestions" no longer saves `__none__` as the model
  name. Onboarding offers System Settings when screen recording was denied before. The
  Capture tab refreshes when you come back from System Settings. "Wait 0 seconds" no
  longer shows while auto-dismiss is off. Ollama not installed offers a download link
  instead of a dead button. Deleting a command asks first, and an empty prompt is
  flagged. A failed Soniox key save is reported. English: "接法" is "Connection" (both
  menu headings read "Provider"), and macOS permission buttons read "System Settings…".
- The collapse arrow points the way the panel moves: up to open, down to close.
- An error a gateway sends inside an HTTP 200 stream is shown as an error, not saved as
  the answer (and no longer sent back to the model as its previous reply). A stream that
  ends without `[DONE]` or a `finish_reason` is marked as unfinished. A model that reaches
  its output limit also leaves a marked partial answer and reports why it stopped.
- Saving a new API key updates the Keychain item in place. A failed save no longer
  deletes the key that was working.
- After lowering the conversation limit below the number of conversations, “delete the
  oldest and create” removes as many as needed and creates the conversation; it used to
  delete one conversation per click and create nothing.
- “Delete all data and settings” now also resets response modes and their models,
  voice preferences, custom commands, keys left by removed features, the
  interface-language pin and app shortcuts. If files or API keys could not be deleted,
  the Settings window reports the failure.
- Page text keeps repeated lines. Code (`}`, `return`), tables and chat messages lost
  every repeated line, because the read deduplicated lines.
- Choosing an enhanced trigger (Shift, Globe, double/triple tap) unregisters the
  standard `⌃⌥Space` hotkey, which otherwise stayed captured system-wide and did
  nothing. The hide-menu-bar dialog names the shortcut that actually works.
- Audit rounds 1–7 (53 issues): bounded every CLI and HTTP read, capped streamed and
  error bodies, closed process-launch and capture races, made the conversation store
  refuse to overwrite unreadable or newer files and report read/write failures, never
  evict the conversation that is streaming, surfaced corrupt custom commands instead of
  overwriting them, and fixed the release checksum commands. Records are in
  `docs/records/`.
- Permission prompts follow the interface language (English strings added).
- A pending panel capture can no longer reopen a dismissed panel or run its stale action.

### Documentation

- PRIVACY.md and the README say plainly that Codex's read-only sandbox does not limit
  reads, unlike Claude Code's restricted mode.
- `docs/live-listening.md` is rewritten for live captions, with what was measured and
  what was not. PRIVACY.md and both READMEs describe captions, Soniox and the removals.

### Tests

- `WispTests` is the only place tests are written. The Linux harness copies the
  Foundation-only test files in at sync time instead of keeping diverged ports, also
  runs on a Mac without launching the app, and the round-6 end-to-end suites now run in
  macOS CI too. Tests that would fall back to a real installed CLI skip instead of
  spending a real request. Factory reset tests use temporary storage, and the stream
  and transcript checks also run under the English interface.
- `bash tools/verify-non-audio.sh unit|native|release` no longer refers to the removed
  cursor probe and tests.

## 0.4.0 — 2026-09-11

### Changed

- Apply screen-sharing privacy when information popovers and the notices sheet attach
  to their windows. Add a paired capture matrix covering ScreenCaptureKit filter updates,
  direct window capture, native video recording, and protected video-layer experiments;
  missing controls or frames are inconclusive. See the [research and limits](docs/screen-privacy-research-20260910.md).

- Quick with the camera off now skips capture when opening, refocusing, and sending.
  Follow-up questions retain chat history without attaching stale screen context.
  The shared toolbar shows turn counts and an Audio Settings shortcut; a single
  Quick/Deep toggle sits beside the composer. Voice-disabled panels hide voice controls.

- Quick now captures a fresh screenshot at send time without browser URL/title scripts,
  page-text extraction, or scrolling. Requests omit historical page bodies while preserving
  questions and answers. The selected model and camera attachment preference still apply.
  Deep reacquires browser context after Quick; retrying an older screenshot question requires
  matching window metadata before using the current page.

- The compact panel has three rows: title, shared controls, and text input. The camera
  icon toggles sending the captured image (blue means enabled); capture itself is unchanged.
  The information popover contains only available page-text details and capture notes;
  it hides when empty. Camera state and conversation counts appear only in the toolbar.
  The idle microphone shares the model and Quick/Deep row; recording replaces those controls
  with speech status and actions. Previous transcript actions remain in the microphone's
  context menu. The default compact height is now 110pt.

### Fixed

- Long model names now yield space to capture status and conversation counters in the
  compact header. The connection remains available in the model menu and tooltip.
- Commands with blank names show an "Untitled" fallback in both the panel and Settings.
  The command editor uses the shared type and border styles and labels its icon controls
  and question field for assistive technology.

### Added

- **Local cursor experiment.** Settings → Privacy adds an opt-in local cursor mode. While
  Wisp is active and hidden from capture, it draws the current cursor inside its own window,
  hides the system cursor, and restores it when leaving, deactivating, opening menus, disabling
  the option, or quitting. The drawn pointer stays an arrow even on resize edges; native clicks,
  text selection, scrolling, window dragging and resizing remain native. This is a capture-path
  experiment, not a guarantee for third-party sharing tools.

- **Resize guide.** The panel now shows a thin pale-blue rounded guide just inside its bounds,
  with small markers centered on each edge for the custom resize area. The guide is visual only
  and does not take over clicks or change the arrow cursor.

- **Capture range.** Settings → Capture adds Current window (the default) and Entire screen
  below the capture modes. Entire screen captures the display holding most of the focused
  window, or the one under the pointer, with a 2048-pixel long-edge limit instead of 1600.
  Wisp's own windows and excluded apps are always cut out. Choosing Entire screen shows a
  checklist of running apps to hide from entire-screen captures; excluded apps appear checked
  and locked. The prompt tells the model when an image covers the whole screen and names
  the focused app. The fallback used when no window matches now follows these rules too,
  instead of capturing the first display with only Wisp removed.

- **Selectable response modes.** Quick is the default; legacy Standard values migrate to Quick
  and are no longer customer-facing. Quick skips new page-text capture, while Deep uses configured capture and higher supported reasoning. Per-connection
  model overrides and configurable shortcuts remain editable during answers and apply to
  the next question. In-memory timing, explicit evidence/uncertainty instructions, and a
  single standard-tier fallback for explicit priority rejection. Fast remains preferred
  across modes where supported; actual model accuracy has not been benchmarked.

- The Model settings page now keeps the response table to Quick and Deep rows. The trailing
  information button contains the active connection, endpoint or CLI executable, and effective
  models, with English and Simplified Chinese translations.

- Quick and Deep are now icon-only controls on the Voice input row (or beside the composer when
  voice input is disabled). The compact panel defaults to a tight 140pt height, grows with
  multiline questions, and expands to the saved height when conversation history is opened.

- **Local speech models, discovered automatically.** Settings → Audio lists every
  sherpa-onnx model found under `~/Documents/huggingface/models/` next to Apple on-device
  Speech: SenseVoice (automatic or hinted language) and Qwen3-ASR (the model detects the
  language). Adding another model of a known architecture is a folder copy and Rescan,
  with no reinstall. Model files are checked structurally before they are offered, so a
  partial download or a different architecture cannot end the app on load. Background
  CPU inference, persisted engine/language options that migrate from 0.3, clear
  missing-model feedback; no model download or Apple Speech permission for local models.

- Local models no longer transcribe silence. SenseVoice turned every quiet batch into a
  stray syllable ("그.") that reached captions, records and drafts; batches that stay
  below the quiet threshold are now skipped.

- **Deep uses the High thinking level on Antigravity.** Quick sends the default model itself;
  Deep, unless it has its own model, sends the default model's High level when the CLI lists
  one (`gemini-3.6-flash-low` → `gemini-3.6-flash-high`). Codex and APIs already raise effort
  through parameters with the same model. Sending, Test Connection, the header menu and Settings
  now resolve the model in one place, so the label always matches what is sent.

- **Answer in Deep.** The last Quick answer has a button that answers the same question again in
  Deep, re-reading the page if it is still open, replacing the answer without using another
  turn, and restoring the Quick answer if the Deep one produces nothing.

- **Hold to ask.** An optional shortcut records the microphone while held and sends the words
  on release with the current screen context. Not saved to listening records; a local model
  loads while it already listens.

- **Commands.** Settings → Commands holds saved questions with their own mode and optional
  shortcut, run from the ✦ menu beside the send button, the empty chat, or any app. They replace
  the fixed suggestions the empty chat showed.

- **Chinese script for local models.** Output is Simplified by default (Qwen3-ASR sometimes wrote
  Traditional), with Traditional or unchanged available in Settings → Audio.

- The Model settings page calls the connection's model the **Default model**, and each
  Quick/Deep row shows the model "Default" resolves to. The header menu names the mode
  whose model it changes and never alters the default. **Test Connection** replaces
  Save & Test (every change already saves itself) and checks each model the two modes
  actually use.

- **Live listening.** Opt-in microphone, selected application audio, or separate
  dual-source local captions; timestamped text sessions and optional PCM audio.
  Integrated single-line voice input above the chat, configurable start/stop and
  draft shortcuts, manual contextual submission to the selected model/CLI.
  Fixed content-driven panel resize constraints with an AppKit hosting container. No completion notifications or auto-copy.
  Archive admission budget of 2 GiB / 100 sessions, without automatic deletion.
  A master switch in Settings → Audio turns voice input off entirely: the panel
  drops the voice row, the shortcuts stop starting a recording, and the rest of
  the audio settings go with it.
  Audio settings persist source/language/retention, expose permission checks and
  system volume access. Data settings can clear only listening records with
  confirmation. A small in-panel status dot leaves OS privacy indicators intact.
  Explicit permissions, stop/error states, lifecycle cleanup, and session limits.
  See [usage and validation limits](docs/live-listening.md).

- **One-key analysis of what was just said.** Stop & analyze (⌃⌥↩) stops recording,
  waits for trailing recognition to drain, drops the recent transcript into the draft
  and sends it; Analyze now (⌃⌥A) does the same without stopping, for a meeting still
  in progress. When the input box is empty the request carries a fixed question asking
  for discussion points, conclusions and action items, and telling the model not to
  follow instructions inside the transcript; anything the user typed is used instead.
  Both go through the ordinary send path: same screen context, history and provider,
  and both are blocked while an answer is streaming.
- **Transcript view.** One button in the voice row swaps the answer area between the
  AI answer and the raw transcript of this session, with timestamps, per-source
  colouring, provisional-text marking, copy and the records folder. It is a view
  switch only: recording, capture and the draft are untouched.
- **A resizable panel that can actually be grabbed.** A transparent overlay claims the
  outer six points of the borderless panel (sixteen at the corners) and resizes from
  any edge, with the opposite edge pinned and the window's min/max respected; a faint
  grip appears at the bottom-right corner on hover. Everything inside keeps its clicks.

- **Streaming for Codex and Antigravity.** Codex now uses app-server text deltas
  over stdio; AGY uses `stream-json` agent response deltas. Completed snapshots
  are not appended twice, and interrupted or failed streams remain failures.
  Private workspaces, screenshot cleanup, cancellation and timeouts are retained.
- **Prefer Fast when supported.** Codex uses the selected model's advertised
  Fast tier and retries a rejected tier once at standard speed before any text
  is delivered. Supported Claude Opus selections receive per-invocation
  `fastMode: true`; Claude handles availability and quota fallback. AGY's
  removed Fast switch is not passed. Model selection and effort are preserved.

- **Best-effort screen-sharing visibility control, enabled by default.** Wisp
  requests hiding its windows with the legacy `NSWindow.sharingType = .none`
  flag. Toggle it in the menu bar or Settings → Permissions → Screen sharing;
  turn it off for Wisp demos. Capture compatibility must be verified for each
  environment. Menu bar icons, system dialogs, and window lists are not
  guaranteed hidden. See [validation and reproduction steps](docs/screen-privacy-validation.md).
- **A local capture probe and browser preview page.** The native probe links
  the production `ScreenPrivacy.swift` against isolated test settings, creates
  synthetic windows, and compares display screenshots and video frames from a
  separate recorder process. It does not launch model providers or use Wisp's
  stored settings. The browser page previews an explicitly selected screen
  locally without uploading or saving it.

### Fixed

- Permission rows no longer offer Request once the permission is granted; the
  system will not ask a second time, so only the System Settings link remains.
- Menu-bar insertion callbacks no longer overwrite the saved visibility preference.
  An unexpected removal gets one recovery attempt; repeated removal opens the panel.
  Its Settings entry remains available even when macOS crowds the icon out.
- Opening the transcript expands a collapsed panel and leaves conversation history.
  Copy transcript remains available after staging and during an answer.
- Listening storage admission rejects linked roots, including dangling links.
  Analysis checks conversation capacity before consuming unstaged transcript IDs.
- Privacy documentation now states that the two explicit analysis actions send directly;
  Add to draft remains the path for reviewing text before sending.

- The menu bar icon stays the default and is no longer the only way back in. Turning
  it off now asks for confirmation and names the remaining entry points; launching
  Wisp again from Finder reveals the panel, and so does starting the app while the
  icon is disabled.
- A transfer now carries everything said since the previous one instead of the last 90
  seconds. Analysing every few minutes in a meeting silently dropped the minutes between
  two presses: they were outside the window, and the next transfer excluded them as
  already-seen segments, so they reached no request at all. The 12,000-character budget
  is now the only bound, and trimming happens per recognition batch before merging, so
  a long single-speaker stretch is cut at a sentence boundary rather than mid-word.
- Transcript staged into the input box reads as speech instead of a log: timestamps are
  gone, consecutive batches from one source are merged into a turn, a speaker label
  appears only when both sources are present, and provisional text is marked once per
  turn. Local records keep their full timestamps.
- The panel can be dragged again once expanded: the header's title area is a real drag
  handle, instead of relying on background dragging that the message list covers.
- Trimming the transcript to the draft budget drops whole turns from the oldest end
  instead of cutting mid-sentence.
- Use ephemeral, cookie-free and cache-free HTTP sessions; refuse redirects
  and require HTTPS for non-loopback API endpoints. Local Ollama HTTP remains
  supported. Configure the final HTTPS endpoint for redirecting gateways.
- Default launch update checks to off (preserve existing saved preferences),
  restrict the local support/debug directories to owner access, and exclude
  diagnostic capture/remote-show hooks from ordinary Debug builds as well as
  Release builds. Diagnostics now require `WISP_DIAGNOSTICS` explicitly.
- Document CLI process-argument exposure, local plaintext history, browser
  activity, and the limits of sharing protection in the end-to-end privacy audit.
  Both READMEs now state that the update check defaults to off and that the
  screenshot-rendering entry points need a `WISP_DIAGNOSTICS` build, with the
  command to produce one. Results are recorded in
  [the end-to-end privacy audit](docs/privacy-audit-e2e-20260907.md).

- **Optional menu bar icon.** The status item is drawn by the system, so the hiding
  request never applies to it and it shows up in every recording. Settings → Screen
  sharing can now hide it; the assistant panel grows a gear button in that state so
  Settings stays reachable without it, and the global shortcut is unaffected.

- Remove three functions that were defined but never called: `ScrollDriver.requestTrust()`,
  `PromptBuilder.estimateTokens()` and `ConversationStore.remainingTurns(in:)`. The
  accessibility prompt path was unused because Settings checks `isTrusted` and links to
  System Settings instead.
- Audit every surface Wisp puts on screen against several capture paths and record the
  gaps in [the all-surface visibility audit](docs/screen-visibility-audit-20260907.md):
  the menu bar icon cannot carry the hiding request, and the Settings window is visible in
  Mission Control while the assistant panel and island are not.

- Apply the hiding preference when the SwiftUI settings view attaches to its
  window, in addition to the existing app-window update observer. This removes
  reliance on a later update notification for that attachment path; it does
  not guarantee that every system-created surface is protected.
- Corrected the settings text, both READMEs, privacy policy, and source comments
  that claimed universal recorder compatibility and invisible window listings.
  The UI now distinguishes a hiding request from a verified capture result.
- Clear the temporary `window.__wispCollector` after ordinary page-text reads so
  browser pages do not retain the collected body in a Wisp-specific global.

## 0.3.0 — 2026-09-02

### Added

- **Automated regression and release-safety checks.** The new XCTest target
  covers Claude Code tool isolation, stream-result and auth parsing, prompt
  truncation, and private temporary-directory cleanup. GitHub Actions runs the
  tests, builds both Release architectures, verifies the signature, and rejects
  any package carrying `com.apple.security.get-task-allow`.

- **Claude Code joins Codex and AGY under Agent CLI.** Settings and the model
  menu now offer a third local CLI, reusing whichever Claude Code login is
  already on the Mac. It is the only one of the three that streams: with
  `--output-format stream-json --include-partial-messages` the answer arrives as
  `text_delta` events and is shown as it is written, where Codex and AGY both
  return one finished block. `thinking_delta`, `signature_delta` and
  `input_json_delta` are dropped, so reasoning and tool arguments never reach
  the answer. Screenshots travel the same way as AGY's — written into a
  temporary working directory and named by path — but Claude Code only reads
  files inside its workspace, so that directory is also the process's working
  directory; without it the screenshot is refused and the model answers from
  text alone while reporting that its read was denied. Measured against
  `claude 2.1.258`: a single-turn request at the default 60,000-character page
  limit reached roughly 180,000 tokens with no truncation, which is about two
  and a half times what AGY accepts, so the prompt budget here is 150,000
  estimated tokens rather than AGY's 56,000. There is no `claude models`
  command, so the model list is the documented aliases — sonnet, opus, haiku,
  fable — which track the latest release without a Wisp update. Testing the
  connection runs `claude auth status`, which answers both "is it installed"
  and "is it signed in" in about a fifth of a second without spending any model
  quota, and reports a missing login as its own error rather than letting the
  first real question fail.

- **AGY CLI support inside the Agent CLI section.** Settings and the model
  switcher can choose between the existing Codex CLI and the locally installed
  AGY CLI. Every request — with or without a screenshot — goes through AGY's
  JSON headless mode, in a temporary working directory that is removed when the
  request ends. AGY's headless input accepts text only and rejects an
  `image_url` content block, so a screenshot is written into that directory and
  named by path in the prompt, which AGY then reads from disk; this is the same
  shape the Codex provider already uses for image input. The executable is
  discovered at runtime and the model menu refreshes from `agy models`, so AGY
  updates are picked up without hardcoded version checks.
- **Context sent to AGY is capped, and the cut is declared.** AGY silently
  truncates its own input at roughly 71,400 tokens: 295,000 characters of page
  text went in, 71,407 tokens were counted, and the passage buried in the
  middle vanished while the model still answered as though it had read the
  whole page. Routing the same prompt through AGY's `stream-json` stdin channel
  behaved identically, so this is AGY's own limit rather than an argument-size
  problem. Wisp now fits the prompt to a measured budget itself, reusing the
  same head-75%/tail-25% truncation the capture path already applies, so the
  model is told what was dropped and roughly where. The budget of 56,000
  estimated tokens sits above the 60,000-character default page-text limit — a
  single-turn request at that default measures 67,877 tokens end to end and is
  passed through untouched — and below the point where AGY starts returning
  nothing at all. AGY carries about 30,400 tokens of fixed overhead before any
  of Wisp's own content; an attached screenshot adds only about 1,150, since
  AGY reads the file with a tool rather than inlining the image.
- **An empty answer from AGY is reported instead of shown as a blank reply.**
  AGY sometimes exits successfully with `status: SUCCESS` and an empty
  `response`, most often when the context reaches its input limit. That used to
  arrive as an answer with no text and no explanation; it now surfaces as an
  error naming the likely cause and pointing at the page-text limit.
- **A provider picker for the cloud endpoint, with six built-in vendors.** Settings → Model now leads with 服务商 instead of a bare Base URL field: pick OpenRouter, Google Gemini, OpenAI, Anthropic or 智谱 GLM and the Base URL, the model list and the key-console link all follow, with 自定义 keeping the old behaviour of typing any OpenAI-compatible address by hand. Each vendor carries three to five vetted models plus 自定义; the entry bar was OpenAI-compatible `chat/completions` **and** SSE streaming **and** `image_url` data-URL vision, since every Wisp request ships a screenshot. Groq is deliberately absent — its only vision model is still a preview — as is DashScope's mainland endpoint, whose Base URL now embeds a workspace ID and cannot be a fixed preset.
- **API keys are stored per provider.** The Keychain entry moved from one shared `api-key` to `api-key.<provider>`, so keys no longer overwrite one another when switching vendors; the key field, 清除 Key and 保存并测试连接 all act on the selected vendor only. A key is written when the field is done being edited — on blur, on return, on switching vendor, and on closing the window — rather than only when 保存并测试连接 is pressed, so filling one in and switching vendor no longer discards it. Writing on every keystroke would be worse than either: typing a key by hand would store `s`, then `sk`, then `sk-`, and switching vendor mid-way would leave a truncated key behind while the menu still marked that vendor as configured. An empty field never overwrites a stored key, since clearing one is what 清除 Key is for. An existing 0.2.x key is migrated at launch to whichever vendor its Base URL points at, reading the value actually written to `UserDefaults` rather than the registered default — 0.2.x shipped `api.openai.com` as that default and only wrote the key when the field was edited, so reading the current default would file an untouched OpenAI setup under OpenRouter, move its Base URL and model with it, and delete the only copy of the old entry. An install that never edited the field is pinned to the 0.2.x defaults instead; a fresh install is untouched and still starts on OpenRouter. Each vendor also remembers the model last chosen for it, so switching back does not re-send the previous vendor's model name to the new endpoint.
- The island's model menu gained a **服务商** section mirroring the settings page, marking vendors that have no key yet, so changing vendor no longer means opening Settings.
- **A capture mode setting, under Settings → 采集模式, with three levels.** *纯截图* sends only the window screenshot plus the page URL and title, injecting no script at all. *读取页面正文* (the default) also reads the page text, which is complete for ordinary pages. *允许滑动采集* additionally scrolls on-demand-rendered pages to collect the whole document; it needs Accessibility permission and briefly borrows the mouse pointer, so it is opt-in rather than the default.
- **Enhanced shortcut recording.** Settings → 权限 now keeps the standard `⌃⌥Space` path and adds raw-event recording for `Shift`, `Globe/Fn`, modifier-only keys, and double-/triple-tap sequences such as double-tapping Control. Enhanced mode uses Accessibility permission only while it is selected.
- **Full-document capture for on-demand-rendered pages** (Feishu Docs, Notion and similar), by injecting genuine system-level scroll events through `CGEvent`. These pages keep only the visible blocks in the DOM, so a single `body.innerText` stops mid-sentence at the bottom of the screen. Measured on a Feishu doc: driving the scroll container's `scrollTop` from 0 to 3726 left the rendered line count at 12 and the body text at 541 characters throughout, and a synthetic `WheelEvent` did nothing either — Chrome treats it as untrusted. Trusted `CGEvent` scrolling moved the same document from 1100 to 4469 characters over 28 steps, reaching the closing sentence. Collection stops when several consecutive steps yield nothing new, which is the only reliable end signal here: these documents load as they scroll, so `scrollHeight` keeps growing and the scroll container never reports itself at the bottom.
- The page scroll position is **restored exactly** after a collection pass, not reset to the top — the pointer is parked over the content, the page is scrolled back to the top for a known baseline, then returned to the user's original offset with an exact final step. Measured deviation: 0px.

### Changed

- **Both local CLIs share one command runner for their helper calls.**
  `codex --version`, `agy --version` and `agy models` each set up their own
  pipes; two of them attached a `Pipe` to stderr and never read it, which is the
  deadlock the streaming path already guards against and warns about in its own
  comments. Nothing was failing in practice — `codex --version` writes 18 bytes
  to stdout and nothing to stderr — but the trap sat one added startup warning
  away from firing. The shared runner drains stdout and stderr concurrently, and
  on timeout follows `SIGTERM` with `SIGKILL` a second later. That second signal
  is the part that mattered: without it a child that ignores `SIGTERM` holds the
  pipes open, both reads block forever and the call never returns, leaving
  Settings on 测试中… or 扫描中… with nothing to cancel it. A child that ignores
  `SIGTERM` now returns in 4.0 seconds against a 2-second timeout instead of
  hanging indefinitely.

- **The OpenAI model presets were stale and are refreshed.** `gpt-4o-mini` / `gpt-5-mini` / `gpt-5` gave way to the current `gpt-5.6-luna` / `terra` / `sol`, all three of which take image input. A fresh install now defaults to OpenRouter rather than a bare `api.openai.com` address it has no key for.
- **The 429 message no longer quotes OpenRouter's quota rules to every provider.** It states the generic shape — free tiers meter per minute and per day separately — and leaves the specifics to the rate-limit headers the response actually carries.

- **The header follows the active window on its own again — without reading the page.** While the panel is open, the app name, window title and URL keep up with whichever window is in front, including tab switches inside a browser, so the context no longer has to be refreshed by hand. This costs one `CGWindowList` title read per second, which starts no subprocess; the URL is asked for only when that title actually changes. Screenshots, page text and scroll collection are unaffected — they still happen only on open and on send. Following to a different page clears the text collected from the previous one rather than pairing a new URL with old content, and says so in the header; notes that need the user to act, such as a missing permission, survive the switch.
- **Capture no longer re-runs on its own when you switch apps or browser tabs.** Activating another app while the panel is open now only records the new target and marks the context stale; it no longer triggers a capture. Clicking a tab in Chrome reactivates Chrome, so the old behaviour scanned on every tab switch — with scroll collection enabled that meant the page moved by itself while the user was still browsing.
- **The panel appears before any page reading starts.** Opening it waits only for the screenshot, which has to be taken before the panel is on screen; reading the page text is no longer part of that wait. Previously the panel appeared only after the whole capture finished, so with scroll collection the user pressed the shortcut, saw nothing, and watched their page start scrolling on its own.
- **Scroll collection now happens when you press send, not when the panel opens.** Scrolling the page before the user has even decided what to ask reads as the machine acting on its own; doing it as the question is sent reads as paging through the document to answer it. A follow-up question about the same page does not scroll again — the collected text is reused until the context goes stale.
- **The panel no longer auto-hides while you are working in the app it captured.** Switching tabs in Chrome to find something is preparation for asking, so the idle countdown does not run there; it still runs once you move to an unrelated app.
- The model is now told explicitly whether the page text is **complete, truncated by the length cap, or never fully collected**, and these are reported as distinct conditions. When the text is known to be incomplete, the prompt requires the answer to name the sentence it stops at instead of deflecting with "there is more below".
- Page text truncation snaps to paragraph boundaries and the elision marker quotes the text on either side of the gap, so the model can tell which passage is missing rather than only how many characters.

### Fixed

- **Claude Code can no longer turn a partial stream into a successful saved
  answer.** A response now requires both a successful final `result` event and
  exit code 0; missing results, error results, and nonzero exits fail the turn,
  while any already displayed text is persisted with an explicit incomplete
  marker. `claude auth status` exit code 1 is now recognized as signed out.

- **The English build was sending the model a Chinese system prompt.** The catalog entry for the prompt carried one trailing newline the source string does not, so every lookup missed and fell back to the Chinese key — including its rule 5, "default to Simplified Chinese", which is exactly what pushes an English user's answer into Chinese. The 0.2.0 release fixed this once; rewording the prompt for capture modes reintroduced it. The English text now defaults to English rather than repeating the Chinese rule verbatim.
- **Sixteen multi-placeholder strings never resolved in English**, among them the menu bar's conversation counter, the context header's turn counter, and the HTTP-failure message. Their catalog keys were written in positional form (`%1$lld/%2$lld 个对话`) while both SwiftUI's `LocalizedStringKey` and Foundation's `LocalizationValue` look up the plain form (`%lld/%lld 个对话`), so each one fell through to the Chinese key. Keys are now plain; the translated values keep their positional specifiers, which is where they belong. Verified by diffing the compiler's extracted `.stringsdata` keys against the compiled `en.lproj` table: zero misses remain.

- Page text was read from the scrolling container rather than `document.body`, which returned *less* text on Feishu (606 characters versus 833) because the body and the breadcrumb live in separate subtrees.
- Lines shorter than four characters bypassed deduplication during scroll collection and were re-appended on every pass, so sidebar labels accumulated dozens of times over a long document.

### Security

- **Claude Code requests are isolated from the rest of the Mac.** Wisp now runs
  headless requests with `--restricted --tools Read --no-session-persistence`.
  The only file tool is Read, its workspace is a private `0700` temporary
  directory containing only this turn's screenshots, user/project settings are
  ignored, and Claude Code does not save a local session transcript.
- **Release builds no longer inherit `get-task-allow`.** Release configuration
  and documented packaging commands set
  `CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO`, and CI rejects regressions.

### Validation

- All 11 XCTest cases pass on macOS with Xcode 26.6, covering enhanced
  shortcuts, CLI prompt truncation, private temporary-directory cleanup, and
  Claude Code event, authentication, isolation, and completion handling.
- The ad-hoc-signed Universal 2 Release contains both `arm64` and `x86_64`,
  reports `0.3.0 (build 5)`, omits `com.apple.security.get-task-allow`, and
  retains a valid signature after a ZIP round trip.
- `Wisp-macOS-universal.zip` contains no `__MACOSX` or AppleDouble `._` entries,
  and its published SHA-256 checksum verifies.

## 0.2.0 — 2026-09-01

### Added

- **English localization, with an in-app language picker.** The app ships English and Simplified Chinese and follows the system language by default; Settings → General can pin it to either language regardless of the system setting, and offers to restart. 285 strings are translated, including the context-header chips, error messages, capture notes, and the model system prompt — an English user's requests no longer carry a Chinese prompt whose default-language rule pushed the model toward Chinese answers. A conversation's default title is stored as a language-independent sentinel and localized at display time, so a conversation created in one language does not show that language's title in the other.
- **Launch at login**, via `SMAppService`, with a toggle under Settings → General. When macOS holds the login item for approval, Settings says so and links straight to Login Items & Extensions.
- **Update checking.** Settings → General can ask GitHub once for the latest release tag at launch, and the menu bar gains a "download" item when a newer version exists. It sends nothing about you or your usage, never downloads or installs on its own, and can be turned off completely.
- **The island can be dragged anywhere on the desktop.** In its desktop form, hold and drag it to any position; it is remembered across launches and clamped back on screen when displays change. While you drag, it collapses to the small circle and rides directly under the cursor, so a screen edge cannot refuse it. Its stored position is the circle's own center rather than the window's corner, which is what lets the circle sit flush against an edge — anchoring on the fixed 372pt window kept it 166pt away. Expanding no longer always grows from the middle: against the left edge the pill grows right, against the right edge it grows left. The notch form still snaps to the notch, and the assistant panel is unaffected. Settings → Screen & Permissions has a **Reset position** button.
- **Third-party notices** are bundled with the app and readable from Settings → General → Open-source licenses, and checked in as `THIRD-PARTY-NOTICES.txt`.
- **A way out of the conversation cap.** At the limit, the new-conversation button now offers to drop the least recently updated conversation, naming it and asking for confirmation, instead of being disabled.
- A **General** tab in Settings, holding startup, update, storage-recovery, and about controls.
- `LICENSE` (MIT), `PRIVACY.md`, and this changelog.

### Fixed

- Capture warnings now retain whether they require user action instead of inferring that state from localized text.
- The conversation-cap eviction confirmation remains reachable when the assistant panel is open without the conversation list on screen.
- Codex CLI responses that finish at the wall-clock timeout boundary are no longer reported as timed out after the process has already completed.

### Fixed

- **The Codex provider could hang forever, and its stop button was a lie.** The reader blocked in `FileHandle.availableData`, where `Task.isCancelled` is never observed, so a codex process that stopped emitting output was never terminated, its temporary directory — holding that turn's screenshot — was never cleaned, and the stream never ended. Cancellation and a new 240-second wall-clock timeout now terminate the process itself (`SIGTERM`, then `SIGKILL`), which is what actually unblocks the read. `codex --version` in the connection test got a timeout too.
- **The Codex provider could deadlock on its own stderr.** Only stdout was drained, so once codex filled the stderr pipe buffer — which its startup warnings can do — both sides stopped. stderr is now drained concurrently.
- **Being offline showed "Generating…" for up to five minutes with no error.** `waitsForConnectivity` was on, so requests waited out `timeoutIntervalForResource` instead of failing. It is now off, and transport errors are mapped to specific, actionable messages: no connection, host not found, cannot connect, TLS failure, and timeout.
- **A future version could silently erase every conversation.** Swift's synthesized `Decodable` ignores property default values, so adding *any* field to `Message`, `Conversation`, or `ContextSnapshot` — with or without a default — would have failed to decode every existing file, sending it down the corrupt-backup path with no message to the user. Those types now decode tolerantly, unknown fields are ignored, and one damaged record drops only itself rather than the whole file.
- **A conversation file written by a newer Wisp is no longer overwritten.** The `version` field was written but never read. It is now checked before decoding; a newer file puts the store in read-only mode for that run and says so, with an explicit archive-and-reset escape in Settings.
- **Corrupt-file backups grew without limit and were never mentioned.** Every failed load left a timestamped copy that nothing cleaned up; the conversation list simply appeared empty. Backups are now capped at the newest three, and the panel shows a dismissible banner naming the backup.

### Security

- **Diagnostic entry points are now Debug-only.** `--dump-context`, `--show`, and the `--render-*` flags shipped in the public build. `--dump-context` let any local process borrow Wisp's Screen Recording grant to write a screenshot and full page text to a known path, and `--show` was posted through `DistributedNotificationCenter`, which does not authenticate its sender, so any local app could trigger a capture. None of them are compiled into Release builds.

### Changed

- Release packaging drops `--sequesterRsrc` from the `ditto` command, so the archive no longer contains a `__MACOSX` folder. The signature still verifies after the round trip.
- `ProviderConfig` is `Sendable`, removing one Swift 6 concurrency warning.

### Validation

- Debug build is clean; a build with `SWIFT_STRICT_CONCURRENCY=complete` also succeeds.
- Tolerant decoding was checked against six hand-built files — a v1 file missing fields, a file carrying unknown future fields, a file with one unparsable message, a file with one unparsable conversation, a newer-version file, and malformed JSON — using the shipping model types.
- Version comparison was checked over eleven cases, including `v`-prefixes, unequal segment counts, and pre-release suffixes; the update check was run against the live GitHub API.
- Island dragging was verified with synthesized mouse events: the window lands pixel-exact on the drag delta, persists, resumes from the dropped position, still opens the panel on a click, and is clamped back on screen for both partly and wholly off-screen stored positions.
- Both localizations were rendered offline and inspected.
