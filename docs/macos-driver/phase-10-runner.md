# Phase 10 qualification runner

`tools/qualify_macos_phase10.py` implements repeatable selection of the offline, owned native, browser, bounded resource, owned process-replacement and isolated storage-pressure suites. Run from the checkout on macOS after building the runtime:

```sh
swift build --package-path runtime/macos-driver
python3 tools/qualify_macos_phase10.py --suite native --suite resources
python3 tools/qualify_macos_phase10.py --suite offline --suite browser
python3 tools/qualify_macos_phase10.py --suite replacement
python3 tools/qualify_macos_phase10.py --suite storage-pressure
python3 -m unittest discover -s tools -p test_phase10_qualification.py
```

Every invocation creates a new private directory below `evals/macos-driver/results`. Use `--run-dir /absolute/new/directory` to choose another location. Existing run directories are refused. Reports retain failures and identify unselected suites as `not_run`; exit zero means the selected suites passed, **not** that Phase 10 or release qualification is complete. Exit one means failure; exit two means a selected suite was blocked. No model requests are made.

The native suite opens a uniquely identified fixture app, captures a PNG and a one-second MP4, submits exactly one synthetic draft, compares its public receipt against the private fixture oracle, samples process/host telemetry, refuses a mismatched process generation, and checks live/exported replay counts and executor absence. It asserts capture process identity and file hashes, then verifies app shutdown. Each request/response, screenshot, recording, oracle and exported journal remains in the private evidence directory. The fixture's oracle is collected in the user temporary directory, as its contract requires, then copied into the retained evidence folder. The fixture never gains permission to write arbitrary oracle paths.

## Explicit model media lane

The standalone native runner can make two explicit Codex CLI calls using the existing login and `gpt-6-luna` at low effort:

```sh
python3 tools/phase10_integrated_smoke.py --model-media --recording-ms 1000
python3 -m unittest discover -s tools -p test_macos_model_media.py
```

This option prepares a random synthetic draft in the owned fixture, captures its window and a short recording, and sends the PNG and first decoded recording frame as separate `--image` attachments. The expected marker stays in the parent oracle; it is not supplied in either model prompt. Exact reads must match before the media case passes. Preparation is refreshed after media inspection to avoid an expired submission token, and the workflow still submits only once.

`tools/macos_model_media.py` validates bounded PNG bytes, dimensions and receipt hashes before copying immutable bytes into an ephemeral read-only CLI invocation with external tools disabled. Receipts record the actual attachment hash, model/effort/configuration, request identifier, observable answer and usage. Failed transport remains delivery-unknown. A completed CLI turn establishes attachment transport; the independent random-marker check separately establishes readable image consumption. Dollar cost is unknown. Frame provenance binds the source MP4, decoded frame index and presentation timestamp; a single frame does not prove video continuity, transition timing or native video comprehension.

The first raw-frame run passed both reads. A subsequent run passed the screenshot but returned unreadable for the frame; [that failure is retained](../../evals/macos-driver/results/phase10-native-model-media-final/report.json). The current lane uses a 2× nearest-neighbor frame preview, whose bytes and affine pixel mapping are recorded separately from its source. The [resized-preview run](../../evals/macos-driver/results/phase10-native-model-media-resize/report.json) passes both image reads, independent MP4 decoding, native submission/reconciliation, telemetry, replay and cleanup. One passing run is scoped evidence, not a reliability estimate. This visual lane does not change or qualify Phase 9's text-only candidate cohorts.

`tools/macos_media_derivative.py` supplies a bounded crop/resize function for repository adapters. It verifies the parent's PNG bytes, dimensions and hash; refuses output overwrites and symlinks; caps output dimensions; and records parent/output hashes, crop, encoder version and both affine mappings in top-left image-pixel coordinates. These mappings are not desktop coordinate calibration or permission to inject input.

## Owned process replacement

`tools/qualify_macos_replacement.py` opens a unique fixture bundle, observes its Apply reference, terminates only that owned process, and relaunches the same bundle. The old reference must return `TARGET_LOST`; the replacement's counter, independent oracle and dispatch journal must show no mutation. Both process generations, requests and cleanup are retained. This covers an actual restart, separately from the native smoke's injected incorrect-generation sample. Additional replacement races remain outside this case.

Independent video checking requires locally installed `ffprobe` and `ffmpeg`. It decodes the whole video, requires a positive frame count and no audio, and checks duration between half the requested interval and the requested interval plus two seconds. These are smoke-test bounds, not a frame-timing or visual-content guarantee. Missing decoders produce a blocked result. For screenshot-only work, invoke `tools/phase10_integrated_smoke.py --recording-ms 0` directly; recording is then explicitly `not_run`.

Resource cases use half-second idle/CPU/memory/file/loopback phases. Memory allocation is 16 MiB and the temporary file is 1 MiB. The harness closes its own loopback server and checks worker cleanup and positive work counters. Wall time and child CPU measurements cover each whole harness subprocess tree; they do not measure observer overhead or prove disk/network metric accuracy.

The `storage-pressure` suite creates an owned, size-capped 128 MiB sparse HFS+ image with `hdiutil`, fills it until the mounted filesystem returns `ENOSPC`, then captures into that volume until a write fails (at most eight bounded PNG attempts, to consume any small filesystem-reserved free space). It passes only if the final request reports `CAPTURE_WRITE_FAILED`, removes any partial PNG, preserves valid receipts for earlier successful captures, publishes no receipt for the failed output, terminates the fixture, detaches the image and removes the backing file. The sparse-image size is bounded to 64–512 MiB; this tests one filesystem-capacity failure without filling the host volume. It does not qualify recording interruption/recovery, APFS quota behavior or other output operations. Apple documents the `hdiutil` disk-image workflow in its [APFS tools guide](https://developer.apple.com/library/archive/documentation/FileManagement/Conceptual/APFS_Guide/ToolsandAPIs/ToolsandAPIs.html); this fixture uses HFS+ for its small bounded test volume.

Reports bind source inputs before execution, check them again afterwards, and hash retained artifacts. Preserve the whole run directory for review; it includes synthetic draft text and local paths. Delete only an explicitly selected owned run directory when its evidence is no longer needed. No automatic retention pruning occurs.

The wrapper `skills/macos-driver/scripts/macos_driver.py` selects the newest executable debug/release build. To pin a reviewed build, set `MACOS_DRIVER_BINARY` to its absolute executable path. An invalid explicit path fails instead of falling back. Selection does not build or certify a binary's source provenance.

The runner keeps the release gate closed pending the unrun matrix in its report: actual permission/session transitions, display/input configurations, recording transitions/gap/recovery, temporal video interpretation, additional visual-lane reliability, storage-full behavior during recording, additional process-replacement races, real-app/Activity Monitor workflows, controlled observer-overhead benchmarks and additional OS/device configurations. The bounded sparse-image case covers one screenshot write failure only; selecting every current suite does not complete the matrix. These cases are now recorded as deferred in the [future test backlog](phase-10-deferred-tests.md), not as passing or waived. Phase 9's text-only candidate passed under the user-authorized GPT-6.1-Sol model-review substitution; this is not human review, and the original human-only gate remains unsupplied.

## Recorded implementation check

The [retained run](../../evals/macos-driver/results/phase10-774f4f2b9fbb453fa05b5e369812abde/report.json) passed the native workflow and all five resource modes. Five offline runner regressions passed separately. The earlier failed oracle-path attempt is retained and linked in the [aggregate qualification](phase-10-qualification.json); it is not erased from the record.

The bounded storage-pressure suite passed in [run 05](../../evals/macos-driver/results/phase10-storage-pressure-sparse-20260930-05/storage-pressure/evidence/report.json): the isolated image reached `ENOSPC`; two valid captures and byte-for-byte PNG evidence copies were retained, then the next write failed atomically with no partial output or false receipt. Source fingerprints and teardown checks passed. Setup attempts [01](../../evals/macos-driver/results/phase10-storage-pressure-sparse-20260930-01/storage-pressure/evidence/report.json), [02](../../evals/macos-driver/results/phase10-storage-pressure-sparse-20260930-02/storage-pressure/evidence/report.json) and [03](../../evals/macos-driver/results/phase10-storage-pressure-sparse-20260930-03/storage-pressure/evidence/report.json) remain retained with their failures/block status and cleanup evidence. The aggregate Phase 10 status remains partial.

## Fresh owned-suite requalification — 15 October 2026

After correcting the runner's Phase 9 gate description, all six selectable suites were run again on macOS 26.5.1 arm64. Offline, native joined workflow, browser/native matrix (11/11), five resource modes, process replacement and bounded storage pressure all passed. The run retained 62 hash-bound artifacts, confirmed source inputs were unchanged, and confirmed cleanup of the fixture apps and sparse image. The aggregate report is [phase10-ab71fecaff4446218ae1547fde1d7fb1/report.json](../../evals/macos-driver/results/phase10-ab71fecaff4446218ae1547fde1d7fb1/report.json). It remains `partial` with `release_ready: false`: it does not cover reserved TCC/session transitions, designated display/input configurations, recording gap/recovery/temporal behavior, Activity Monitor comparison, matched observer-overhead thresholds, or broad real-app/OS/device matrices.
