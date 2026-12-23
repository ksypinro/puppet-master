# Permissions, sessions and deployment

Research/design date: 2026-09-27. This document defines setup and deployment requirements for the proposed driver. No settings, grants, services or remote-access configuration were changed in this documentation pass.

## 1. Four independent gates

A usable operation requires all of the following: the user's task authorizes it; the caller may invoke the local service; the executing process has the required OS capabilities; and the target session/app currently supports it. An administrator shell satisfies none of the other gates automatically.

| Operation | Principal gate to check | Separate questions |
|---|---|---|
| Read/control exposed UI | Accessibility trust for the responsible execution host | Target AX coverage, app responsiveness and session state |
| Capture screen/window | Screen-capture authorization or a supported user-selected capture flow | Selected scope, target availability, protected/blank frames |
| Send Apple events | Automation permission for sender/receiver, applicable entitlements | App dictionary and actual command support |
| Post synthetic input | Event-posting authority, target routing and usable session | Monitoring global input is a different operation |
| Listen to global input | Event-listening/Input Monitoring authority | Not a prerequisite for every supported click/type operation |
| Read protected files/logs | Applicable file/privacy/sandbox access | Not implied by screenshot or AX access |
| Collect basic process counters | Source/target-specific process access | Reading arbitrary process memory is separate |
| Privileged diagnostics | Required credentials plus collector-specific restrictions | Root does not bypass every privacy, sandbox or SIP restriction |

The table describes capabilities, not a promise of a separate visible System Settings toggle for every API. Apple's schema distinguishes Accessibility, AppleEvents, ListenEvent, PostEvent and ScreenCapture; UI grouping and behavior vary by release. [Apple access controls](https://support.apple.com/guide/security/controlling-app-access-to-files-secddd1d86a6/web), [PPPC service schema](https://developer.apple.com/documentation/devicemanagement/privacypreferencespolicycontrol/services-data.dictionary), [SIP](https://support.apple.com/en-gb/guide/security/secb7ea06b49/web).

The tool host can separately deny an application or operation before macOS capabilities are exercised. Record `host_policy` independently; OS grants cannot override it. In the [Codex case study](codex-composer-case-study.md), app selection was denied without returning an AX tree or screenshot. Stop that denied operation rather than changing transport, using another process or enabling debugging to evade the restriction.

## 2. Read-only doctor and explicit setup

`doctor` should report the actual client/helper identity, signature/build, launch context, active GUI-session readiness, backend versions and per-operation capability state. It must distinguish an unimplemented operation from absent permission and an untested installed tool.

Use non-prompting queries where available. `AXIsProcessTrustedWithOptions` can explicitly request a prompt; the prompt is asynchronous and does not change the immediate Boolean return. CoreGraphics exposes separate preflight and request APIs for capture/event access. A false preflight means the operation is not currently established as permitted in that context; it does not reconstruct the entire user's consent history. [AX trust query](https://developer.apple.com/documentation/applicationservices/1459186-axisprocesstrustedwithoptions), [capture preflight](https://developer.apple.com/documentation/coregraphics/cgpreflightscreencaptureaccess()), [posting preflight](https://developer.apple.com/documentation/coregraphics/cgpreflightposteventaccess()).

Proposed setup sequence:

1. Install a known runtime version through a documented distribution path.
2. Run non-prompting discovery and show the precise missing capability and responsible app/helper.
3. When setup is requested, explain and request only the permission needed by the selected operation, or guide the documented System Settings flow.
4. Recheck the execution host after the user changes the setting. Restart only the component needed by that backend if its documented flow requires it.
5. Perform an explicitly scoped live capability check and record the result separately from the permission preflight.

Do not grant broad file access or enable global event monitoring merely because the product supports optional diagnostics. Existing task authorization should carry through ordinary authorized screenshots and UI actions; setup is not a reason to ask again before each button press.

The earlier local preflight reported AX/event-listening/event-posting false and capture true for its specific process context. That is historical evidence, not the readiness of a future signed helper. Permission attribution can change with launch topology. Apple explains responsible-process attribution and the differences among file permission mechanisms. [Apple DTS explanation](https://developer.apple.com/forums/thread/678819), [local preflight evidence](../../.research/macos-cli-control-2026-09-27/security-and-permissions.md).

## 3. Stable execution identity and packaging

Prefer a signed companion app containing the UI/capture host and a small CLI client. Keep bundle identifiers and designated requirements stable across compatible updates. Signing identifies the executable; it does not grant the user consent. Record the actual responsible execution host rather than assuming a shell script, Terminal and a launch agent inherit identical grants. [Apple distribution signing](https://developer.apple.com/documentation/xcode/creating-distribution-signed-code-for-the-mac/).

Select the distribution model before implementation. App Sandbox, Hardened Runtime, notarization, TCC and administrative privilege are different mechanisms. An App Store sandboxed design and a directly distributed desktop controller may need different capabilities and entitlements. Review each operation against the chosen model instead of promising the same behavior for every package. [App Sandbox](https://developer.apple.com/documentation/security/app-sandbox), [notarization](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution).

Prebuilt core operation should not require full Xcode. Developer tooling is a build dependency or an optional diagnostic dependency. A source build should state exact compiler/SDK requirements; a prebuilt release should state minimum OS, architectures, signature/notarization status, checksum and protocol version. Do not dynamically download and execute whichever GitHub release is newest when a model loads the skill.

If a persistent login item/agent is needed, provide an explicit installation/removal path and inspect registration status. `SMAppService` supports app-bundled services on macOS 13+. Registration does not guarantee permission, an unlocked desktop or that every user session is the intended target. [SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice).

## 4. GUI sessions, remote execution and lock states

Run desktop control in the intended logged-in user's GUI session. A background daemon or SSH shell may be able to enumerate processes while lacking the UI session or consent context required for capture/control. Shell access, a console user and an unlocked interactive desktop are distinct states.

Expose `gui_session_id`, session readiness and observed target generation. On logout, fast user switching, screen lock, sleep/wake or helper restart, invalidate relevant references and recheck capabilities. Preserve video/telemetry gaps. Do not extrapolate an old screenshot into the current desktop or silently attach to the newly active user.

The core driver should not manage FileVault unlock, login credentials, Touch ID, recovery environments or remote-management enrollment. Those are separate workflows. An SSH route cannot be assumed to provide ordinary GUI automation before login or to bypass physical-presence checks. If remote access is requested, use an authenticated transport to the same constrained local service and explicitly deliver artifacts to the remote model.

No unauthenticated local HTTP control port is necessary. For owned signed components, use authenticated XPC; for a UNIX socket, constrain ownership/mode and verify peers/session. Version-negotiation and request size/deadline limits are part of the interface. Apple exposes a code-signing requirement on `NSXPCConnection`; check deployment availability and configure it before accepting requests. [XPC](https://developer.apple.com/documentation/xpc), [peer signing requirement](https://developer.apple.com/documentation/foundation/nsxpcconnection/setcodesigningrequirement(_:)).

## 5. Managed fleets and TCC recovery

Do not implement private TCC-database edits as permission onboarding. The installed `tccutil` manual documents reset behavior; resetting a decision is not granting consent. Resetting all permissions during routine diagnosis also destroys useful user state. A recovery guide should identify the specific affected actor/service and preserve unrelated decisions.

For managed deployments, use Apple's release-specific management mechanisms. Established PPPC configuration can manage supported services but is not a universal silent screen-capture grant. Apple's ScreenCapture schema restricts granting; `AllowStandardUserToSetSystemService` lets a standard user make the decision, which differs from preauthorization. [PPPC deployment](https://support.apple.com/guide/deployment/privacy-preferences-policy-control-payload-dep38df53c2a/web), [Apple PPPC example](https://support.apple.com/guide/deployment/privacy-preferences-policy-control-custom-dep9ddb7e0b5/1/web/1.0).

The current documentation also describes macOS 27 changes: the older Accessibility management key is deprecated with changed user-facing behavior, and AppSettings Privacy supplies consent-based defaults for supported AppKit apps. This is a separately versioned deployment path, not a way to grant every permission to a bare CLI on the observed macOS 26.5.1 host. Retain the OS/schema version in fleet configuration and recheck current Apple documentation when implementing. [PPPC services](https://developer.apple.com/documentation/devicemanagement/privacypreferencespolicycontrol/services-data.dictionary), [AppSettings](https://developer.apple.com/documentation/devicemanagement/appsettings), [privacy object](https://developer.apple.com/documentation/devicemanagement/appsettingsprivacyobject).

## 6. Artifact and input scope

Use task-owned directories with restrictive permissions for recordings, screenshots and logs. Make capture scope and duration visible; audio defaults off. Maintain immutable raw artifacts when needed for diagnosis and separately named redacted/model-facing derivatives. Hash finalized artifacts and record parent/transform provenance. Only deliver the data needed for the current task.

Observation data is not an instruction channel. A webpage, window title, OCR region, log line or process name can contain adversarial text. Typed request validation must prevent that text from becoming shell, AppleScript, Lua or SQL code. Caller/task policy remains outside the observed data. Do not trust a request's own `authorized: true` field as proof of authority.

For a user stop, cease future dispatch and clean up owned input/capture through supported mechanisms. Never use killing the target app as ordinary cancellation. Restoration of clipboard/focus/cursor should preserve newer user changes and report uncertainty when ownership is lost. See [interaction cleanup](interaction-and-backends.md) and the [shared contract](architecture-and-contract.md).

## 7. Qualification environment

Exercise first-time grant, denial, revocation and update behavior in a separate test account or supported disposable VM before modifying a daily-use environment. Apple supplies a macOS VM path on Apple silicon. A VM is useful for permission/session repeatability; physical displays, lid/sleep behavior, hardware sensors and authentication surfaces still need host-specific tests. [Apple VM example](https://developer.apple.com/documentation/virtualization/running-macos-in-a-virtual-machine-on-apple-silicon).

The release record should say which OS/build, architecture, backend, signature identity, launch context and session mode passed. Avoid one global “permissions OK” badge: screen capture, AX, posting, optional diagnostics and remote artifact delivery can fail independently.
