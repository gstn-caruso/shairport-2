# Ruby migration plan

## Objective

Rewrite the AirPlay 2 receiver, its embedded pairing library and its bundled
NQPTP companion in Ruby. Make the project easier to read, change and test while
preserving the functionality and operational behavior of shairport-2 7.1.0.
Keep as much first-party production code in Ruby as possible and reuse existing
system libraries for operations such as codec decoding and cryptography.

The reference implementation is release 7.1.0 (`ba25a4d8` on `master`), including
the latest master-volume synchronization changes. Record additions to the
reference implementation during the migration and carry them into the Ruby port.
The scope is the currently supported Linux AirPlay 2 receiver and timing
companion. Track the documented limitations around re-pairing during active IO
and cooperative shutdown as part of the reference behavior.

Target **CRuby 4.0.10**, the latest stable release as of December 20, 2026.
Recheck the latest stable version when implementation starts and before the
first Ruby release. Pin the selected version in `.ruby-version`, `.tool-versions`
and CI, and use Bundler with a committed application lockfile. Test runtime and
gem upgrades together. [Ruby downloads](https://www.ruby-lang.org/en/downloads/)
and [release history](https://www.ruby-lang.org/en/downloads/releases/).

## Architecture and readability

Prefer ordinary Ruby classes, modules and explicit method calls. Use the
standard library wherever it covers the required behavior, a focused gem for
established functionality, and a small Ruby FFI binding for missing native APIs.
Use compiled first-party code only when a required operation cannot be exposed
safely or efficiently through Ruby and existing native libraries. Document the
reason and keep the implementation behind a narrow Ruby interface.

Use the existing domain boundaries as a starting point. Consolidate forwarding
adapters and legacy C interfaces when their responsibilities can be expressed
directly in Ruby. Keep one authoritative representation of settings, session
state, audio formats and volume. Use descriptive names, keyword arguments,
small cohesive methods, and comments for protocol quirks, units and invariants.
Prefer direct control flow and standard Ruby idioms. Keep metaprogramming,
inheritance hierarchies and custom DSLs to a minimum. Represent network bytes
with binary strings and explicit byte order, and use integer nanoseconds and
sample counts for timing calculations. Use `Data` for immutable value objects
where it clarifies the code, and ordinary classes for resource ownership.

Proposed layout after cutover:

```text
bin/
  shairport-2
  shairport-2-nqptp
lib/
  shairport2.rb
  shairport2/
    application/
    configuration/
    discovery/
    protocol/rtsp/
    protocol/rtp/
    protocol/ap2/
    pairing/
    session/
    transport/
    audio/
    playback/
    timing/
    volume/
    monitoring/
    native/          # FFI bindings and native resource ownership
companion/nqptp/    # Ruby implementation, provenance and GPLv2 notices
test/               # Ruby unit tests, fixtures and integration tests
scripts/            # configuration, services and installation
```

The receiver owns discovery, protocol handling, pairing, sessions and audio
playback. Keep the timing companion as its own process, with a Ruby entry point
and the existing SMI10 shared-memory and UDP control contract. Keep the two
processes independently supervised by systemd. The layout is a guide to
responsibilities and can be simplified as actual Ruby classes take shape.

Start with straightforward Ruby threads and socket I/O. Give each session and
audio output an explicit owner, use bounded queues for communication, and use
cooperative cancellation with `ensure` for resource cleanup. Use a separate
process for audio or another concurrency model only if profiling demonstrates
that it is needed for latency or throughput. Keep scheduling and buffer policy
independent of FFI details so each can be tested with an injected clock and
deterministic input.

## Dependency strategy

These are candidate dependencies, selected against the libraries used by 7.1.0.
Verify the exact APIs, upstream maintenance, supported platforms, licenses and
Ruby 4 compatibility in the initial migration work before locking versions.

| Current dependency | Ruby approach | Compatibility work |
| --- | --- | --- |
| `popt`, UUID and Linux networking utilities | Standard library (`OptionParser`, `Shellwords`, `Socket`, `SecureRandom`, `Digest`, `IPAddr`) | Preserve CLI and command-hook argument grammar, exit codes, deterministic device identity, interface selection, IPv4/IPv6 and port allocation. |
| `libconfig` | Ruby adapter using `ffi` initially | Retain the existing configuration syntax and validation. A small Ruby parser is an option if it can reproduce the accepted grammar, types, comments, errors and inclusion semantics with reference fixtures. |
| `avahi-client` | [`ruby-dbus`](https://rubygems.org/gems/ruby-dbus) calling the [Avahi D-Bus API](https://avahi.org/doxygen/html/) | Register, update, browse and remove services and TXT records with the existing collision and reconnect behavior. [`dnssd`](https://rubygems.org/gems/dnssd) is an alternative through Avahi's compatibility layer. |
| `libplist` | [`CFPropertyList`](https://rubygems.org/gems/CFPropertyList) | Validate binary/XML plists, byte strings versus text, integer sizes, arrays, dictionaries and all AirPlay response templates. |
| OpenSSL, `libsodium`, `libgcrypt` | Ruby [`openssl`](https://docs.ruby-lang.org/en/4.0/OpenSSL.html), [`rbnacl`](https://github.com/RubyCrypto/rbnacl), direct FFI for missing primitives | Check exact SRP-3072/SHA-512, X25519, Ed25519, HKDF, AEAD variants, nonce layouts and authentication behavior against existing implementations. Reuse native cryptographic primitives. |
| `libavcodec`, `libavutil`, `libavformat`, `libswresample` | A packet-level Ruby wrapper over the FFmpeg C APIs, using [`ffi`](https://github.com/ffi/ffi) where possible | [`libav-ruby`](https://github.com/ydah/libav-ruby) documents media-reader/writer APIs and FFmpeg 6/7 support. Evaluate it as a starting point. The receiver needs raw AAC/ALAC packets, decoder configuration, frame access, channel layouts, and resampling. The development machine reports libavcodec 63.24.100, beyond the gem's documented ABI range. Test supported FFmpeg versions on both Ubuntu 26.04 and the development machine. |
| `libpulse` | Ruby FFI adapter around the [asynchronous PulseAudio API](https://www.freedesktop.org/software/pulseaudio/doxygen/streams.html) | The [`pulseaudio`](https://rubygems.org/gems/pulseaudio) gem wraps `pactl` for control operations. Streaming, timing and volume subscriptions require the native API. Keep all buffer and policy logic in Ruby where feasible. |
| NQPTP and POSIX shared memory | Ruby `Socket`, `Process.clock_gettime`, binary packet parsing, and FFI for Linux shared memory, memory ordering and scheduling operations | Preserve SMI10 layout, clock domain, atomic publication and resource ownership. See [the bundled companion contract](src/timing/nqptp-shm-structures.h). |
| `pthread`, Linux polling and timers | `Thread`, `Mutex`, `ConditionVariable`, `IO.select`, monotonic clocks, targeted Linux FFI where required | Match blocking/cancellation behavior and deadlines. Verify blocking FFI calls, callback lifetimes and GVL interactions. |
| GoogleTest and CTest | [`minitest`](https://rubygems.org/gems/minitest), Rake and Ruby subprocess tests | Carry over behavioral coverage and continue running the reference tests during the transition. |

For FFmpeg, isolate layout-sensitive structures in the binding and validate
sizes, offsets and library majors against the actual installed headers. Prefer
opaque handles and accessor functions. If supported versions require a small
compiled accessor for structures or macros, keep it focused on ABI translation.
Use block-form resource ownership or explicit idempotent `close` operations for
codec, resampler, PulseAudio and cryptography resources. Handle errors and buffer
ownership at the boundary so application code receives ordinary Ruby values.

## Migration sequence

### 1. Capture the reference and establish feasibility

- Build 7.1.0 with the documented toolchain. Record the full CTest inventory and
  results, supported configuration keys, defaults, RTSP routes, advertised
  capabilities and package contents. Preserve representative protocol/audio
  fixtures with synthetic identities and credentials.
- Record baseline playback on Linux with PulseAudio and PipeWire's PulseAudio
  server. Measure synchronization error, latency, underruns, resyncs, CPU,
  resident memory, reconnect behavior and shutdown under the same workloads
  that will be used for the Ruby receiver.
- Create the Ruby application skeleton and test harness. Keep reference builds
  and candidate runs isolated by ports, shared-memory paths and service names
  in test environments. Use serial tests where an endpoint must be exclusive.
- Prove a Ruby audio path early: decode representative raw ALAC and AAC packets,
  resample and write PCM through PulseAudio, query latency and receive sink
  volume/mute changes. Exercise stereo and supported surround formats. Confirm
  that FFmpeg and PulseAudio resources can be freed after errors and cancellation.
- Prove Ruby access to the existing companion's SMI10 memory and control socket,
  including consistent reads while the companion updates its clock. Prototype
  the reverse direction and validate Ruby clock processing under load.
- Confirm cryptographic and plist round trips using existing fixtures. Record
  any binding gaps and their smallest practical solutions.

Exit criteria: the reference is reproducible, the candidate dependencies have
been exercised on Ruby 4, and the audio/timing prototypes meet the established
baseline within documented tolerances. Resolve gaps before building on them.

Initial verification (December 20, 2026): Ruby 4.0.10 runs the Bundler-locked
Minitest suite with `bundle exec rake test`. The existing Release reference
build was rebuilt from `89717380`, whose C++ source is unchanged from 7.1.0.
On Arch Linux x86_64 with CMake 4.2.3, 721 of 722 CTest cases passed. The
`configure-contract` case failed because the locally installed compiler reports
Clang 23.1.7 while fresh configurations require 23.1.3. The full test inventory
and results from this run are in the local `build/ruby-reference/` directory.
Reference reproduction on the pinned compiler and target distribution remains
pending, along with playback measurements and native dependency prototypes.

The libconfig feasibility check now passes with Ruby 4.0.10, FFI 1.17.4 and
libconfig 1.8.3 on Arch Linux x86_64. The binding loads `libconfig.so.15`
explicitly because allocation and diagnostic access depend on its public
`config_t` layout. Its [ABI test](test/native/lib_config_abi_test.rb) compares
the struct size, field offsets, and type constants with the installed C headers.
The target distribution's libconfig ABI still needs verification.

### 2. Port settings, lifecycle and deterministic domain logic

- Port `src/app/`, `src/runtime/` and the relevant `src/platform/utilities/`
  behavior to a small Ruby application entry point and configuration loader.
  Keep `--config`, `--check-config`, `--version`, exit codes, stderr logging,
  signal handling, startup dependency checks and existing defaults. Cover all
  accepted keys in `src/app/configuration_validation.cpp` and their effective
  values, including settings absent from the sample configuration.
- Port configured command hooks for playback start/end, entering/exiting the
  active state, volume changes and unfixable errors. Preserve quoting,
  arguments, optional blocking, start-command output and child process cleanup
  using the corresponding Ruby process APIs.
- Port device UUID generation, service name formatting, packet limits and
  binary helpers. Retain explicit checks for protocol field width and overflow
  semantics even though Ruby integers can exceed C integer widths.
- Port audio format and channel mapping, PCM packing, volume quantities and
  policy, RTP clock/wraparound arithmetic, retransmission planning, playback
  timing, statistics formatting and monitoring state. Prefer readable Ruby
  methods operating on value objects over preserving each C++ adapter.
- Move or reproduce corresponding cases from `tests/`, including boundary
  values, malformed input, configuration validation and removed options.

Exit criteria: deterministic results and configuration/CLI behavior agree with
the reference, and unit tests exercise each migrated behavior.

The initial Ruby slice implements startup argument parsing in
[`StartupOptions`](lib/shairport2/application/startup_options.rb). Its
[tests](test/application/startup_options_test.rb) cover all 21 cases from
[`tests/startup_options_test.cpp`](tests/startup_options_test.cpp), with explicit
error messages and configuration path ownership.

[`ConfigurationFile`](lib/shairport2/configuration/configuration_file.rb)
loads the selected file, preserving the missing-default and explicit-path
behavior. The [libconfig binding](lib/shairport2/native/lib_config.rb) returns
owned Ruby settings with their original types, including numeric widths and
array/list distinctions. Its [tests](test/configuration/configuration_file_test.rb)
cover file selection, malformed input and line diagnostics, included files,
unreadable files, native grammar, and successful reads following errors.

[`ConfigurationLoader`](lib/shairport2/configuration/configuration_loader.rb)
now invokes the [preflight validator](lib/shairport2/configuration/configuration_validator.rb),
which ports the removed-key checks and all structural, scalar, aggregate, and
integer-width checks in the reference configuration validator. It also resolves
the effective network configuration in
[`NetworkSettings`](lib/shairport2/configuration/network_settings.rb), including
RTSP and UDP ports, service identity and registration types, password, interface
selection, and the DACP scan interval. The
[loader tests](test/configuration/configuration_loader_test.rb) cover the
accepted types, rejected keys, error ordering, and port boundary behavior.
A differential run of 171 configuration fixtures agreed with the reference
`--check-config` exit statuses and error messages.

[`ConfigurationEnvironment`](lib/shairport2/configuration/configuration_environment.rb)
provides the hostname, version strings, hardware address, interface lookup, and
timing interface used to derive receiver identity. The
[service name formatter](lib/shairport2/configuration/service_name_formatter.rb)
preserves sequential token expansion and the 50-byte UTF-8 name limit. The
[network settings tests](test/configuration/network_settings_test.rb) cover the
48-bit AirPlay device identity, configuration overrides, and ordered warning and
notice diagnostics, including warnings retained on fatal errors. A separate
differential run of 19 network configuration fixtures matched the effective
C++ network values and diagnostic order with the same injected environment.
Collecting that environment from the running system, remaining value-specific
validation and effective settings, and startup operation execution are pending.

### 3. Port discovery, RTSP, pairing and sessions

- Implement Avahi registration and updates for the current AirPlay 2 service
  advertisements, identity, capabilities and TXT records. Preserve the existing
  handling of DACP-ID and Active-Remote headers during negotiation.
- Port RTSP framing, parsing, response serialization and dispatch. Preserve
  multiple requests in one TCP read, partial headers and bodies, lengths and
  resource limits, response codes, `CSeq`, binary bodies and encrypted framing.
  Cover `OPTIONS`, `SETUP`, `RECORD`, `TEARDOWN`, `FLUSH`, `FLUSHBUFFERED`,
  `GET_PARAMETER`, `SET_PARAMETER`, `GET`, `POST`, `SETPEERS`, `SETPEERSX`,
  `SETRATEANCHORTI` and `SETRATE`.
- Port `/info`, `/pair-setup`, `/pair-verify`, `/pair-add`, `/pair-remove`,
  `/pair-list`, `/pair-pin-start`, `/fp-setup`, `/configure`, `/feedback` and
  `/command` with the response semantics of the existing handlers.
- Replace `pair_ap/` with Ruby pairing state machines and TLV8 encoding,
  including HomeKit and transient pairing, key derivation, encrypted control
  and event sessions and in-memory pairing permissions. Use provider-backed
  cryptography with the existing group, salts, key formats, counters and tags.
  Validate SRP peer values, failed proofs, malformed TLVs and bad AEAD tags.
  Verify current FairPlay setup behavior. Preserve license notices when
  adapting the pairing source.
- Port session registration, principal selection, replacement, timeouts,
  event commands and teardown. Make connection and session ownership explicit.
  Exercise cancelled, replaced and partially initialized sessions and concurrent
  volume updates. Preserve protocol metadata and Home integration.

Exit criteria: a sender discovers and connects to the Ruby implementation,
pairs and negotiates a session, and the migrated RTSP and pairing tests agree
with the reference. Test Apple Home add/remove and reconnect on a device.

### 4. Port all audio transport and playback

- Implement real-time RTP/UDP audio and control packets, remote peer capture,
  sequence wrapping, packet ordering, missing-packet resend and bounded queues.
  Port buffered TCP transport, exact-byte input, block decryption, coordination,
  pause/resume, rate/anchor changes and buffered flush semantics.
- Integrate the FFmpeg adapter with per-session decoder and resampler ownership.
  Preserve ALAC setup cookies, AAC decoding, supported sample formats, channel
  layout, surround mapping and output conversion. Port format transitions,
  packet buffer/reset behavior, leading audio trim, and configured stereo,
  mono, reverse-stereo, left-only and right-only playback modes.
- Port `src/playback/`, `src/audio/output/`, and `src/timing/` receiver logic.
  Preserve target presentation times, RTP/PTP anchors, drift correction
  (auto, basic and vernier interpolation), stream latency, resynchronization,
  silence handling, buffer headroom and playback statistics. Use the existing
  companion as the clock source while validating the receiver independently.
- Implement PulseAudio server/sink selection, multi-channel PCM streaming,
  stream lifecycle, buffering, drain/flush, latency queries and recovery.
  Preserve default synchronized sink master volume at unity playback gain,
  local volume and mute feedback to the sender, the 0–100% slider scale,
  independent software volume with existing range/profile/default settings,
  and `ignore_volume_control`. Exercise sink subscriptions and concurrent
  commands to avoid duplicate gain or feedback loops.
- Exercise all audio, transport, timing, volume and session tests. Test real
  iOS and macOS senders, both playback modes, stereo and surround, pause/seek,
  source replacement, network loss, local/PulseAudio volume and multiroom sync.

Exit criteria: the Ruby receiver has full playback and control feature parity
with the reference, including failure/recovery paths and sustained playback.

### 5. Port the NQPTP companion

- Rewrite `companion/nqptp/` state and packet handling in Ruby using the bundled
  NQPTP 1.2.8 implementation as reference. Preserve PTP event/general packets,
  first-peer selection, mastership, clock offset smoothing, expiration,
  broadcasts and wake-up behavior. Keep the semantics of repeated `T` commands,
  `B` (begin), `P` (pause) and `E` (end) and the control packet size limit.
- Use Ruby UDP sockets with the existing IPv4/IPv6 binding, UDP 319/320 and
  loopback 9000. Capture timestamps with the same `CLOCK_MONOTONIC_RAW` domain
  as the receiver, use integer nanosecond arithmetic and preserve deadline
  handling. Measure reception-to-timestamp jitter, clock error and scheduling
  under realistic load. Keep timing-sensitive calls compact and use native
  OS timestamping/scheduling operations when required by the baseline.
- Implement `/nqptp` shared-memory creation, exclusive ownership, initialization,
  permissions, locked mappings and removal on clean shutdown. Preserve SMI10
  version, field widths, native ABI alignment and the ordered double-snapshot
  publication protocol. Use verified acquire/release or equivalent native
  memory-ordering primitives at this boundary. Preserve stale-object and port
  conflict failures and receiver startup/restart behavior.
- Keep the companion's dedicated systemd service, dynamic user, scoped network
  capability and real-time priority limit. Keep executable names, release
  version and the NQPTP 1.2.8/smi10 identity. Retain GPLv2 and origin notices.
- Replay clock fixtures, stress overlapping reads/writes across processes, and
  test both old/new receiver/companion combinations against the SMI10 contract.
  Repeat real-sender, multiroom and load tests with both processes in Ruby.

Exit criteria: the Ruby companion interoperates with the reference receiver,
the Ruby receiver interoperates with both companions, and clock accuracy,
ownership, identity and service lifecycle agree with the reference. Keep an
explicitly scoped native IPC or timing primitive if measurement and ABI tests
demonstrate that it is required. Move the remaining companion logic to Ruby.

### 6. Package, validate and replace the reference implementation

- Provide the same `shairport-2` and `shairport-2-nqptp` entry points on a clean
  system. Preserve Ubuntu 26.04 AMD64 Debian packages, checksums, source installs,
  packaged and source prefixes, manual, sample configuration, user-service
  installer and service units. Preserve the two services' users, ordering,
  restart and shutdown behavior and the installer’s `--dry-run` operation.
- Make packaging reproducible with the locked runtime, gems and native library
  dependencies. Check whether the target distribution provides the selected
  Ruby release. If needed, evaluate a private, package-managed Ruby runtime
  and locked gems with an explicit executable path and update process. Ensure
  both services can run non-interactively without a developer's version manager
  or network access for gem installation. A package installation must not
  overwrite user configuration or automatically activate either service.
- Extend `.github/workflows/receiver.yml` with Ruby unit, integration, package
  and installation checks. Keep reference Release and sanitizer jobs while the
  C++ implementation is used. Retain appropriate native binding/ABI checks and
  sanitizer coverage of any first-party compiled code that remains. Test clean
  install, upgrade from 7.1.0 and rollback with the same configuration. Keep
  existing semantic-release planning, `VERSION`, changelog and artifact flow.
- Keep the C++ implementation available as a comparison until feature parity
  has been demonstrated on both Ruby executables. Switch the standard commands
  and packaging to the Ruby implementation after validation, then remove
  superseded C/C++ production files, the compiler/modules build requirements
  and obsolete adapters and tests. Retain reusable fixtures, provenance and
  the required license notices. Adjust README, manual and source-install docs.
- Audit remaining production code by language and dependency. Record each
  first-party native component, its purpose and evidence for keeping it. Aim
  for zero first-party C/C++ logic, with native code restricted to justified
  system/ABI or performance boundaries. Review Ruby code for clarity and
  duplication after removing the transitional adapters.

Exit criteria: normal installation and service entry points use Ruby, the
release is reproducible, the full parity checklist passes, and every remaining
native component has a demonstrated need.

## Feature parity checklist

Use this checklist throughout the port. Link each item to a Ruby test or manual
validation result as work progresses, and trace all existing tests to migrated
coverage or a documented equivalent.

- [ ] Receiver discovery, TXT updates, device identity and network selection.
- [ ] All RTSP route and endpoint behavior, partial/coalesced request handling,
  byte limits, protocol metadata and property-list compatibility.
- [ ] Transient and Home pairing, management endpoints and permissions,
  encrypted control, RTP and event paths, and authentication failure handling.
- [ ] Real-time UDP and buffered TCP playback, including resend, flush,
  pause/resume, reorder, rate changes and session replacement.
- [ ] AAC/ALAC, stereo and all currently supported surround formats,
  channel mapping, playback modes, PCM conversion, resampling and format changes.
- [ ] RTP/PTP time conversion, NQPTP smoothing and clock validity,
  retransmission, drift correction, output latency and multiroom synchronization.
- [ ] PulseAudio and `pipewire-pulse`, server/sink selection, master volume
  synchronization, local mute/volume feedback, software-volume fallback,
  and ignored volume commands.
- [ ] Activity monitoring, diagnostics, statistics, timeouts and orderly
  shutdown, including interrupted or partially initialized sessions and
  configured lifecycle and volume command hooks.
- [ ] Existing configuration grammar, defaults, validation, rejected legacy
  options, exit codes, version reporting and dependency preflight.
- [ ] Companion shared-memory ABI, clock/control ports, resource conflicts,
  cleanup, startup and service restart behavior.
- [ ] Debian and source installation, upgrade, service units, documentation,
  license notices and release automation.

## Verification and performance

Use Minitest with deterministic fake clocks and small fake IO boundaries for
unit tests. Port existing behavioral expectations, including malformed packets,
overflow/wraparound, cancellation, volume transactions and partial IO. Add
fixture-driven differential runs against the reference for byte-level protocol
messages, cryptographic vectors, PTP events, clock arithmetic and decoded PCM.
Compare structured plist content and explicit binary formats where wire bytes
are significant. Test real native libraries in integration tests, along with
daemon startup and service/package tests in clean environments.

The baseline is the same hardware, sender, stream format, load and network
conditions on both versions. Measure presentation error (including tail
percentiles), underruns, dropped samples, resync count, clock offset/jitter,
startup time, CPU, peak and steady-state RSS, and shutdown/reconnect behavior.
Use the existing configured drift tolerance and resync thresholds as functional
constraints. Establish measurable acceptance tolerances from the reference
runs, then repeat them with Ruby under ordinary load, CPU contention, network
loss, and extended playback. Include multiroom tests against a second receiver.
Measure Ruby allocation rates, GC pauses and scheduling jitter alongside the
audio metrics.

If a workload exposes latency regressions, first profile where time or memory
is spent. Reduce allocations and copying in packet/audio loops, reuse packed
buffers and keep I/O deadlines explicit. Evaluate the runtime's JIT options
using the same tests. If those changes are insufficient, consider process
isolation or a narrow native operation based on the measured bottleneck.
Avoid permanent GC suppression and verify that native callbacks, blocking calls
and shutdown cannot deadlock with Ruby threads or the audio mainloop.

Release evidence must include passing automated Ruby suites, a mapping of the
reference suite to Ruby coverage, representative real-device validation for
both playback modes and all supported audio layouts, multiroom timing results,
and successful package install/upgrade/rollback. Any observable difference
requires an explicit assessment against the reference and resolution before
the cutover if it would remove or degrade a supported feature.
