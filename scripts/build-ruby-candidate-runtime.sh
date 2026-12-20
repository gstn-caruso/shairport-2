#!/bin/sh
# Bootstrap the candidate's private Ruby without a system Ruby or version manager.
set -eu
if [ "$#" -ne 1 ]; then
  echo "Usage: $0 WORK_DIRECTORY" >&2
  exit 1
fi
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
version=$(cat "$source_dir/.ruby-version")
case "$version" in
  4.0.10) checksum=1537f7a6003c436546ecab6b48b6e7725a9af2328f45a8af7f42f41c5df90ab8 ;;
  *) echo "No verified source checksum for Ruby $version" >&2; exit 1 ;;
esac
mkdir -p "$1"
work=$(CDPATH= cd -- "$1" && pwd)
archive="$work/ruby-$version.tar.xz"
if [ ! -f "$archive" ]; then
  curl --fail --location --silent --show-error --retry 3 \
    "https://cache.ruby-lang.org/pub/ruby/${version%.*}/ruby-$version.tar.xz" -o "$archive"
fi
printf '%s  %s\n' "$checksum" "$archive" | sha256sum -c -
if [ -e "$work/ruby-$version" ] || [ -e "$work/runtime-root" ]; then
  echo 'Runtime build directory must be clean (the verified source archive may be reused).' >&2
  exit 1
fi
tar -xJf "$archive" -C "$work"
cd "$work/ruby-$version"
private_prefix=/usr/lib/shairport-2-ruby-candidate/runtime
./configure --prefix="$private_prefix" --enable-load-relative --disable-install-doc --disable-shared --enable-yjit --disable-zjit
make -j "${JOBS:-4}"
make install DESTDIR="$work/runtime-root"
# With load-relative enabled, CRuby installs directly under DESTDIR and
# derives its runtime prefix from the executable's installed location.
runtime="$work/runtime-root"
mkdir -p "$runtime/share/doc/ruby"
for license in COPYING BSDL LEGAL; do
  if [ -f "$license" ]; then cp "$license" "$runtime/share/doc/ruby/"; fi
done
# The Ubuntu build statically links Rust library code into the YJIT runtime.
if command -v dpkg-query >/dev/null 2>&1; then
  rust_libdir=$(rustc --print target-libdir)
  for library in "$rust_libdir"/libstd-*.rlib; do
    rust_package=$(dpkg-query -S "$library")
    cp "/usr/share/doc/${rust_package%%:*}/copyright" "$runtime/share/doc/ruby/RUST-LICENSES"
    break
  done
fi
"$runtime/bin/ruby" -v
"$runtime/bin/ruby" -ropenssl -rbundler -e 'puts "OpenSSL #{OpenSSL::OPENSSL_VERSION}; Bundler #{Bundler::VERSION}"'
env -u RUBYOPT -u RUBY_YJIT_ENABLE -u RUBY_ZJIT_ENABLE "$runtime/bin/ruby" -e 'abort "Expected interpreter with optional YJIT" unless defined?(RubyVM::YJIT) && !RubyVM::YJIT.enabled? && !defined?(RubyVM::ZJIT)'
env -u RUBYOPT -u RUBY_ZJIT_ENABLE RUBY_YJIT_ENABLE=1 "$runtime/bin/ruby" -e 'abort "Could not enable YJIT" unless RubyVM::YJIT.enabled?'
