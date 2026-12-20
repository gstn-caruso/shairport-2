#!/bin/sh
set -eu
dry_run=no
candidate=no
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) dry_run=yes ;;
    --ruby-candidate) candidate=yes ;;
    -h|--help) echo "Usage: $0 [--dry-run] [--ruby-candidate]"; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done
if [ "$(id -u)" -eq 0 ]; then
  echo 'Run this installer as the user who owns the PulseAudio session.' >&2
  exit 1
fi
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
unit_dir=${XDG_CONFIG_HOME:-$HOME/.config}/systemd/user
unit_name=shairport-2.service
unit_source="$source_dir/scripts/shairport-2.user.service"
if [ "$candidate" = yes ]; then
  unit_name=shairport-2-ruby-candidate.service
  unit_source="/usr/local/lib/systemd/user/$unit_name"
  if [ ! -f "$unit_source" ]; then
    unit_source="/usr/lib/systemd/user/$unit_name"
  fi
fi
if [ "$dry_run" = yes ]; then
  echo "Install $unit_source as $unit_dir/$unit_name"
  echo 'Reload and enable the systemd user service. NQPTP and Avahi must already be running.'
  exit 0
fi
if [ ! -f "$unit_source" ]; then
  echo "Service unit is missing: $unit_source" >&2
  exit 1
fi
install -d "$unit_dir"
install -m 0644 "$unit_source" "$unit_dir/$unit_name"
systemctl --user daemon-reload
systemctl --user enable --now "$unit_name"
