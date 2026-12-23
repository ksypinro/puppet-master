# macOS driver fixtures

These fixtures are disposable test targets. They do not grant Accessibility or Screen Recording permission and do not read from the driver journal.

## Native fixture

Build with `swift build --package-path runtime/macos-driver -c debug`. Launch only in a reserved test session with `MACOS_DRIVER_FIXTURE_ORACLE_PATH` pointed at a new `.jsonl` file beneath the current user's temporary directory. Optional `MACOS_DRIVER_FIXTURE_RUN_ID` and `MACOS_DRIVER_FIXTURE_CASE_ID` bind records to a qualification run/case. The fixture-side oracle appends a monotonic operation sequence with run, case, window-instance and control IDs. It records non-secure synthetic fixture content privately so the harness can independently compare the application model; secure-field contents are never recorded. The view contains duplicate labels, a second window, a modal, delayed and counted actions, writable/read-only/disabled/secure controls, semantic toggle/slider, an ordinary text field and selection surface, keyboard/drag/drop surfaces, wide/deep trees, a long scroll target list, a virtualized picker, and a geometry toggle.

The driver CLI has no operation that reads this oracle. Harness code may inspect it after the fixture process exits. Missing oracle output makes a result inconclusive. Text controls include a plain AppKit-backed text field, the SwiftUI-bound draft bridge, a multiline AppKit text view initialized with a supplementary-plane emoji and a combining sequence, a normalizing submit field, and a synthetic secure field that never writes its contents to the oracle. The Phase 4 text case inventory is `evals/macos-driver/phase4/text-cases.json`; it describes expected application-model and selection evidence, including reserved IME and clipboard cases.

## Web fixture

Run `python3 runtime/macos-driver/Fixtures/WebFixture/server.py --oracle /absolute/private/scratch/receipts.jsonl`. The server binds to loopback only; port `0` selects an unused port and writes the chosen port to its launch output. The page provides a rich contenteditable composer, a native HTML form, destination selection, SPA navigation, popup, JS confirm, same-origin iframe and open shadow root. `--seed-identical` adds an old receipt identical to the rich-composer test draft. `?fault=drop_ack` commits an item and drops the response; the public UI still exposes its acceptance receipt. Every accepted submit appends an independent oracle receipt. Duplicate requests are deliberately accepted so retry bugs remain detectable. The oracle is private local evidence and has no dedicated network API, though the fixture UI exposes accepted items like a public conversation history.

Run the scoped browser qualification with `python3 runtime/macos-driver/browser/tests/integration.py`. Its owned Chrome launcher creates two same-URL tabs in a scratch profile; the driver is given only one target ID. The harness kills and restarts its own worker, reconciles the pending submission from public UI receipts, verifies the old identical item is not mistaken for new acceptance, and closes only the browser/profile it launched.

## Resource worker and result harness

Run `python3 runtime/macos-driver/Fixtures/ResourceWorker/worker.py --mode cpu --duration 2` (modes: `idle`, `cpu`, `memory`, `file`, `network`). Duration is bounded to 60 seconds; network mode requires the port printed by `echo_server.py`, which binds to loopback. File mode writes under the supplied scratch directory and removes its temporary file when finished. The runner should launch workers as child processes and register the returned process handle with `OwnedResourceLedger`; cleanup signals only registered child processes.

`tools/macos_driver_harness.py` records one of `pass`, `fail`, `blocked`, `unsupported`, `inconclusive`, or `not_run`. A pass requires the expected result, driver result, and independent oracle result to agree. The output includes host/runtime versions, prerequisite flags, artifact references and cleanup status. Fault schedules are ordered, deterministic cut points, not a live fault-injection mechanism.

Run offline harness tests with `python3 -m unittest tools/test_macos_driver_harness.py`. These validate fixture protocol and result accounting. They do not qualify live desktop input.

## Phase 4 runner

Use `python3 tools/qualify_macos_phase4.py --suite offline --run-dir /absolute/new/private/run-dir` for the offline SwiftPM suite. Live suites require an explicit private `--scope-file` with `schema`, `authorization_id`, `allowed_suites`, and timezone-qualified `expires_at`; the preflight-only live runner currently records cases as `not_run` and launches no apps until a reviewed suite adapter is added. `--run-dir` must not already exist. The report records the frozen acceptance-matrix inventory, build/schema hashes and any output artifacts.

## Phase 7 complete matrix

Run `python3 tools/macos_driver_harness.py browser-qualify --require-native` after building the runtime. The web fixture includes both frame origins, node/frame replacement, overlays, alert/confirm/prompt, confirm-on-submit, upload/download, and public acceptance IDs. The AX fixture exposes a destination and unique public receipt IDs; its private oracle contains no raw draft. The seven named crash hooks assert zero pre-input commits or one post-input commit, never automatic replay. The report preserves native permission blocks separately from browser passes.

The owned AX form uses an AppKit text field bridged into SwiftUI so semantic Accessibility value replacement updates the application binding. Native qualification launches its uniquely identified app through LaunchServices, checks public receipt content against the independent oracle, and refuses token replay. Read-back of a field value alone does not establish submission acceptance.


## F–H harness contract (17 October 2026)

Oracle entries carry private run/case/window/control instance identities, monotonic operation sequence and a truncation flag. Any missing/truncated/mismatched stream is inconclusive. Resets append evidence; they never erase it. Only the fixture/harness receive MACOS_DRIVER_FIXTURE_* variables. The runtime environment strips them.

Fixture-only private barrier commands use a fresh UUID and exact instance_id. Commands replace a control/window, clear focus, edit draft, move geometry, suppress Apply or reject model updates; a .handled.json artifact prevents replay. Driver fault hooks are separate and require a test build:

```sh
swift test --package-path runtime/macos-driver --scratch-path /tmp/puppet-phase4-fgh-fault-build \
  -Xswiftc -DMACOS_DRIVER_FAULT_INJECTION --filter NativeFaultHookTests
```

Driver scope JSON has schema macos.driver.test_fault_scope, fixture_bundle beginning ai.puppetmaster.phase4.run, a fresh nonce (at least 32 characters) and barrier_directory beneath the owned temporary root; the scope file/directory must be private. Driver acknowledgments are <point>.<nonce>.entered JSON, released by <point>.<nonce>.release. Fixture commit acknowledgments are before/after_apply/submit/delayed_commit.entered containing the point name, with a matching .release. tools/macos_phase4_faults.py implements both protocols and seeded schedules. Neither protocol supplies success to the verifier.

Live runner command shape (documentation only; existing deferrals are not reopened):

```sh
python3 tools/qualify_macos_phase4.py --suite text --cases A01-OP-insert,A01-OP-append \
  --seed 42 --run-dir /absolute/new-private-run --scope-file /absolute/human-created-scope.json
```

Minimum scope fields: schema=macos.driver.phase4_scope, authorization_id, allowed_suites, timezone-bearing future expires_at. Optional reopened_deferred_case_ids requires existing explicit human authorization; input_source_ids declares the permitted configuration. See docs/macos-driver/phase-4-plan/phase4-scope.schema.json. No command should automatically change keyboard layout or grant Accessibility/event-posting permission.

The 15-case text inventory includes positive/failure cases and explicit prerequisites. Actual AppKit text/delegate, selection and viewport state supply independent oracle records. The rejected-model fixture mode intentionally makes AX readback insufficient. Secure-field values and secure keystrokes are excluded. These fixtures do not qualify arbitrary third-party editors.

## Current K runner invocation

After explicitly reopening the intended live scope, build the current package and pin both resulting executables:

```sh
swift build --package-path runtime/macos-driver
python3 tools/qualify_macos_phase4.py --suite semantic --cases A01-OP-press \
  --driver-binary "/absolute/current/bin/macos-driver" \
  --fixture-binary "/absolute/current/bin/macos-driver-fixture" \
  --scope-file "/absolute/owner-only/approved-scope.json" \
  --run-dir "/absolute/new/run-directory"
```

Use the absolute directory reported by `swift build --package-path runtime/macos-driver --show-bin-path`; a stale or unrelated executable is refused before fixture launch. For a separately instrumented faults build, use the same absolute `--build-scratch-path` used to create the pinned binaries, and explicitly select `--fault-injection`. The normal build ignores fault activation environment variables.

`MACOS_DRIVER_FIXTURE_COMMAND_DIR` enables only the private once-ID command channel; it does not pause mutation callbacks. `snapshot_clipboard` records a bounded supported representation inventory with SHA-256 hashes, not clipboard contents; racing, unreadable or unsupported snapshots are incomplete. This probe is used only by the clipboard case after live authorization. Existing `MACOS_DRIVER_FIXTURE_BARRIER_DIR` retains the independently blocking barrier protocol for fault campaigns.
