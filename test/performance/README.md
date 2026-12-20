# Synthetic receiver benchmark

Run the pinned C++ reference and Ruby receiver sequentially against identical
paced, encrypted AirPlay 2 streams. The benchmark uses a synthetic sender and
software sink on a single Linux machine.

Prerequisites are an executable reference receiver, the Ruby bundle and its
native accessors (`bundle exec rake native`), FFmpeg/ffprobe, PipeWire,
WirePlumber, pactl/parec, D-Bus, Avahi, and iproute2. Run from the repository
as a regular user with access to `sudo -n` and Linux namespaces:

```sh
test/performance/run-private.sh /path/to/reference/shairport-2 \
  30 both build/ruby-performance/run-1
```

The launcher creates separate network, mount and PID namespaces, a private
Avahi system bus, a synthetic NQPTP SMI10 shared-memory clock, and a
fresh private PipeWire server with a null sink for each run. It leaves the
system receiver, audio devices, Avahi and NQPTP services alone. The receiver
processes run as the invoking user. The output directory must be new or empty.

The third argument selects `alac`, `aac`, or `both`. Optional fifth and
sixth arguments select the implementation (`native`, `ruby`, or `both`,
default both) and diagnostic verbosity (default 1). Level 3 enables Ruby sync
decision tracing. The seventh argument selects the Ruby receiver's execution
mode (`interpreter`, `yjit`, or `zjit`, default interpreter). The benchmark
checks that the requested JIT is actually enabled in the receiver's Ruby
executable. The packet sender and reference receiver are unaffected by this
setting, and the Ruby result includes `ruby_mode` and `ruby_version`.
The Ubuntu candidate runtime is built with YJIT support and uses the
interpreter by default. ZJIT comparisons require a separate Ruby build with
experimental ZJIT support.

Compare interpreter and YJIT runs with the same duration, workload, and
verbosity:

```sh
test/performance/run-private.sh /path/to/reference/shairport-2 \
  30 both build/ruby-performance/interpreter ruby 1 interpreter
test/performance/run-private.sh /path/to/reference/shairport-2 \
  30 both build/ruby-performance/yjit ruby 1 yjit
```

Run a separate detailed Ruby-only trace:

```sh
test/performance/run-private.sh /path/to/reference/shairport-2 \
  12 both build/ruby-performance/trace ruby 3
```

Each receiver performs transient pairing, encrypted RTSP/event negotiation,
SETUP, and playback anchored to the same synthetic clock. Stereo ALAC uses
44.1 kHz realtime UDP. Stereo AAC uses 48 kHz buffered TCP. The sender paces
the same precomputed authenticated audio packets at the nominal frame rate,
with 1.5 seconds of initial lead and unique per-packet nonces.

Output includes receiver logs, raw stereo 48 kHz signed 16-bit monitor PCM and
`results.json`, with the following measurements:

- Receiver CPU seconds and percentage of one core, from process CPU ticks
  during packet sending. Sender and audio server CPU are excluded.
- Mean and maximum sampled receiver RSS, with samples taken every 0.5 seconds.
- PCM signal duration and near-silent 20 ms blocks in the interior of the
  captured signal span, using RMS below 100 as the threshold. The first and
  last second of that span are excluded from the interior count.
- First detected monitor signal relative to the synthetic presentation anchor,
  observed by polling the recording every 20 ms.
- Receiver playback statistics intervals, including synchronization error and
  queue occupancy, and Ruby resync/drop decisions in the separate verbose run.

The monitor is an indirect continuity and onset measurement that includes
the recording path's buffering, quantization and polling delay. Near-silent
blocks indicate potential dropouts in the captured PCM. CPU and RSS depend on
the host and diagnostic verbosity. Resync counts come from Ruby's verbose
decision trace. Real sender devices, real PTP networking, hardware output,
hardware underrun counters and extended playback require separate validation.

## Timing microbenchmarks

Measure the timing companion's clock-follow and signed clock arithmetic hot
paths, together with stable reads and changed publish/read cycles through
SMI10 shared memory:

```sh
bundle exec ruby -Ilib test/performance/timing_benchmark.rb 100000
```

The helper repeats each deterministic workload and reports elapsed microseconds
and allocated Ruby objects per operation. It creates and removes an isolated
SMI10 region. To compare implementations, run the same script with `-I`
pointing at the earlier version's `lib` directory, in the same Ruby execution
mode. Use the separate [reference companion check](../timing/reference_companion_check.rb)
with `--benchmark` for the companion's synthetic UDP send-to-capture latency.
