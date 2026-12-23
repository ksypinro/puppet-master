# K08 OS/device coverage contract

Status: implemented; live-unqualified. This adapter covers `A01-DEFER-os_device_matrix` by reducing existing evidence. It never changes OS versions, starts virtual machines, operates apps, resets permissions, changes input sources, or clears recovery fences.

## 1. Declare the release matrix before collecting evidence

Create a private (0600) JSON file with this exact shape. Replace every example value with the release's actual promised configurations; this example is not a support claim:

```json
{
  "schema": "macos.driver.device_plan",
  "release_id": "your-release-id",
  "configurations": [
    {
      "id": "your-configuration-id",
      "host": {
        "platform": "exact platform.platform() output",
        "machine": "exact platform.machine() output",
        "os_build": "exact sw_vers -buildVersion output",
        "model": "exact sysctl -n hw.model output"
      }
    }
  ]
}
```

Every promised OS build, architecture and device model needs its own distinct entry. Empty or duplicate configurations and undeclared fields are rejected. No release support list is inferred from the machine running the packager. The release owner must review the list against actual promises; hashes establish consistency, not authenticity of a release policy.

This matrix covers exact OS builds/architectures/device models. Display geometry/topology and input-method evidence remain in the required geometry and IME reports. A model-level matrix does not certify every peripheral, display mode, virtual-machine setting or input source. Additional promised peripheral configurations require their corresponding underlying campaigns; their availability cannot be inferred. Existing IME refusal-only and observer benchmark attribution limits remain in force.

## 2. Collect configuration-bound reports

On each declared machine, add these flags to **every** normal `qualify_macos_phase4.py` invocation, including its offline suite:

```
--device-plan /absolute/private/device-plan.json
--device-configuration your-configuration-id
```

Use the identical plan bytes on all machines. The runner compares actual OS/build/model identity before work and afterward. Mismatch fails the run. Plan bytes join the normal preflight/postflight input hashes. Successful live runs retain private copies of both built executables, so a receiving machine can verify hashes without needing the source machine's absolute build paths. Instrumented fault builds retain their own fingerprints.

Existing suite scopes, reopened deferred cases, disposable-session requirements, cleanup rules and recovery fences still apply. These flags grant no execution permission. Do not run a full regression containing the aggregate row to produce its own evidence: collect selected cases excluding `A01-DEFER-os_device_matrix`, plus one offline suite per configuration.

Each configuration must supply exactly one passing record for each of the other **35 frozen cases**, and one complete offline report. This deliberately conservative first implementation has no exclusion/waiver mechanism. Unsupported, unavailable, deferred, failed, duplicate or missing cases cannot qualify. Split cases among suites or use selected regression cases, without duplicates. Preserve unsuccessful attempts separately; a new candidate campaign must explicitly select its reports.

## 3. Package completed evidence

Transfer complete report directories, preserving relative artifact paths, into private directories. Source files must match the current complete source inventory. Never edit reports to rewrite their original host or executable paths.

```
python3 tools/qualify_macos_devices.py \
  --plan /absolute/private/device-plan.json \
  --report /absolute/private/config-one/offline/phase4-qualification.json \
  --report /absolute/private/config-one/live/phase4-qualification.json \
  --campaign /absolute/private/new-device-campaign \
  --scope-file /absolute/private/import-scope.json
```

Repeat `--report` for every selected report on every configuration. The scope must authorize `environment` and explicitly reopen the OS/device case. Packaging is offline and must use a new directory outside source report directories. Failed packaging leaves its evidence for diagnosis; it does not produce a passing summary.

Import with the existing runner's `--device-campaign`, selecting only the aggregate case in an authorized environment suite. Import does not launch a fixture. The general runner still applies its existing build/permission preflight. The top-level gate continues to require consistent-host suite reports; cross-host data is encapsulated as portable evidence inside this one aggregate case.

## 4. Validation and variants

- `declared_configurations`: identical plan hash, exact nonempty configuration set, all expected cases.
- `per_configuration_operations`: rerun each underlying adapter's artifact/oracle/variant validator; case routing and cleanup must pass. Unknown-outcome cases also need each configuration's complete offline safety proof.
- `environment_stability`: exact before/after host and plan binding, matching report host, unchanged current source inventory, successful build and stable input hashes.
- `portable_evidence`: retain original reports, full artifacts, offline stdout/stderr and both executable bytes; reject changed hashes, duplicate runs, escaping paths, symlinks and unbound files on gate import.

The summary is recomputed at import and gate evaluation. Offline synthetic reducer tests are not live OS compatibility evidence. A passing aggregate certifies only declared configurations and existing adapter scopes, and does not by itself complete K or Phase 10.
