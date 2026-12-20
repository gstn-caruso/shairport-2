#!/usr/bin/env bash
# Run only synthetic receivers and an isolated software audio sink.
set -euo pipefail
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
repo=$(cd -- "$script_dir/../.." && pwd)

if [[ ${1:-} != --inside ]]; then
  if (( $# < 4 || $# > 7 || EUID == 0 )); then
    echo "Run as a regular user: $0 REFERENCE_BINARY DURATION_SECONDS alac|aac|both OUTPUT_DIRECTORY [native|ruby|both] [VERBOSITY] [interpreter|yjit|zjit]" >&2
    exit 2
  fi
  reference=$(realpath -m -- "$1")
  output=$(realpath -m -- "$4")
  original_net=$(readlink /proc/self/ns/net)
  original_mount=$(readlink /proc/self/ns/mnt)
  exec sudo -n unshare --mount --net --pid --fork --mount-proc bash "$script_dir/run-private.sh" \
    --inside "$(id -un)" "$PATH" "$original_net" "$original_mount" \
    "$reference" "$2" "$3" "$output" "${5:-both}" "${6:-1}" "${7:-interpreter}"
fi

# Never replace the host's shared-memory or runtime directories.
if (( EUID != 0 || $$ != 1 || $# != 12 )) ||
   [[ $(readlink /proc/self/ns/net) == "$4" || $(readlink /proc/self/ns/mnt) == "$5" ]]; then
  echo "A private mount, network and PID namespace is required" >&2
  exit 2
fi
test_user=$2
test_path=$3
shift 5

mount --make-rprivate /
mount -t tmpfs -o mode=1777 tmpfs /dev/shm
mount -t tmpfs -o mode=755 tmpfs /run
mkdir -p /run/dbus /run/avahi-daemon
ip link set lo up
ip link add benchmark0 type veth peer name benchmark1
ip addr add 192.0.2.1/30 dev benchmark0
ip link set benchmark0 up
ip link set benchmark1 up

export DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket
dbus-daemon --system --nofork --nopidfile --address="$DBUS_SYSTEM_BUS_ADDRESS" >/run/dbus.log 2>&1 &
dbus_pid=$!

cleanup() {
  if [[ -n ${avahi_pid:-} ]]; then
    kill "$avahi_pid" 2>/dev/null || true
    wait "$avahi_pid" || true
  fi
  kill "$dbus_pid" 2>/dev/null || true
  wait "$dbus_pid" || true
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for _ in {1..50}; do
  [[ -S /run/dbus/system_bus_socket ]] && break
  sleep 0.1
done
if [[ ! -S /run/dbus/system_bus_socket ]]; then
  cat /run/dbus.log >&2
  exit 1
fi
avahi-daemon --no-drop-root --no-chroot --no-rlimits >/run/avahi.log 2>&1 &
avahi_pid=$!
for _ in {1..50}; do
  [[ -S /run/avahi-daemon/socket ]] && break
  sleep 0.1
done
if [[ ! -S /run/avahi-daemon/socket ]]; then
  cat /run/avahi.log >&2
  exit 1
fi

cd "$repo"
runuser -u "$test_user" -- env PATH="$test_path" DBUS_SYSTEM_BUS_ADDRESS="$DBUS_SYSTEM_BUS_ADDRESS" \
  SHAIRPORT2_PRIVATE_BENCHMARK=1 bundle exec ruby -Ilib test/performance/receiver_benchmark.rb "$@"
