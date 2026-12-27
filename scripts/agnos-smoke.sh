#!/usr/bin/env bash
# agnos-smoke.sh — run dist/szal-mcp.cyr on the real agnos kernel under QEMU (szal 2.3.3+).
#
#   scripts/agnos-smoke.sh [agnos-checkout]        default ../agnos
#
# CI only COMPILES the bundle for agnos (tests/szal_consumer_bundle.tcyr --agnos): an agnos binary
# does not run on Linux. This boots it. It builds tests/agnos/szal_agnos.cyr (the driver) and
# tests/agnos/szal_agnos_child.cyr (what its szal_exec runs) with `cyrius build --agnos`, seeds them
# as /bin/agnsh and /bin/szhelper on a PLAIN agnos kernel, boots it with agnos's own ring-3 harness
# (scripts/smoke/lib/ring3-seed.sh — kybernet runs /bin/agnsh time-sliced, so spawned children really
# run beside it) and gates on the driver's lines: every SZX-OK below, SZX-DONE with fail=0, SZX-EXIT 0,
# kybernet seeing the driver exit, and no SZX-FAIL, fault, #GP, #PF or PANIC.
#
# The agnos checkout is only READ. The kernel comes from AGNOS_KERNEL (a prebuilt one) or is built
# from a temporary copy of the checkout, so its build/ is never touched; that build reads kashi and
# rekha from KASHI_DIR / REKHA_DIR, default the checkout's siblings.
# Needs: qemu-system-x86_64, OVMF, parted, mtools, sgdisk, mkfs.ext2, rsync, a built gnoboot
# (GNOBOOT_ROOT, default the checkout's sibling). KVM is used when /dev/kvm is writable.
# Exit: 0 PASS · 1 FAIL (or a missing prerequisite: nothing was measured) · 2 VOID (the firmware never
# handed off to the kernel — infrastructure, not szal).
set -u

SZAL="$(cd "$(dirname "$0")/.." && pwd)"
AGNOS="$(cd "${1:-$SZAL/../agnos}" 2>/dev/null && pwd)" \
    || { echo "ERROR: no agnos checkout at ${1:-$SZAL/../agnos} — nothing was measured"; exit 1; }
[ -f "$AGNOS/scripts/smoke/lib/ring3-seed.sh" ] \
    || { echo "ERROR: $AGNOS has no scripts/smoke/lib/ring3-seed.sh — nothing was measured"; exit 1; }
SIB="$(dirname "$AGNOS")"
export GNOBOOT_ROOT="${GNOBOOT_ROOT:-$SIB/gnoboot}"

ROOT="$AGNOS"   # the harness reads ROOT
# shellcheck disable=SC1091
. "$AGNOS/scripts/smoke/lib/qemu-dwell.sh"
# shellcheck disable=SC1091
. "$AGNOS/scripts/smoke/lib/ring3-seed.sh"
ring3_seed_init || exit 1
command -v rsync >/dev/null 2>&1 || { echo "ERROR: rsync not found — nothing was measured"; exit 1; }

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/seed/bin" "$WORK/seed/etc"

echo "== build the driver and its child (--agnos)"
cd "$SZAL"
mkdir -p build
cyrius build --no-deps --agnos tests/agnos/szal_agnos.cyr build/szal_agnos > "$WORK/build.log" 2>&1 \
    && cyrius build --no-deps --agnos tests/agnos/szal_agnos_child.cyr build/szal_agnos_child >> "$WORK/build.log" 2>&1 \
    || { cat "$WORK/build.log"; echo "ERROR: the agnos build failed"; exit 1; }
cp build/szal_agnos "$WORK/seed/bin/agnsh"
cp build/szal_agnos_child "$WORK/seed/bin/szhelper"
printf 'szal-agnos\n' > "$WORK/seed/etc/hostname"

if [ -n "${AGNOS_KERNEL:-}" ]; then
    KERNEL="$AGNOS_KERNEL"
    echo "== kernel: $KERNEL (prebuilt)"
else
    echo "== kernel: a PLAIN build of $AGNOS (agnos $(cat "$AGNOS/VERSION")), in a temporary copy"
    rsync -a --exclude build "$AGNOS/" "$WORK/agnos/"
    ( cd "$WORK/agnos" && KASHI_DIR="${KASHI_DIR:-$SIB/kashi}" REKHA_DIR="${REKHA_DIR:-$SIB/rekha}" \
        sh scripts/build.sh ) > "$WORK/kernel.log" 2>&1 \
        || { tail -20 "$WORK/kernel.log"; echo "ERROR: the kernel build failed"; exit 1; }
    KERNEL="$WORK/agnos/build/agnos"
fi
ring3_seed_image "$WORK/X.img" "$KERNEL" "$WORK/seed" "AGNOS-SZAL" || { echo "ERROR: the image"; exit 1; }

if [ -w /dev/kvm ]; then export R3_ACCEL="-enable-kvm -cpu host"; fi
echo "== boot (${R3_ACCEL:--cpu max})"
LOG="$WORK/boot.log"
ring3_seed_boot "$WORK/X.img" "$LOG" "SZX-EXIT 0" "${QEMU_TIMEOUT:-240}" "$WORK"
if [ $? -eq 2 ]; then echo "agnos-smoke: VOID — the firmware never handed off"; exit 2; fi
strings "$LOG" | grep -E "AGNOS kernel v|SZX-|kybernet: (exec|shell|emergency)" | sed 's/^/    /'

pass=0; fail=0
ok()   { pass=$((pass + 1)); }
bad()  { echo "  FAIL: $1"; fail=$((fail + 1)); }
want() { if strings "$LOG" | grep -qF -- "$1"; then ok; else bad "missing: $1"; fi; }
deny() { if strings "$LOG" | grep -qE -- "$1"; then bad "$2"; else ok; fi; }
for c in register tools-54 exec-runs exec-exit-code exec-stdout-argv exec-stderr exec-success-false \
         exec-success-true exec-both-pipes-past-the-ring exec-not-found exec-path-refused exec-stdin-eof \
         exec-17-args-refused exec-after-refusal exec-timeout exec-timeout-in-time exec-timeout-output \
         exec-timeout-closed exec-after-timeout exec-timeout-max math-nesting which-found which-missing \
         which-path-form pid system-info cwd-root root-refuses cwd-etc file-read file-read-outside \
         file-read-nul sha256-file file-stat exists-dir exists-absent file-write file-append dir-list \
         dir-list-refused exec-cwd exec-cwd-back exec-cwd-gone exec-after-cwd-gone exec-cwd-outside \
         exec-home-gone uuid; do
    want "SZX-OK $c "
done
if strings "$LOG" | grep -qE "SZX-DONE pass=[0-9]+ fail=0"; then ok; else bad "SZX-DONE with fail=0"; fi
want "SZH-OUT argc=4 [own-child]"
want "SZX-EXIT 0"
want "kybernet: shell exited"
deny "SZX-FAIL" "a SZX-FAIL line"
deny "fault: pid=|#GP|#PF|PANIC" "a fault, #GP, #PF or PANIC line"

echo ""
if [ "$fail" -ne 0 ]; then echo "agnos-smoke: FAIL ($pass passed, $fail failed)"; exit 1; fi
echo "agnos-smoke: PASS ($pass gates) — dist/szal-mcp.cyr serves on agnos $(cat "$AGNOS/VERSION")"
exit 0
