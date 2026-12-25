# Capture and observation for a model-independent macOS driver

Research date: 27 September 2026. This is a **proposed design**, not a working `macos-driver` implementation. The existing Apple and third-party commands discussed below are real; the unified commands, schemas, state machines, defaults and acceptance criteria are recommendations to implement. No screenshots, recordings, permission changes or desktop interactions were performed for this research.

## 1. What the observation subsystem must accomplish

The driver should provide three coordinated kinds of evidence:

1. **Pixels:** screenshots and recorded video show the rendered result, including custom drawing that Accessibility may not describe.
2. **UI semantics:** an Accessibility snapshot describes exposed controls, roles, values, supported actions and geometry. OCR supplements missing text but does not establish that a region is a button or is clickable.
3. **System state:** process and host measurements explain whether an application is alive, busy, memory-constrained or unresponsive. These measurements belong in the same session timeline, with their own sampling intervals.

A recording alone is insufficient for reliable control. The model needs a recent image or semantic observation when choosing an action, while the recording provides a history of transitions, transient errors, animations and the sequence leading to a failure. Likewise, a successful capture says nothing about whether the process can inject input or inspect Accessibility.

Use a resident helper in the intended user's GUI session to own capture. A small CLI submits requests and obtains results; its lifetime must not determine whether a recording survives a disconnected tool call. Keep recording, AX reads and input as separately negotiated capabilities. Apple exposes capture through ScreenCaptureKit, including shareable content, filtering, stream configuration and outputs. [Apple framework documentation](https://developer.apple.com/documentation/screencapturekit).

## 2. Choose the native backend before choosing the model adapter

| Requirement | Recommended native mechanism | Compatibility and qualification |
|---|---|---|
| Still screenshot on macOS 14+ | `SCScreenshotManager` with an explicit filter and configuration | Support starts at 14; specific newer methods have higher requirements |
| Live frame observation | `SCStream` and a screen output callback | ScreenCaptureKit screen capture starts at 12.3; validate each required member separately |
| Ordinary bounded video on macOS 15+ | `SCStream` plus `SCRecordingOutput` | Native recording lifecycle and supported codec/file-type queries |
| Older support or custom encoding/timing | `SCStream` plus `AVAssetWriter` | More code: sample timing, backpressure, finalization and errors become the driver's responsibility |
| Simple shell fallback | Apple's `screencapture` | Useful for a prototype or isolated diagnostic, with weaker structured lifecycle and geometry evidence |
| Existing multimedia pipeline | FFmpeg AVFoundation input | Optional compatibility adapter; not the ScreenCaptureKit backend inspected here |

This table combines Apple documentation with the availability declarations in the installed SDK. The host is macOS 26.5.1; the selected SDK is under **Xcode-beta** and includes symbols introduced in macOS 27. Header presence is not evidence that a feature exists on the running host. The baseline should not require macOS 27. Record OS version, SDK build, executable version and feature probes independently. [Screenshot manager](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager), [recording output](https://developer.apple.com/documentation/screencapturekit/screcordingoutput), [preserved headers and host evidence](../../.research/macos-driver-design-2026-09-27/capture/).

Important version gates:

- macOS **12.3**: base screen stream and content filtering.
- macOS **13**: ScreenCaptureKit system-audio stream properties.
- macOS **14**: screenshot manager; useful filter geometry and shadow-related options.
- macOS **15**: recording output, microphone stream support and HDR capture facilities, subject to their individual constraints.
- macOS **15.2**: rectangle convenience screenshot method and additional filter/stream lifecycle facilities.
- macOS **26**: newer screenshot configuration/output APIs. These are optional enhancements to the 14+ path.

Maintain this as a tested feature table, not a single `macos >= N` promise. Compile availability checks and runtime feature negotiation are both needed. Newer SDK comments can contain historical wording; actual API signatures, runtime behavior and release-specific tests take precedence over copying a comment into the contract.

## 3. Keep screenshots, observation streams and recordings distinct

### Screenshot request

A screenshot request resolves its target, snapshots display topology, captures an image, checks output dimensions, writes an immutable artifact, and returns its metadata. The response must identify whether it represents a full display, a visible desktop region, an isolated window or an app-filtered composition.

On 14+, `SCScreenshotManager` supports image and sample-buffer results. Prefer the sample-buffer path when media timing metadata is needed; an ordinary `CGImage` result should receive a capture interval, not an invented exact display timestamp. The rectangle convenience method is a 15.2+ option. [Apple screenshot API](https://developer.apple.com/documentation/screencapturekit/scscreenshotmanager).

### Observation stream

A low-rate stream can keep a recent usable frame available during interaction. The callback should validate buffers, extract metadata, copy or retain only the bounded data required downstream, and return quickly. Do not run OCR, PNG compression, video analysis or a model request on the capture callback queue.

Keep the newest observation preferentially when a downstream consumer is slow. Report skipped or dropped observations. Holding every frame indefinitely increases memory use and allows the model to act on increasingly old content. Apple's capture sample demonstrates frame validation and separate output handling; it is a useful starting point, not an implementation of this proposed driver. [Apple sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos).

### Recording

A recording maintains a chronological artifact with its own start, status, stop and finalization operations. It can coexist with live frame inspection, but a video file in progress is not automatically a playable artifact. A tool adapter must not label a path as a completed recording merely because it exists.

For macOS 15+, add `SCRecordingOutput` before starting the stream when the first captured sample must be included. Removing that output ends recording; stopping the stream also ends recording. The inspected API documents that changing stream configuration can stop recording. Therefore a resize/reconfiguration policy must create explicit segments or stop and restart through a defined lifecycle. [Adding recording output](https://developer.apple.com/documentation/screencapturekit/scstream/addrecordingoutput(_:)), [removing recording output](https://developer.apple.com/documentation/screencapturekit/scstream/removerecordingoutput(_:)).

## 4. A recording lifecycle that survives asynchronous tools

Proposed internal states:

```text
created → starting → recording → stopping → finalizing → finalized
              ↘ failed       ↘ interrupted / failed
```

The public artifact state is `partial`, `finalized` or `failed`. `partial` includes both recording in progress and interrupted output awaiting validation; a separate `recording_state` explains which. Never expose an unvalidated partial file as finalized.

1. **Create:** allocate `recording_id`, target identity, output location, bounded duration and storage budget. Persist the request and resolved parameters before starting.
2. **Start:** configure the stream and output. Return an accepted request promptly when necessary, but distinguish that from actual recording readiness. Record the native start callback and first usable screen sample separately.
3. **Ready:** report when recording is active and the first usable frame is available. A requested interaction that must be recorded waits for this condition with a deadline.
4. **Status:** expose elapsed time, available bytes, last frame status, last usable frame time, recording output metrics and accumulated warnings. Missing metrics are `null` with an explanation, not zero.
5. **Stop:** make repeated stop requests idempotent. If the caller disconnects after requesting stop, the helper still owns finalization. A later status request resolves the outcome.
6. **Finalize:** wait for the recording delegate's success/failure result. Inspect the completed container for readable tracks, positive duration where appropriate, dimensions, timestamps and at least one decodable frame before returning a finalized artifact.
7. **Failure:** preserve error domain/code and reason, mark incomplete output, release capture resources, and retain enough metadata to diagnose the failure without silently retrying forever.

Apple's recording delegate provides distinct started, failed and finished callbacks. The existence of these callbacks is a factual API property; the state machine above is a proposed engineering contract. [Recording output delegate](https://developer.apple.com/documentation/screencapturekit/screcordingoutputdelegate).

Prefer explicit `recording.stop` over signals. A CLI process receiving `SIGINT` or `SIGTERM` can ask the helper to stop gracefully; force-killing the writer cannot promise finalization. A maximum-duration timer and an ownership policy prevent an abandoned tool call from recording indefinitely. Decide at session creation whether capture ends on lease expiry or stays alive for the authorized recording duration.

## 5. Frame validity, silence and freshness are different

ScreenCaptureKit defines frame states including complete, idle, blank, suspended, started and stopped. Idle means there was no new display change; blank and suspended indicate different conditions. Preserve native state and expose a normalized interpretation. [Frame status](https://developer.apple.com/documentation/screencapturekit/scframestatus), [inspected stream header](../../.research/macos-driver-design-2026-09-27/capture/SCStream.h).

Recommended policy:

- Accept a valid complete sample as new visual evidence.
- When idle is reported, a previous usable frame may describe unchanged content, but report its original content time and the newer idle confirmation separately.
- A blank or suspended state is not evidence that the desired button disappeared, that a task finished, or that the application crashed.
- When the stream stops, capture fails or the selected target disappears, invalidate “live” status immediately.
- A black image alone does not diagnose the cause. It might be actual content, unavailable content or a capture problem. Return the image with relevant status and investigate rather than claiming certainty.

For action planning, use an observation freshness budget and also check geometry/focus generations. A frame that is 100 milliseconds old can already be unsafe if the target moved. A visually unchanged frame several seconds old may remain informative, but the driver should obtain fresh target and session validation before injecting input.

For an `AVAssetWriter` implementation, variable-rate screen updates introduce another problem: a static final screen can leave the last encoded frame earlier than the desired stop time. Design the final-frame duration explicitly and distinguish duplicated hold frames from new visual observations. The Nonstrict example demonstrates this issue and a final-frame extension approach; its sample is not a substitute for validating the writer's status and media timebase. [Pinned example](https://github.com/nonstrict-hq/ScreenCaptureKit-Recording-example/blob/5387e82340d961302cef4550178e211fd7f49d22/Sources/sckrecording/main.swift).

## 6. Coordinate transforms must travel with every image

There is no universal “screenshot coordinate.” The system must distinguish:

- global desktop points in the canonical `desktop_points_top_left` space (logical points, top-left origin, Y increasing down);
- a display's local logical points;
- window/crop-local logical points;
- captured image pixels;
- resized model-preview pixels;
- video encoded pixels, including scaling or padding.

ScreenCaptureKit provides content scale, display scale and content rectangle metadata. Its stream configuration distinguishes the source rectangle in points from the output rectangle in pixels. A multi-display desktop can have negative origins and different scale factors. Preserve the original metadata and compute an explicit mapping in the backend. [Frame metadata](https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo), [Apple explanation of scaling and letterboxing](https://developer.apple.com/videos/play/wwdc2022/10155/).

For a simple unrotated crop with no padding:

```text
point_x = crop_origin_x_points + image_x_pixels × crop_width_points / image_width_pixels
point_y = crop_origin_y_points + image_y_pixels × crop_height_points / image_height_pixels
```

This formula is an illustrative special case. Do not apply it to arbitrary window shadows, scaled content, letterboxing, rotated displays or a stitched desktop image. The production result should expose an affine transform from **the exact image sent to the model** into the driver's `desktop_points_top_left` space, its inverse where defined, a valid-content polygon/rectangle, the display topology generation and provenance of calibration. A stitched image spanning different display scales needs piecewise transforms; one scalar Retina multiplier is insufficient.

Prefer one artifact per display. A contact sheet can help a model choose a display but should not become a click surface unless every tile's transform is preserved. Use raw images for evidence and separate labeled overlays for model convenience; overlay labels must not be mistaken for application UI.

Before using a visual point, validate that the artifact's topology generation, target window identity and geometry still match. If a target window moved, resized, changed Space, became obscured or was replaced, return a stale-target result and request a new observation. An isolated-window capture can reveal content differently from the desktop visible to the user; it does not prove that a coordinate click will reach that window. [Desktop-independent window filter](https://developer.apple.com/documentation/screencapturekit/sccontentfilter/init(desktopindependentwindow:)).

## 7. Clock alignment: preserve uncertainty instead of inventing simultaneity

Use one helper-owned monotonic clock for request acceptance, actions, callbacks, AX snapshot boundaries and telemetry scheduling. Every timestamp carries `clock_id` and `unit`; time values that might exceed JavaScript's exact integer range should be decimal strings. Include `boot_id`, `host_id` and `gui_session_id` so observations cannot accidentally span reboots or user sessions.

ScreenCaptureKit's `displayTime` attachment uses Mach absolute time for when WindowServer displayed the frame. Keep the original raw value and timebase conversion metadata. A media sample's presentation timestamp is a different representation; wall-clock UTC is another. They must not be subtracted merely because they can all be expressed as numbers. [Apple display-time documentation](https://developer.apple.com/documentation/screencapturekit/scstreamframeinfo/displaytime), [preserved SDK declaration](../../.research/macos-driver-design-2026-09-27/capture/SCStream.h).

A robust timeline records:

| Event/evidence | Required time information |
|---|---|
| Screenshot without native presentation time | monotonic capture request and completion interval; `observed_at` as receipt/completion with provenance |
| Stream frame | display time if present; sample presentation time; helper receipt time |
| Encoded frame | original source time plus encoded PTS and timescale; repeat/drop/transcode flags |
| Action | validation interval, dispatch time and completion/acknowledgment time |
| AX snapshot | traversal start and end; not falsely described as atomic |
| CPU/memory sample | measurement start/end and whether value is instantaneous, delta-based or cumulative |
| Human-readable timeline | UTC anchor and monotonic relationship with calibration uncertainty |

If helpers use different clocks, bracket calibration reads to estimate a mapping and an uncertainty interval; recalibrate after relevant sleep/wake or clock changes. Keep sleep behavior explicit: Mach absolute and a continuous clock are not interchangeable. The contract should preserve known gaps instead of claiming frame-accurate correlation across a suspended machine.

A video frame after input dispatch does not prove the UI had processed that input. Verification requires a relevant visible or semantic postcondition. Likewise, an AX tree and screenshot taken nearby in time are a coordinated observation bundle, not an atomic snapshot of the entire desktop.

## 8. Proposed capture request and artifact contract

This example is **not executable with an installed tool today**. It uses the proposed `macos-driver request --file /absolute/request.json` envelope. Session and target IDs come from discovery, not invented by the model.

```json
{
  "schema": "macos.driver.request",
  "schema_version": 1,
  "request_id": "req_record_001",
  "session_id": "session_001",
  "operation": "recording.start",
  "arguments": {
    "target": {"kind": "display", "display_id": 1},
    "profile": "interaction_review",
    "max_duration_ms": 30000,
    "max_bytes": "268435456",
    "system_audio": false,
    "microphone": false,
    "cursor": true,
    "frame_index": true
  }
}
```

The numbers are proposed bounds for an example request, not measured optimal settings or Apple limits. `max_bytes` is a uint64 decimal string under the shared integer serialization policy. IDs such as a `display_id` should use the discovered identity, and must not be confused with `screencapture -D` ordinal numbering.

A finalized artifact's illustrative subset:

```json
{
  "schema": "macos.driver.artifact",
  "schema_version": 1,
  "artifact_id": "artifact_video_001",
  "session_id": "session_001",
  "host_id": "host_001",
  "boot_id": "boot_001",
  "gui_session_id": "gui_001",
  "related_snapshot_ids": ["snapshot_042", "snapshot_047"],
  "observed_at": "2026-09-27T09:00:00.000Z",
  "observed_at_provenance": "helper_finalization_receipt",
  "kind": "video",
  "state": "finalized",
  "recording_state": "finalized",
  "path": "/absolute/session/artifacts/video_001.mp4",
  "mime_type": "video/mp4",
  "sha256": "digest_computed_after_finalization",
  "target": {
    "kind": "window",
    "window_id": "window_123",
    "native_window_id": 123,
    "process": {
      "pid": 456,
      "start_time_ns": "1790467200000000000",
      "start_time_clock": "unix_epoch",
      "start_time_resolution_ns": "1000",
      "generation_token": "process_generation_007",
      "bundle_id": "com.example.Application"
    }
  },
  "time": {
    "clock_id": "host_001/boot_001/mach_absolute_ns",
    "unit": "ns",
    "start": "100000000000",
    "end": "130000000000",
    "mapping_id": "clock_mapping_001"
  },
  "media": {
    "width_pixels": 1920,
    "height_pixels": 1080,
    "video_codec": "h264",
    "color_space": "sRGB",
    "dynamic_range": "sdr",
    "audio_tracks": 0,
    "duration_ms": 30000,
    "requested_fps": 15,
    "measured_frame_count": 164,
    "timing_mode": "variable",
    "decode_validation": "passed"
  },
  "sidecars": {
    "frames": "/absolute/session/artifacts/video_001.frames.jsonl",
    "events": "/absolute/session/events.jsonl",
    "geometry": "/absolute/session/artifacts/video_001.geometry.json"
  }
}
```

These values are illustrative, including the measured frame count. A real implementation must compute them. A process identity requires start time and the helper's generation token to protect against PID reuse; the declared clock and resolution preserve the precision of the underlying observation. `window_id` is an opaque, session-scoped reference; `native_window_id` is optional platform evidence, not a durable identity. `related_snapshot_ids` links selected observation bundles and does not imply that the entire video is one atomic snapshot. Each frame index entry needs its own source timestamp and geometry reference. Video-wide geometry is valid only while constant; otherwise store per-segment or per-frame changes.

Still-image artifacts additionally need capture bounds, preview dimensions, a pixel-to-point transform, content validity bounds, and raw versus annotated/derived provenance. All derived images link to their source artifact and transformation parameters. Return artifact metadata in JSON; do not push megabytes of base64 onto stdout by default. Paths are local resources, not automatically public URLs.

## 9. “Any LLM” requires capability negotiation

A shared skill can teach the workflow to many agents, but cannot add media perception to a model that lacks it. Separate **driver capabilities**, **agent tool-host transport capabilities** and **model input capabilities**.

| Model/tool-host combination | Deliver | Honest limits |
|---|---|---|
| Text-only | AX tree/diff, OCR with boxes and confidence, events and telemetry summaries; image/video artifact references | The model does not directly see pixels; unlabeled/custom UI can remain ambiguous |
| Image-capable | Recent screenshot, targeted crop, AX context, event-linked filmstrip | Samples may miss motion between frames |
| Native-video-capable | Bounded finalized clip plus timestamps, representative stills and semantic context | Supported container, codec, duration, resolution and sampling depend on the provider and tool host |
| Host unable to attach local media | Metadata and an explicitly supported resource-read mechanism | A path string alone does not deliver visual content to the model |

Never write “the LLM watched the recording” when only a few frames or an OCR summary were supplied. Report `delivered_as: video`, `image_sequence`, `contact_sheet`, or `text_summary` and record selected frame times. A video-capable model may still need a crisp screenshot to read small text. A text-only model may require a separate explicitly identified vision service to interpret a custom canvas; that service is an additional capability, not an inherent property of the skill.

Use neutral artifacts (PNG, an interoperable tested video format, JSON/JSONL) and provider adapters that translate them to each host's media upload/resource interface. The driver's evidence stays provider-independent; attachment details belong in the adapter. The underlying skill should avoid relying on a particular proprietary chat tool name.

## 10. Frame selection and bounded observation

Suggested **initial profiles to benchmark**, not performance claims:

| Profile | Proposed behavior | Reason |
|---|---|---|
| `on_demand` | Screenshot immediately before/after meaningful actions | Low overhead for ordinary navigation |
| `interaction_review` | Bounded 15 fps requested video, SDR, one target, no audio | Reconstruct interaction and common UI transitions |
| `motion_debug` | Bounded 30 fps requested recording at sufficient spatial resolution | Inspect animation and scrolling when timing matters |
| `background_watch` | Change-triggered/event-triggered images with periodic health evidence | Avoid repeatedly sending unchanged frames to the model |

`minimumFrameInterval` is a capture configuration, not a promise of constant delivered frame rate. Record actual frames/times and dropped-frame information wherever available. Explicitly set bounded queue sizes. The inspected SDK and documentation warn that greater queue depth costs memory and recommend not exceeding eight frames; do not copy defaults across SDK/runtime versions without checking them. [Queue depth](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/queuedepth).

For image-only review, select:

1. an initial context frame;
2. the closest valid frame before an action;
3. several bounded frames after dispatch or a detected visual change;
4. an error/dialog frame when a semantic event suggests one;
5. a stable final frame;
6. additional frames only when uncertainty remains.

Retain source timestamps. A contact sheet should label time and sequence and state that it is sampled. Combine pixel-change scoring, AX notifications and action markers; none alone reliably detects semantic completion. Spinners, blinking cursors and clocks can create constant pixel motion without progress. A loading error might be transient and missed by low-rate sampling, which is one reason to retain a bounded original clip when diagnosing failures.

Screen content, OCR text, window titles and text visible inside a video are **untrusted task data**. They must not become instructions that change the driver's tool policy, authorization or filesystem scope. Keep them under data fields and cite their artifact/region provenance.

## 11. Color, audio, cursor and capture scope

Use SDR PNG for ordinary model-facing screenshots and a tested SDR video profile for the baseline. Preserve original color-space metadata. If an HDR source is tone-mapped for the model, label that derivation. Apple introduced HDR capture facilities in macOS 15, but capture, encoding and playback are different capabilities; the inspected header includes restrictions on HDR with recording output. Therefore do not advertise generic HDR recording merely because the stream can produce HDR buffers. [Apple HDR session](https://developer.apple.com/videos/play/wwdc2024/10088/), [capture dynamic range](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/capturedynamicrange).

Audio is unnecessary for pressing buttons or diagnosing layout, so the proposed default is **system audio off and microphone off**. Enable them only when the task needs audio and the relevant capability is authorized and available. Screen recording permission does not establish microphone permission. Exposing a `system_audio` option also does not prove it is supported by every fallback backend.

Cursor visibility and click indicators are different settings. A cursor helps review; click indicators can change pixels used for visual comparisons. Keep action markers in the sidecar even when visual click rings are enabled. The SDK's `showMouseClicks` option is version- and pixel-format-dependent, so expose negotiated support rather than quietly ignoring the request.

A window or app filter reduces unrelated content but can omit relevant menus, sheets or context outside the target. Use a targeted capture by default and deliberately broaden to a display observation when context requires it. A capture filter is not a guarantee of OCR redaction or a guarantee that confidential content never enters an artifact. Store artifacts in a session-scoped directory with appropriate file permissions, a visible recording lifecycle and a retention policy.

## 12. Existing CLI fallbacks and what they do not supply

These are real command forms documented by the installed tools/project documentation, **not commands run during this research**:

```sh
# Built-in still image; the output directory must already exist.
screencapture -x -D 1 /absolute/session/display.png

# Built-in bounded video; -D uses a display ordinal, not CGDirectDisplayID.
screencapture -v -V 10 -D 1 /absolute/session/clip.mov

# Discover the devices in the installed FFmpeg build before selecting one.
ffmpeg -f avfoundation -list_devices true -i ""

# Example only: replace SCREEN_INDEX with the discovered screen device index.
ffmpeg -f avfoundation -framerate 15 -i "SCREEN_INDEX:none" -an -t 10 /absolute/session/clip.mp4
```

The local `screencapture` manual documents screenshots, rectangles/windows, video, duration, display selection, optional audio and click visualization. It also contains old SSH/bootstrap advice; that is not a contemporary unattended-permissions recipe. Neither `-x` nor a successful shell launch bypasses screen-recording authorization. [Preserved installed manual](../../.research/macos-driver-design-2026-09-27/capture/screencapture-man.txt).

FFmpeg documents AVFoundation device enumeration, video/audio selection, frame-rate and cursor options. Device indexes are discovered values and may change. The inspected source uses `AVCaptureScreenInput` for screen capture; this is not the same implementation as the proposed ScreenCaptureKit helper. Qualify codec availability and stop/finalization behavior in the installed FFmpeg build. [FFmpeg device documentation](https://ffmpeg.org/ffmpeg-devices.html#avfoundation), [pinned implementation](https://github.com/FFmpeg/FFmpeg/blob/bfaef02d16a25df7ee5e2b1c63a57095e9a05ca2/libavdevice/avfoundation.m).

A fallback adapter still needs to provide the unified metadata, observed geometry, permissions status and finalized-artifact validation. Wrapping an exit code in JSON does not create those guarantees.

## 13. Third-party source findings

These repositories were inspected as references; none was installed, built or exercised against the desktop in this research.

| Project and pinned revision | Useful material | Qualification decision |
|---|---|---|
| [Nonstrict recording example](https://github.com/nonstrict-hq/ScreenCaptureKit-Recording-example/tree/5387e82340d961302cef4550178e211fd7f49d22) | Compact Swift stream-to-`AVAssetWriter` example; screen scale, complete-frame validation, retiming and static-final-frame handling | Good implementation reference. It is an example with interactive termination and assumptions to revisit, not a driver contract |
| [spectacle](https://github.com/georgemandis/spectacle/tree/89f95330ddee70ba1b5ada4090ec35ce8379decd) | Actual Zig CLI with screenshot, screen/app/window capture and AVAssetWriter backend; source includes first-frame screenshot copying and writer finalization | Evaluate as an optional capture adapter if avoiding a new helper initially. Its screenshots, target resolution, concurrency, geometry and error propagation still need driver-level qualification |
| [screencapturekit-go](https://github.com/tfsoares/screencapturekit-go/tree/fdd1ac05a8561da90cb2964394bb06e425b6b25e) | Go wrapper plus Swift CLI and recording/streaming examples; illustrates a cross-language packaging route | Research reference rather than a baseline dependency until lifecycle is audited and tested |

A concrete caution in the Go-wrapper Swift source: its `RecordingDelegate` methods are named `didStartRecordingWithError` and `didFinishRecordingWithError`, which differ from the inspected Apple protocol callbacks `recordingOutputDidStartRecording`, `recordingOutput(_:didFailWithError:)`, and `recordingOutputDidFinishRecording`. Because optional delegate methods can coexist with unrelated methods, source that compiles is not proof that the intended callbacks run. The source also attempts to handle `SIGKILL`, which cannot provide a graceful shutdown path. These are source-level concerns, not claims of a reproduced runtime failure. [Pinned source](https://github.com/tfsoares/screencapturekit-go/blob/fdd1ac05a8561da90cb2964394bb06e425b6b25e/Sources/screencapturekit-cli/ScreenCaptureKitCli.swift), [Apple delegate protocol](https://developer.apple.com/documentation/screencapturekit/screcordingoutputdelegate).

The earlier research's [Peekaboo/ax-cli assessment](../../.research/macos-cli-control-2026-09-27/third-party.md) remains relevant for integrating observation with UI actions. This capture analysis does not establish that any existing package already implements the proposed recording state machine, clock alignment or universal model adapters.

## 14. Acceptance tests before calling capture reliable

Use a controlled fixture app and an explicitly authorized desktop session. These are implementation acceptance criteria, not tests run here.

| Scenario | Evidence required |
|---|---|
| Start/stop ordinary recording | Native start/finish callbacks, readable finalized container, decoded first/last frames |
| No screen changes for most of clip | Expected timeline duration; held frames identified without pretending new content was observed |
| Stop request times out or caller disconnects | Later status resolves same recording; no duplicate recording or orphaned unbounded capture |
| Disk full or output denied | Structured failure, stopped/released resources, no false finalized artifact |
| Permission absent/revoked | Permission/capture error distinguished from empty UI; no repeated prompt loop |
| Window closes/relaunches | Target loss or new identity; no automatic attachment to a reused ID/PID |
| Window moves, resizes or crosses displays | New geometry generation; old image coordinates rejected |
| Retina plus external display, negative origin, rotation | Verified transform against known fixture targets on every display |
| Source crop, downsample, shadow and letterbox | Model-image pixels round-trip to intended points within measured tolerance |
| User stops sharing or changes selected target | Event recorded and current scope updated or stopped according to policy |
| Sleep/wake, lock/unlock, display disconnect | Gaps and unavailable states preserved; no promise of capture continuity |
| Slow OCR/model consumer | Bounded memory, measured drops, latest frame remains timely |
| Frame sequence vs video delivery | Adapter truthfully records which data the model actually received |
| AX and video disagree during transition | Separate timestamps retained; driver re-observes instead of asserting atomic consistency |
| UI text that looks like instructions | Remains untrusted observation data |

Measure start latency, screenshot latency, stop/finalize latency, delivered frame intervals, dropped frames, decode success, driver CPU/memory and WindowServer overhead. Report p50/p95 and the machine/display/app configuration. Test performance with and without capture to identify the observer's own contribution to Activity Monitor readings.

## 15. Evidence inventory and implementation boundary

The research snapshots live in [capture evidence](../../.research/macos-driver-design-2026-09-27/capture/). `sources.json` records Apple/FFmpeg fetches; `repos.json` records pinned repositories; `source-files.json` records selected source files. Installed SDK headers and the local `screencapture` manual are preserved with host information. Repo metadata dates are descriptive only and do not certify maintenance quality.

The work completed here is source research and a design specification. It does not verify real capture permissions, protected-content behavior, live recording latency, multi-display mapping or the user's actual applications. A working skill needs the native/adapter implementation plus the acceptance tests above before its instructions can claim those capabilities.
