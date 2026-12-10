#!/usr/bin/env bash
# build.sh -- build the live-XNU Nicotine kernel: a RAW arm64 Image that boots out of a running
# XNU on the 1st-gen HomePod and coexists with XNU's EL3 monitor (KPP). See README.md.
#
#   ./build.sh [NAME]            -> $OUT/Image-NAME.raw, System.map-NAME, config-NAME, check-NAME.txt
#
# Linux host (arm64 builds natively; x86_64 cross-compiles with aarch64-linux-gnu-). On a Mac, run it
# in an OrbStack Ubuntu machine:  orb -m kbuild bash <this file> NAME
# Environment (all optional):
#   OUT=<dir>         where results go                      (default: ./out next to this file)
#   WORK=<dir>        source + object trees                   (default: ~/livexnu-build)
#   LINUX_REPO=<url>  where to fetch the base commit from     (default: the tethered kit's own
#                     ../kernel/work/linux/.git if present, else github.com/HoolockLinux/linux)
# Base = the same HoolockLinux commit and linux-homepod.patch + config as the tethered kit in
# ../kernel, so the two kernels differ ONLY by 0001-homepod-kpp.patch and config.fragment.
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
KIT="$HERE/../kernel"
NAME="${1:-livexnu}"
LINUX_REV=ed8528f482a526371e59711645794c91fafb2b42
if [ -z "${LINUX_REPO:-}" ]; then
  if [ -d "$KIT/work/linux/.git" ]; then LINUX_REPO="file://$KIT/work/linux"
  else LINUX_REPO=https://github.com/HoolockLinux/linux; fi
fi
WORK="${WORK:-$HOME/livexnu-build}"; SRC="$WORK/linux"; OBJ="$WORK/obj"
OUT="${OUT:-$HERE/out}"; mkdir -p "$OUT" "$WORK"
CROSS=""; [ "$(uname -m)" = aarch64 ] || CROSS=aarch64-linux-gnu-
echo "== livexnu kernel $NAME  $(date)  $(uname -m)  $(nproc) cpus  base $LINUX_REV from $LINUX_REPO"

need=""
for p in build-essential flex bison bc libssl-dev libelf-dev git cpio kmod python3; do
  dpkg -s "$p" >/dev/null 2>&1 || need="$need $p"
done
[ -n "$CROSS" ] && { dpkg -s gcc-aarch64-linux-gnu >/dev/null 2>&1 || need="$need gcc-aarch64-linux-gnu"; }
if [ -n "$need" ] && command -v apt-get >/dev/null; then
  echo "== installing:$need"; sudo apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $need
fi

git config --global --get-all safe.directory 2>/dev/null | grep -qx '\*' \
  || git config --global --add safe.directory '*'
if ! git -C "$SRC" cat-file -e "$LINUX_REV^{commit}" 2>/dev/null; then
  echo "== fetching $LINUX_REV (first run only)"
  mkdir -p "$SRC"; git -C "$SRC" init -q
  git -C "$SRC" fetch -q --depth 1 "$LINUX_REPO" "$LINUX_REV"
fi
git -C "$SRC" checkout -q -f "$LINUX_REV"
git -C "$SRC" clean -q -fd
[ "$(git -C "$SRC" rev-parse HEAD)" = "$LINUX_REV" ] || { echo "!! wrong base"; exit 1; }

echo "== patches"
git -C "$SRC" apply --whitespace=nowarn "$KIT/linux-homepod.patch";     echo "   ../kernel/linux-homepod.patch"
git -C "$SRC" apply --whitespace=nowarn "$HERE/0001-homepod-kpp.patch"; echo "   0001-homepod-kpp.patch"

mkdir -p "$OBJ"
cp "$KIT/config" "$OBJ/.config"
echo "== config.fragment"
while IFS= read -r l; do
  case "$l" in
    CONFIG_*=y)                o="${l%%=*}"; "$SRC/scripts/config" --file "$OBJ/.config" -e "${o#CONFIG_}"; echo "   +${o#CONFIG_}" ;;
    "# CONFIG_"*" is not set") o="${l#\# }"; o="${o%% *}"; "$SRC/scripts/config" --file "$OBJ/.config" -d "${o#CONFIG_}"; echo "   -${o#CONFIG_}" ;;
  esac
done < "$HERE/config.fragment"
make -s -C "$SRC" O="$OBJ" ARCH=arm64 CROSS_COMPILE="$CROSS" olddefconfig
grep -E '^CONFIG_(ARM64_VA_BITS|PGTABLE_LEVELS)=' "$OBJ/.config" | sed 's/^/   /'
grep -qx 'CONFIG_ARM64_VA_BITS=39' "$OBJ/.config" || { echo "!! VA_BITS is not 39 (README: why it must be)"; exit 1; }

echo "== make Image dtbs  (full log: $OUT/make-$NAME.log)"
set +e
make -C "$SRC" O="$OBJ" ARCH=arm64 CROSS_COMPILE="$CROSS" -j"$(nproc)" Image dtbs > "$OUT/make-$NAME.log" 2>&1
rc=$?
set -e
grep -nE 'error|warning:' "$OUT/make-$NAME.log" | grep -vE 'dtc|\.dts' | head -40 || true
if [ $rc -ne 0 ]; then echo "!! make failed (rc=$rc); last lines:"; tail -30 "$OUT/make-$NAME.log"; exit $rc; fi

cp "$OBJ/arch/arm64/boot/Image" "$OUT/Image-$NAME.raw"
cp "$OBJ/System.map" "$OUT/System.map-$NAME"
cp "$OBJ/.config" "$OUT/config-$NAME"
DTB="$OBJ/arch/arm64/boot/dts/apple/t7000-b238a.dtb"; [ -f "$DTB" ] && cp "$DTB" "$OUT/t7000-b238a-$NAME.dtb"
python3 "$HERE/check_image.py" "$OUT/Image-$NAME.raw" "$OUT/System.map-$NAME" | tee "$OUT/check-$NAME.txt"
grep -q 'needing review: 0$' "$OUT/check-$NAME.txt" || { echo "!! CPACR access outside the shim -- KPP would punish it"; exit 1; }
echo "== DONE  $OUT/Image-$NAME.raw  $(stat -c %s "$OUT/Image-$NAME.raw") bytes  $(sha256sum "$OUT/Image-$NAME.raw" | cut -c1-16)"
