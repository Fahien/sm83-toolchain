#!/usr/bin/env bash
# Unpacks the two tarballs of one host and compiles Zig functions to SM83 assembly.
#
# Usage: bash ci/smoke.sh <directory with the tarballs> <host>
set -euo pipefail

dist=$1
host=$2
work=$(mktemp -d "${TMPDIR:-/tmp}/sm83-smoke.XXXXXX")

mkdir "$work/llvm-sm83" "$work/zig-sm83"
tar -xJf "$dist/llvm-sm83-$host.tar.xz" -C "$work/llvm-sm83"
tar -xJf "$dist/zig-sm83-$host.tar.xz" -C "$work/zig-sm83"

cat > "$work/smoke.zig" <<'ZIG'
export fn add(a: u8, b: u8) u8 {
    return a +% b;
}

// The SM83 has no instruction for these, so llc calls runtime helpers.
// libsdcc, the SDCC library that GBDK ships, holds the first two.
export fn multiply(a: u16, b: u16) u16 {
    return a *% b;
}

export fn callTwice(function: *const fn () callconv(.c) void) void {
    function();
    function();
}

export fn divide(a: u8, b: u8) u8 {
    return a / b;
}
ZIG

"$work/zig-sm83/bin/zig" build-obj -target sm83-freestanding -O ReleaseFast \
    -fstrip -fllvm -fno-emit-bin \
    --zig-lib-dir "$work/zig-sm83/lib" \
    --cache-dir "$work/cache" --global-cache-dir "$work/global-cache" \
    --verbose-llvm-ir="$work/smoke.ll" "$work/smoke.zig"
"$work/llvm-sm83/bin/opt" -S -passes=globaldce "$work/smoke.ll" -o "$work/smoke.opt.ll"
"$work/llvm-sm83/bin/llc" -O1 -verify-machineinstrs -mtriple=sm83-unknown-none-sdcc \
    -z80-asm-format=sdasz80 -filetype=asm "$work/smoke.opt.ll" -o "$work/smoke.asm"

# A failed check prints the assembly, because the checks below print little.
trap 'cat "$work/smoke.asm" >&2' ERR

# The export names the stripped function, and its body is one SM83 add.
grep '^_add = L_smoke.add$' "$work/smoke.asm"
grep -q $'^\tadd\ta,e$' "$work/smoke.asm"

# The package holds the source of every helper that the code calls, except the libsdcc ones.
libsdcc_helpers=$'___sdcc_call_hl\n__mulint'
helpers=$(grep -oE $'\t(call|jp)\t__[a-z0-9_]+' "$work/smoke.asm" | cut -f3 | sort -u)
for helper in $libsdcc_helpers ___udivqi3; do
    grep -qx -- "$helper" <<< "$helpers"
done
for helper in $(grep -vxF -- "$libsdcc_helpers" <<< "$helpers"); do
    grep -x -- "$helper:" "$work"/llvm-sm83/lib/sm83/*.asm
done
rm -rf "$work"
