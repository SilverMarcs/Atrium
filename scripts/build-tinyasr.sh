#!/bin/bash
# Rebuild the host-only archive and C header with Rust 1.98.0 and Xcode.
# rustup target add aarch64-apple-darwin x86_64-apple-darwin
set -euo pipefail
vendor="$(cd "$(dirname "$0")/../Vendor/TinyASR" && pwd)"
revision=c2e03f26442ab2e4b9e14c3919a85eede2f86d84
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
# Upstream also keeps more than a gigabyte of models in Git.
git init -q
git remote add origin https://github.com/dkaraush/tinyasr.git
git fetch --depth=1 --filter=blob:none origin "$revision"
git checkout "$revision" -- src include
for arch in aarch64 x86_64; do
    rustc --target "$arch-apple-darwin" --edition=2024 --crate-type staticlib \
        --crate-name tinyasr --cfg 'feature="std"' --cfg 'feature="c-api"' \
        -Cpanic=abort -Clto=fat -Ccodegen-units=1 -Copt-level=3 src/lib.rs -o "$arch.a"
    # Fat LTO emits the complete runtime in one object. Leave out unused
    # compiler builtins and verify that each slice links independently.
    ar -x "$arch.a" "$(ar -t "$arch.a" | grep 'tinyasr.*rcgu.o$')"
    strip -S "$arch".tinyasr.*.o
    clang -arch "${arch/aarch64/arm64}" -dynamiclib "$arch".tinyasr.*.o -o check.dylib
done
xcrun libtool -static -D -o "$vendor/libtinyasr.a" *.tinyasr.*.o
cp include/tinyasr.h "$vendor/"
