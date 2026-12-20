# shairport-2

[![CI](https://github.com/gstn-caruso/shairport-2/actions/workflows/receiver.yml/badge.svg)](https://github.com/gstn-caruso/shairport-2/actions/workflows/receiver.yml)
[![Release](https://img.shields.io/github/v/release/gstn-caruso/shairport-2)](https://github.com/gstn-caruso/shairport-2/releases)
[![License](https://img.shields.io/badge/license-MIT%20%2B%20GPLv2-blue)](LICENSES)

An open-source AirPlay 2 audio receiver for Linux. Select it on your AirPlay
device to play through your Linux machine's speakers.

Supports realtime and buffered playback, encrypted pairing, sender-controlled
volume, and ALAC/AAC stereo and surround streams. Requires PulseAudio or
PipeWire's `pipewire-pulse`, Avahi, and the bundled NQPTP timing companion.
AirPlay 1 and other audio backends are unsupported.

## Install

[Releases](https://github.com/gstn-caruso/shairport-2/releases) provide Ubuntu
26.04 amd64 Debian packages and checksums. Download a package, then install it:

```sh
sudo apt install ./shairport-2_*.deb
```

Packages include the receiver, timing companion, service units, manual and
sample configuration. Services are not started automatically. For other Linux
distributions, build from source.

### Build from source

Requires CMake 4.2+, Ninja, Clang 23.1.3 with matching `clang-scan-deps`,
libstdc++ 15 and GoogleTest 1.17+. From the repository root:

```sh
sudo apt-get install cmake ninja-build g++-15 g++ python3
asdf plugin add clang https://github.com/higebu/asdf-llvm.git
git -C "${ASDF_DATA_DIR:-$HOME/.asdf}/plugins/clang" checkout b7b8dd389c790237145e7436f1cd85b49611e37e
asdf install clang
asdf reshim clang
sudo apt-get install pkg-config libgtest-dev libpopt-dev libconfig-dev libpulse-dev libavahi-client-dev libssl-dev libplist-dev libplist-utils libsodium-dev libgcrypt20-dev uuid-dev libavutil-dev libavcodec-dev libavformat-dev libswresample-dev xxd
cmake -S . -B build/cmake -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE=cmake/clang-toolchain.cmake \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_SYSCONFDIR=/etc
cmake --build build/cmake --parallel 2
ctest --test-dir build/cmake --no-tests=error --output-on-failure
DESTDIR="$PWD/build/cmake/stage" cmake --install build/cmake
```

The asdf plugin builds LLVM from source. Use a fresh build directory after
moving a checkout, and remove stale source-tree `config.h` before configuring.
`-DBUILD_TESTING=OFF` skips GoogleTest. Inspect the staged files, then install:

```sh
sudo cmake --install build/cmake
```

Source installs default to `/usr/local/bin`; packages use `/usr/bin`. See the
[CI workflow](.github/workflows/receiver.yml) for Debian packaging and sanitizer
build commands.

## Configure and play

Create a configuration without overwriting an existing one:

```sh
sudo cp --no-clobber /etc/shairport-2.conf.sample /etc/shairport-2.conf
```

Edit `/etc/shairport-2.conf`: set `general.name` for the advertised name and,
optionally, `pulseaudio.server` and `pulseaudio.sink` for the audio destination.
AirPlay uses the selected sink's master volume at unity playback gain by
default. Local volume and mute changes are reported to the connected AirPlay 2
sender on the 0–100% slider scale. Set `pulseaudio.sync_master_volume = "no"`
to use independent software volume and its configured volume range, maximum,
profile and default level. `general.ignore_volume_control = "yes"` disables
volume control.
See the [sample configuration](scripts/shairport-2.conf) and
[manual](man/shairport-2.1) for supported settings and CLI options.

Ensure Avahi and the audio user's PulseAudio-compatible session are running,
then validate the configuration and start the services:

```sh
shairport-2 --check-config --config /etc/shairport-2.conf
sudo systemctl daemon-reload
sudo systemctl enable --now shairport-2-nqptp
systemctl --user daemon-reload
systemctl --user enable --now shairport-2
```

The receiver runs as a **user service** in the audio user's session; the timing
companion runs as a system service. Select the receiver in your device's AirPlay
output picker and start playback.

Restart with `systemctl --user restart shairport-2` after configuration changes
or **every timing companion restart**. Run only one timing companion: instances
share UDP 319/320, loopback UDP 9000 and `/nqptp` shared memory. After an unclean
shutdown, confirm all owners have stopped before removing stale `/dev/shm/nqptp`.

For source installs, `./user-service-install.sh --dry-run` previews user-service
setup; run it without `--dry-run` to install and start the receiver. Run as the
audio user, after starting Avahi and the companion. Adjust the script's binary
path if you changed the installation prefix.

### Upgrading from shairport-sync

Stop old `shairport-sync`, `shairport-sync-nqptp` and standalone `nqptp` services
and processes. Back up the old configuration and adapt it to the current sample
at `/etc/shairport-2.conf`; the old file is not loaded automatically. Keep the
receiver name and device id stable, and update custom units and executable paths.
Remove the old package without purging its configuration before installing this
one. Validate the configuration, start the companion before the receiver, and
check playback and pairing. Pairing records are in-memory.

## Troubleshooting

```sh
journalctl --user -u shairport-2 --since '30 minutes ago' --no-pager
sudo journalctl -u shairport-2-nqptp --since '30 minutes ago' --no-pager
```

| Problem | Check |
| --- | --- |
| Startup fails | Validate configuration and inspect the companion journal for timing conflicts. |
| Receiver not listed | Check Avahi, Bonjour multicast and network isolation. RTSP defaults to TCP 7000; session UDP ports start at 6001. |
| Connected but silent | Run `pactl info` and `pactl list short sinks` as the audio user; check sink, volume and `pipewire-pulse`. |
| Dropouts | Check packet loss, clock availability and output latency. Enable `diagnostics.statistics = "yes"`. |
| Home pairing fails | Keep name/device id stable; try Home → Add Accessory → More Options. |

For more detail, set `diagnostics.log_verbosity = 1` and restart. Inspect logs
before sharing: higher verbosity can include protocol content. Report versions,
network setup, stream format, reproduction steps and relevant logs.

## Development

Production C++26 code lives in `src/`, tests in `tests/`, the timing companion in
`companion/nqptp/`, and the embedded pairing library in `pair_ap/`.

The [Ruby migration](RUBY_MIGRATION.md) uses Ruby 4.0.10, Bundler, Minitest and
Rake. Migrated code lives in `lib/` and its tests in `test/`. From the repository
root, with the pinned Ruby installed, run the Ruby suite. The migration uses
libconfig (SONAME `libconfig.so.15` or `libconfig.so.11`), libplist, PulseAudio, FFmpeg, Avahi via
D-Bus, and Linux shared memory/libatomic. The native ABI and audio tests require
matching development headers, `pkg-config`, a C compiler (`cc`), and the
`ffmpeg`/`ffprobe` commands.

```sh
bundle install
bundle exec rake native
bundle exec rake test
bundle exec bin/shairport-2 --version
bundle exec bin/shairport-2 --check-config --config scripts/shairport-2.conf
```

The Ruby candidate receiver and companion entry points live in `bin/`.
Use isolated ports, service names, sinks and shared-memory objects when testing
alongside the reference. The FFmpeg native accessor is built locally by the
`native` task. Both C++ and Ruby implementations are retained during parity verification.
The production service and package entry points still use C++.

### Ruby candidate package

The [candidate CI job](.github/workflows/receiver.yml) builds an isolated Ubuntu
26.04 amd64 package with the pinned private Ruby runtime, locked gems and the
native accessor. It publishes a separate `shairport-2-ruby-candidate` artifact for
parity testing. To build the same artifact on Ubuntu with the job's build
and integration dependencies installed (including `rustc` for YJIT):

```sh
JOBS=2 scripts/build-ruby-candidate-runtime.sh build/ruby-candidate/runtime-build
runtime="$PWD/build/ruby-candidate/runtime-build/runtime-root"
PATH="$runtime/bin:$PATH" BUNDLE_FROZEN=true ruby -S bundle install
PATH="$runtime/bin:$PATH" ruby -S bundle exec rake native
export SOURCE_DATE_EPOCH=$(git show -s --format=%ct HEAD)
"$runtime/bin/ruby" scripts/package-ruby-candidate.rb --runtime "$runtime" \
  --stage build/ruby-candidate/stage --deb build/ruby-candidate/packages
"$runtime/bin/ruby" tests/ruby_candidate_package_test.rb \
  --root build/ruby-candidate/stage \
  --package "build/ruby-candidate/packages/shairport-2-ruby-candidate_$(cat VERSION)_amd64.deb"
```

The candidate package provides `shairport-2-ruby-candidate` and
`shairport-2-nqptp-ruby-candidate`, dedicated system and user service units and
`/etc/shairport-2-ruby-candidate.conf.sample`. It uses the existing receiver
configuration at `/etc/shairport-2.conf` and installation leaves that file
intact. Services require explicit activation. Stop the existing receiver and
companion before starting the candidate pair, since both use the same timing
ports and SMI10 shared memory.

The private Ruby runtime supports optional YJIT compilation and uses the
interpreter by default. On the development host, YJIT reduced receiver CPU
by a further 21–23% against the optimized interpreter, with an 11–14%
increase in sampled mean RSS in the 20-second synthetic playback benchmark.
For a running candidate receiver, use `systemctl --user edit
shairport-2-ruby-candidate.service` and add this service override to opt in:

```ini
[Service]
Environment=RUBY_YJIT_ENABLE=1
```

Restart the candidate receiver to apply the change. Set the environment value
to `0` to return to the interpreter. For a command-line start, pass
`RUBY_YJIT_ENABLE=1` in the receiver's environment. Rust is required to build
the private runtime; the installed candidate contains the compiled YJIT.
See the [performance benchmarks](test/performance/README.md) and migration
plan for workload details and remaining device measurements.

For a source candidate installation, stage the `/usr/local` prefix and inspect
the resulting files before copying them into that prefix:

```sh
"$runtime/bin/ruby" scripts/package-ruby-candidate.rb --runtime "$runtime" \
  --stage build/ruby-candidate/source-stage --prefix /usr/local
```

Use `--offline` when the runtime gems are cached. The staged tree contains the
candidate commands, libraries and service files. The source installer
`./user-service-install.sh --ruby-candidate --dry-run` previews user-service
setup after the staged files are installed.

CI runs Release, ASan+UBSan and TSan on AMD64, including installation and package
checks. Real-device playback, Home pairing and multiroom synchronization need
manual validation. Re-pairing during active IO and cooperative shutdown remain
limitations.

Use English and Conventional Commits. Open small PRs with verification evidence.
Release automation manages versions, [changelogs](CHANGELOG.md) and artifacts;
do not increment versions manually.

## License

See [LICENSES](LICENSES), [COPYING](COPYING), source notices and
[timing companion provenance](companion/nqptp/PROVENANCE.md).
