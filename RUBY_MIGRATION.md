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
| `libplist` | Ruby FFI using the installed libplist API | Tests cover binary/XML, data versus text, integer widths, and nested collections using the same native serialization as the reference. Verify the target library ABI. |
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
The pinned compiler was subsequently recovered from the historical package and
run with its matching LLVM/Clang shared libraries on an isolated library path.
A fresh Release build with Clang 23.1.3 and CMake 4.2.3 completed all 406 build
steps. CTest passed all 722 tests, including `configure-contract` (27.27 seconds),
and the final repeat also passed all 722 (27.49 seconds). The isolated build
and final results are in `build/ruby-reference/pinned/` and
`build/ruby-reference/pinned-ctest-final.{txt,xml}`. Comparable real-device
playback measurements remain pending. Clean Ruby target and released reference
package verification are recorded in phase 6.

The libconfig feasibility check now passes with Ruby 4.0.10, FFI 1.17.4 and
libconfig 1.8.3 on Arch Linux x86_64. The binding loads the verified
`libconfig.so.15` or `libconfig.so.11` SONAME because allocation and diagnostic
access use its public `config_t` layout. Its
[ABI test](test/native/lib_config_abi_test.rb) compares the struct size, field
offsets and type constants with the installed C headers. The ABI test (29
assertions) and all 88 configuration tests (777 assertions) also pass using the
actual extracted Ubuntu 26.04 amd64 libconfig 1.7.3-2.1 headers and `.so.11`
library on the development host. Full clean target-distribution testing follows
in phase 6.

The local FFmpeg 63.24.100 feasibility tests decode all four supported AAC
variants and ALAC 16/24-bit packets. ALAC sample data matches the C++ reference
exactly and AAC float PCM is bit-identical. The layout-sensitive
[`ffmpeg_accessors.c`](lib/shairport2/native/ffmpeg_accessors.c) exposes a narrow
ABI boundary, with the remaining decoding, resampling and audio policy in Ruby.
Build it with `bundle exec rake native`. The binding checks the runtime library
majors against the build headers. Target FFmpeg versions remain to be verified.

The timing feasibility and companion port exercise the Linux SMI10 ABI and
libatomic sequentially consistent fences, including 2,000 writes in each
direction under overlapping C++/Ruby readers and writers. Cross-direction UDP
and shared-memory interoperation, 2,775 deterministic C++/Ruby snapshots,
startup conflicts, rollback and signal cleanup passed. In a synthetic loopback
benchmark (200 samples, with run-to-run variance), C++ send-to-capture latency
p50/p95/p99 was 94.2/115.1/213.5 microseconds and Ruby was
130.3/162.9/267.5 microseconds. Reproduce with
`bundle exec ruby -Ilib test/timing/reference_companion_check.rb build/cmake-4.2 --benchmark`.
Actual sender timing, multiroom synchronization, sustained load and target
libatomic ABI still require validation.

Binary/XML property lists use the installed libplist library through a Ruby
FFI binding. The Ruby pairing implementation uses OpenSSL primitives with
explicit SRP-3072 arithmetic, TLV parsing and channel framing. The reference
pairing check runs both directions, including C++ directory-backed verify and
multiblock encrypted channels (26 exchanges):
`bundle exec ruby -Ilib test/pairing/reference_pairing_check.rb build/cmake-4.2`.
Physical-device and Home pairing remain pending.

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
The configuration loader now resolves synchronization, diagnostics, volume,
playback, session hooks/resend, output buffers and capabilities, and surround
layouts/mapping. Differential tests against the native loader matched another
36 synchronization/diagnostic, 28 volume/session/fixed-latency and 26
output/channel fixtures, including effective values and ordered messages.
The native channel-layout union can contain a pointer for custom FFmpeg layouts;
the Ruby binding publishes a zero mask for pointer-backed layouts rather than
retaining an address as a channel mask.

[`ReceiverCommand`](lib/shairport2/application/receiver_command.rb) and
[`ReceiverApplication`](lib/shairport2/application/receiver_application.rb)
collect the system environment, report the version, validate configuration,
check NQPTP and AAC decoder capability, and connect PulseAudio. The command
hooks preserve the reference popt quoting rules and execute configured commands
without shell or PATH expansion; child processes are reaped and captured output
is bounded. Device identity and runtime volume policy have deterministic tests.
The activity monitor covers immediate and timed inactivity, resumed playback
and shutdown effects. Blocking command waits are cancellable during daemon
shutdown or principal replacement, with child reaping and selection rechecks
before committing volume effects. Wire-level tests interrupt configured
before-play, before-active and volume commands during shutdown. Status and Home
access queries remain available while an output transition waits for a hook.
Runtime diagnostics honor configured verbosity, elapsed and relative timestamps, file/line inclusion, statistics and output-level
logging. The Ruby statistics counter and formatter tests preserve the native
input warmup, wraparound, interval, buffer minima, correction and column
behavior; the runtime integration emits source and stop statistics from the
actual media workers. The reference PulseAudio backend supplies no output-rate
statistics, so the Ruby formatter also omits those columns.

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

The Ruby receiver runtime now binds IPv4/IPv6 RTSP listeners and handles
conversations, partial/coalesced requests, responses, keepalive and cooperative
shutdown. The router covers the reference method and endpoint inventory,
including binary plists, parameter/metadata validation, device information and
TXT data, pairing, principal selection and interruption, session ports,
feedback, flush and rate/anchor changes. The control conversation transitions
from plaintext transient pairing to encrypted RTSP after the final setup
response; an actual loopback test negotiates the SRP secret and sends encrypted
requests. The application loopback integration test negotiates a PTP session,
starts an injected player, publishes the group, and verifies cleanup on shutdown.
The Avahi adapter uses locked ruby-dbus 0.25.0. Fake-D-Bus tests cover collision,
interface selection, disconnection and daemon owner restart. Actual isolated
Avahi/D-Bus registration verifies both RAOP and AirPlay names, group/flag TXT
updates and removal. Event setup sends encrypted `updateInfo`, and the periodic
master-volume synchronization reports local sink changes over the encrypted
event connection. Full runtime loopback tests pair over TCP, negotiate both
UDP ALAC stereo and buffered TCP AAC 7.1, receive encrypted event commands,
capture nonzero PCM on a private PulseAudio-compatible monitor, and exercise
volume notifications, flush, statistics and teardown (2 tests, 56 assertions).
An additional wire comparison against the fresh pinned native build checks 38
responses, including encrypted pairing and event updateInfo, negotiation,
metadata, Home access flag changes, volume, feedback and teardown. The check
runs in a private network and mount namespace with isolated Avahi/D-Bus, SMI10
memory and PulseAudio-compatible sink. The test runner is
`bundle exec ruby -Ilib test/protocol/reference_rtsp_runner.rb build/ruby-reference/pinned/shairport-2`
inside that private environment. It starts each receiver with the same synthetic
identity and waits for Avahi registration before comparing. Remote-control type
130 binds the optional data listener after
cipher preparation, consistent with the reference, which has no data-port
consumer. Real sender negotiation, Apple Home and device reconnect remain
pending.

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

Ruby transport tests exercise authenticated realtime UDP ALAC and fragmented
buffered TCP AAC, using clock anchors and the actual decoder/PCM pipeline.
Isolated PipeWire/Pulse monitor capture confirms nonzero PCM and sink inputs
with two-channel ALAC and eight-channel AAC. Tests also cover resend requests,
flush/pause, repeated-start rejection and socket/worker shutdown. These tests
use synthetic packet senders and an isolated audio sink. The full runtime
playback cases also pass a genuine isolated PulseAudio 17.0 server on Ubuntu
(2 runtime tests, 56 assertions and 2 direct output tests, 30 assertions).
A native libpulse probe reproduced a short post-flush drain waiting indefinitely
on an idle null sink even after the read position passed the write position.
The integration test observes clocked output before draining and the isolated
standalone server keeps its null-sink clock active with a silent stream. Set
`SHAIRPORT2_TEST_PULSEAUDIO` to the executable or wrapper for a standalone
PulseAudio binary to select that server instead of the default PipeWire test
server. Real senders, physical outputs, multiroom synchronization and sustained
performance measurements
remain pending. A synthetic AAC 7.1 fixture generated
with the Ubuntu FFmpeg 8.0.1 encoder preserves ADTS channel configuration 7
across FFmpeg releases: newer encoders may produce a Program Config Element
or a configuration code unsupported by ADTS, which cannot be substituted for
the reference's fixed AirPlay channel configuration. Receiver player and
buffered-data threads request SCHED_FIFO priorities 3 and 2, respectively,
using the native thread lock in CRuby to avoid applying the scheduler policy to
an unrelated M:N worker. Unprivileged fallback is tested, including CRuby's M:N mode. The active media
clock observes the same timing sample for validity, clock age/recovery and
jitter diagnostics. Buffered packet format/history diagnostics preserve the
native 23-bit sequence and 32-bit timestamp wraparound. Scheduling and GVL
latency require sustained sender measurements.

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

The Ruby companion entry point `bin/shairport-2-nqptp` implements the UDP and
SMI10 contract. See the cross-direction protocol, shared-memory and timing
benchmark evidence in phase 1. The existing service and package entry points
still select the C++ reference.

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

A separate Ruby candidate packaging path now stages the application, private
pinned CRuby 4.0.10 runtime, locked gems, FFmpeg accessor, reference-compatible
sample configuration, manual and dedicated service units. Its Ubuntu 26.04
AMD64 `.deb` and checksum use distinct candidate names, keeping the production
release graph and installation paths available for comparison. The staging
script supports `/usr` and `/usr/local` prefixes. The candidate CI job builds
Ruby in an Ubuntu 26.04 container, runs the Ruby integration suite, verifies the
staged artifact and performs install/removal without a system Ruby or service
activation. It uses the commit timestamp as `SOURCE_DATE_EPOCH` and compares
repeated Debian archive assembly from the same stage byte for byte.
The optimized candidate builds optional YJIT support with Ubuntu's Rust
compiler at build time. The default execution mode is the interpreter; the
receiver service can opt in using `RUBY_YJIT_ENABLE=1`. The candidate job
exercises the interpreter and YJIT modes against the same native libraries.
Independent private Ruby/gem rebuild reproducibility remains to be measured.
The candidate's only first-party compiled runtime source is the 71-line
`lib/shairport2/native/ffmpeg_accessors.c` ABI boundary; settings, protocol,
pairing, transport, media policy, monitoring and the companion are Ruby. The
candidate uses existing system libraries and the locked Ruby/gem runtime for
native decoding, resampling, PulseAudio, cryptography and IPC. The original
C++ production sources are retained as the reference until cutover. Local Arch staged-source verification and actual Ubuntu 26.04
package install/remove checks passed, including an existing configuration
sentinel and installed command version/config checks. The released native
v7.1.0 Debian package was also installed with its verified SHA-256 checksum in
the isolated Ubuntu target, followed by the Ruby candidate package. All four
receiver/companion command version and configuration checks passed. A manifest
of the native package's 14 installed files, `dpkg -V`, and the existing receiver
configuration remained identical through candidate installation and removal.
No candidate unit was enabled. This establishes a reversible side-by-side
candidate installation using the actual release package. The initial stable
snapshot passed on Arch (404 tests, 8,005 assertions) and on a clean Ubuntu
26.04 AMD64 root filesystem (404 tests, 9,577 assertions). After continuous
PulseAudio servicing, resynchronization and the application fixes, the
initial complete candidate suite passed on Arch (411 tests, 9,314 assertions)
and a clean Ubuntu 26.04 snapshot (411 tests, 9,893 assertions), with no
failures, errors or skips.
Assertion counts vary with the concurrent stress tests. The target uses CRuby
4.0.10, FFmpeg 8.0.1 and libconfig 1.7.3. The initial complete target log is
`build/ruby-package/ubuntu-ruby-tests-clean-final.log`. Actual standalone
PulseAudio 17.0 integration was also repeated three times on Ubuntu, with all
runtime playback (2 tests, 56 assertions) and direct output (2 tests, 30
assertions) runs passing. CI includes these isolated native-PulseAudio tests.
The initial complete local candidate package and its checksum file are
`build/ruby-package/packages-ubuntu/shairport-2-ruby-candidate_7.1.0_amd64.deb`
and `shairport-2-ruby-candidate_7.1.0_amd64.deb.sha256` in the same directory.
The optimized snapshot passed the expanded 417-test suite on Arch in the
interpreter (9,995 assertions) and with YJIT enabled (8,328 assertions).
The rebuilt Ubuntu private runtime uses CRuby 4.0.10 with YJIT support
compiled by Rust 1.93.1, and defaults to the interpreter. The target
interpreter suite passed all 417 tests (10,199 assertions) and the YJIT-enabled
suite passed 417 tests (10,319 assertions), with no failures, errors or skips
in any of the four runs. Genuine PulseAudio runtime and direct output
integration passed in both target modes (2 tests, 56 assertions and 2 tests,
34 assertions per mode). The target logs are
`build/ruby-package/ubuntu-performance-default.log` and
`build/ruby-package/ubuntu-performance-yjit.log`. The private runtime's Ruby
executable has no dynamic Rust or LLVM library dependency and ships the
relevant Rust library licenses. The optimized local candidate package and
checksum are generated in `build/ruby-package/packages-ubuntu-performance/`.
The candidate remains available for device validation before the in-place
upgrade/rollback tests, normal command switch and removal of the C++ reference.

## Feature parity checklist

Use this checklist throughout the port. Link each item to a Ruby test or manual
validation result as work progresses, and trace all existing tests to migrated
coverage or a documented equivalent.

- [ ] Receiver discovery, TXT updates, device identity and network selection.
  [Avahi publisher tests](test/discovery/avahi_publisher_test.rb),
  [identity tests](test/application/device_identity_test.rb), and real isolated
  Avahi/D-Bus publication passed. Verify an actual sender's picker and reconnect.
- [x] RTSP route and endpoint inventory, partial/coalesced requests, byte
  limits, protocol metadata and property-list compatibility.
  [RTSP tests](test/protocol/rtsp), [property-list tests](test/pairing/property_list_test.rb)
  and [38-response native comparison](test/protocol/reference_rtsp_runner.rb) passed.
- [ ] Transient and Home pairing, management endpoints and permissions,
  encrypted control, RTP and event paths, and authentication failure handling.
  [Pairing tests](test/pairing), [native pairing exchanges](test/pairing/reference_pairing_check.rb)
  and [encrypted receiver playback](test/application/runtime_playback_test.rb)
  passed. Verify actual Home add/remove and reconnect.
- [ ] Real-time UDP and buffered TCP playback, including resend, flush,
  pause/resume, reorder, rate changes and session replacement.
  [Media transport tests](test/transport/media_session_test.rb),
  [session tests](test/session/receiver_session_test.rb) and encrypted synthetic
  playback passed. Verify with physical senders and representative loss/seek.
- [ ] AAC/ALAC, stereo and all currently supported surround formats, channel
  mapping, playback modes, PCM conversion, resampling and format changes.
  [Audio tests](test/audio), reference PCM comparisons and isolated two/eight
  channel capture passed. Verify physical channel routing and playback modes.
- [ ] RTP/PTP time conversion, NQPTP smoothing and clock validity,
  retransmission, drift correction, output latency and multiroom synchronization.
  [Timing tests](test/timing), [companion comparison](test/timing/reference_companion_check.rb)
  and synthetic latency benchmark passed. Measure real clock/latency performance
  under load and across two receivers.
- [ ] PulseAudio and `pipewire-pulse`, server/sink selection, master volume
  synchronization, local mute/volume feedback, software-volume fallback,
  and ignored volume commands.
  [PulseAudio ABI and integration tests](test/audio/pulse_output_integration_test.rb),
  [volume tests](test/volume) and isolated PipeWire master-volume event feedback
  passed. Actual Ubuntu PulseAudio 17.0 also passed both full encrypted runtime
  playback cases with null-sink monitor capture, volume events and teardown.
  Verify a physical output, local volume and mute.
- [ ] Activity monitoring, diagnostics, statistics, timeouts and orderly
  shutdown, including interrupted or partially initialized sessions and
  configured lifecycle and volume command hooks.
  [Monitoring tests](test/monitoring),
  [wire shutdown tests](test/application/receiver_hook_shutdown_test.rb), and
  capture of runtime statistics passed. Verify diagnostics and shutdown during
  real device use and the SCHED_FIFO latency benefit on an authorized host.
- [x] Existing configuration grammar, defaults, validation, rejected legacy
  options, exit codes, version reporting and dependency preflight.
  [Configuration tests](test/configuration),
  [application tests](test/application),
  [libconfig ABI test](test/native/lib_config_abi_test.rb) and the differential
  configuration fixtures passed on the local and target library ABIs.
- [ ] Companion shared-memory ABI, clock/control ports, resource conflicts,
  cleanup, startup and service restart behavior.
  [Companion lifecycle](test/timing/companion_runtime_test.rb),
  [SMI10 interoperability](test/timing/smi10_interoperability_test.rb),
  [reference companion comparison](test/timing/reference_companion_check.rb)
  and clean target tests passed. Verify actual timing service restart and
  sender reconnection with candidate service units.
- [ ] Debian and source installation, upgrade, service units, documentation,
  license notices and release automation.
  [Candidate package verification](tests/ruby_candidate_package_test.rb) and
  [CI job](.github/workflows/receiver.yml) cover staging, version, configuration,
  private runtime dependencies and installation/removal. Verify actual
  service use, in-place upgrade and rollback, then switch the release path.

### Real-device acceptance before cutover

Use the distinct Ruby candidate package and service units. Back up the
existing configuration and record the active receiver/companion services and
baseline playback on the same sender and output. Test one receiver at a time
against the running companion. Stop the existing receiver before starting
`shairport-2-ruby-candidate.service` as its audio user. For the companion
comparison, stop the running timing companion before enabling
`shairport-2-nqptp-ruby-candidate.service` and then restart the receiver.
Restore the preceding service pair after each run.

- Exercise receiver discovery, transient pairing, playback and reconnect from
  an iOS or macOS sender; test Apple Home add/remove and re-pair.
- Play real-time and buffered stereo, supported surround formats, pause/seek,
  local/sender volume changes, mute, software volume, and source interruption.
- Repeat on the native and Ruby companion, including restart and reconnection,
  and run a synchronized two-receiver playback test.
- Measure sync error, latency, underruns, CPU, RSS and shutdown during sustained
  playback and load. Compare against the recorded native baseline on the same
  devices. Record any untested hardware/codec combinations.
- Establish in-place installation and rollback with the same configuration
  after these acceptance checks pass, then switch the production entry points.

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

A four-run, paced 30-second wire benchmark on the development host compared
native and Ruby receivers using a private PipeWire/PulseAudio monitor, encrypted
RTSP negotiation, synthetic SMI10 clock samples, and packetized stereo ALAC
(44.1 kHz) or AAC (48 kHz). Initial paced AAC testing exposed repeated Ruby
resynchronization and silent intervals. The receiver now services its
PulseAudio mainloop independently of the playback worker and applies each
pending resynchronization at the reference packet-wait boundary. The
regressions are covered by [output integration](test/audio/pulse_output_integration_test.rb)
and [playback worker tests](test/audio/playback_worker_test.rb).

| Codec | Receiver | Active signal (s) | Interior near-silent 20 ms blocks | CPU (% of one core) | Mean RSS (KiB) | Peak sampled RSS (KiB) | Monitor onset after anchor (ms) |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| ALAC, 3,759 packets | C++ | 30.02 | 0 / 1,401 | 1.70 | 40,647 | 40,764 | 36.76 |
| ALAC, 3,759 packets | Ruby | 30.02 | 0 / 1,401 | 22.54 | 84,032 | 89,116 | 29.13 |
| AAC, 1,407 packets | C++ | 30.00 | 1 / 1,401 | 0.93 | 42,899 | 43,392 | 64.44 |
| AAC, 1,407 packets | Ruby | 30.02 | 1 / 1,402 | 15.94 | 84,017 | 92,852 | 30.31 |

ALAC reported no missing/late packets or resends in either receiver. Mean sync
errors across the three reporting intervals were +2.78, -1.50, +0.44 ms (C++)
and -2.29, +1.57, +0.98 ms (Ruby). AAC means were +4.94, -1.75, +0.39 ms (C++)
and -20.60, -0.79, +0.47 ms (Ruby). The monitor onset estimates include test
scheduling and recording latency. Raw logs and sampled measurements are in
`build/ruby-reference/performance/sustained/`. Continuity is comparable in this
synthetic workload. Ruby uses substantially more CPU and memory, and its first
AAC sync interval differs. Reproduce the workload with the
[benchmark launcher](test/performance/README.md):

```sh
test/performance/run-private.sh build/ruby-reference/pinned/shairport-2 \
  30 both build/ruby-reference/performance/repeat
```

The subsequent receiver optimization pass focused on PCM encoding,
allocation rates and PulseAudio servicing. PCM conversion keeps samples in a
flat array, packs complete sample batches, and avoids intermediate large
integers during gain, dither and interpolation. Signed clipping, quantization,
random-stream advancement, and byte order are covered by
[encoder tests](test/audio/pcm_encoder_test.rb) and
[playback sample tests](test/audio/playback_samples_test.rb) against the
previous full-precision calculations. The audio output queue avoids copies on
contiguous reads and writes. PulseAudio writes pass binary buffers directly to
the native copy operation, reuse latency result storage, and reduce polling
when playback is corked.

Two 20-second synthetic wire trials for each receiver version and codec on
CRuby 4.0.10 compared commit `421c6794` with the optimized interpreter. The
same workload and verbosity were used for both versions. Ranges below reflect
the two runs of each configuration.

| Codec | Version | CPU (% of one core) | Mean RSS (KiB) | Active signal (s) | Interior near-silent 20 ms blocks |
| --- | --- | ---: | ---: | ---: | ---: |
| ALAC | Previous | 23.46–24.11 | 80,620–82,839 | 20.02 | 0 / 901 |
| ALAC | Optimized | 12.50–13.10 | 71,290–72,135 | 20.02 | 0 / 901 |
| AAC | Previous | 15.66–15.96 | 81,137–81,485 | 20.00–20.02 | 0 / 900–901 |
| AAC | Optimized | 8.25–9.15 | 77,531–77,690 | 20.00 | 1 / 901 |

Ruby receiver CPU fell by approximately 46% for ALAC and 45% for AAC when
comparing the two-run means. The optimized receiver also reduced sampled RSS.
AAC's single near-silent capture block aligns with the source AAC fixture's
repetition seam, which is also present when FFmpeg decodes the fixture directly.
ALAC reported zero missing/late packets and resends in all four runs. These
tests measure software-sink continuity and do not establish physical
presentation timing. The recorded results and profiles are in
`build/ruby-performance/optimization/`.

Single additional 20-second trials evaluated both JIT implementations
available in the development host's CRuby 4.0.10. The same optimized code
and playback fixture were used in each mode.

| Codec | Ruby mode | CPU (% of one core) | Mean RSS (KiB) |
| --- | --- | ---: | ---: |
| ALAC | Interpreter, mean of two runs | 12.80 | 71,713 |
| ALAC | YJIT | 10.10 | 81,533 |
| ALAC | ZJIT | 11.75 | 97,957 |
| AAC | Interpreter, mean of two runs | 8.70 | 77,611 |
| AAC | YJIT | 6.70 | 86,155 |
| AAC | ZJIT | 8.25 | 102,265 |

YJIT reduced CPU by a further 21–23%, with an 11–14% RSS increase from the
optimized interpreter. ZJIT had a smaller CPU benefit and a 32–37% RSS
increase. The candidate private runtime includes optional YJIT, with the
interpreter as the default and experimental ZJIT disabled at build time.
The choice allows users to evaluate the observed CPU/memory tradeoff on
their hardware. Use the [benchmark mode selector](test/performance/README.md)
for paired interpreter and JIT measurements under real host loads.

An allocation-reduction pass on the timing paths retains the SMI10 memory
fences and validates both copies of the shared-memory clock sample on every
read. The reader reuses an immutable result when the validated bytes match
the previous sample. Signed clock arithmetic uses a fast path for differences
that fit in a signed 64-bit integer; the wraparound path handles larger
differences. Duplicate PTP origin calculations are also removed.

Two repeated interpreter microbenchmark runs on the development host compared
the optimized timing paths with commit `421c6794`:

| Timing operation | Previous (μs/op) | Optimized (μs/op) | Previous → optimized allocated objects/op |
| --- | ---: | ---: | ---: |
| Stable validated SMI10 read | 2.285–2.327 | 0.835–0.836 | 14 → 6 |
| Changed SMI10 publish/read | 3.648–3.658 | 2.969–3.055 | Unchanged |
| PTP Follow_Up processing | 2.992–3.072 | 2.566–2.617 | 23.77 → 15 |
| Common signed clock difference | 0.287–0.289 | 0.126–0.128 | 4.5 → 0 |

All 2,775 deterministic reference snapshots and bidirectional SMI10
interoperation checks passed. Two interleaved loopback comparisons produced
variable UDP send-to-capture latency, so the microbenchmark improvements do
not establish an end-to-end tail-latency bound. Reproduce the
[timing microbenchmark](test/performance/README.md#timing-microbenchmarks) with
`bundle exec ruby -Ilib test/performance/timing_benchmark.rb 100000`.

Acceptance tolerances, physical presentation error, CPU contention/network
loss, long runs, and multiroom behavior still require measurement with actual
devices.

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
