#!/usr/bin/env bash
#
# setup-deps.sh — 在用户态（无需 sudo）准备 Umbriel 的 loong64 构建依赖
#
# 做的事：
#   1. 用 apt-get download 把缺失的 -dev/-runtime deb 解包到 $DEPS_ROOT（不改系统）
#   2. 修复指向系统库的软链、重写 pkg-config 的 prefix、把 /usr/include 覆盖进
#      $DEPS_ROOT/usr/include（解决 xcb/randr.h 相对 include "xcb.h" 的问题）
#   3. 源码编译 libinput >= 1.29（默认 1.30.4）与 wlroots 0.20.x（默认 0.20.3）
#      安装到 $DEPS_ROOT/usr
#
# 平台：Deepin 25 / loong64（Debian trixie 系）
# 用法：loong64/scripts/setup-deps.sh
#
set -euo pipefail

BUILD_ROOT=${BUILD_ROOT:-"$HOME/build"}
DEPS_ROOT=${DEPS_ROOT:-"$BUILD_ROOT/deps"}
SRC_CACHE=${SRC_CACHE:-"$BUILD_ROOT/src-cache"}
LIBINPUT_VER=${LIBINPUT_VER:-1.30.4}
WLROOTS_VER=${WLROOTS_VER:-0.20.3}
MULTIARCH=${MULTIARCH:-$(gcc -print-multiarch 2>/dev/null || echo loongarch64-linux-gnu)}
SYS_LIBDIR=${SYS_LIBDIR:-"/usr/lib/$MULTIARCH"}
DEBS_DIR="$SRC_CACHE/debs"

info(){ echo "[*] $*"; }
ok(){ echo "[+] $*"; }
err(){ echo "[x] $*" >&2; }

PKG_DEBS=(
  libei-dev libeis-dev libeis1
  libxcb-randr0-dev libxcb-xkb-dev libx11-xcb-dev
  libxcb-errors-dev libxcb-errors0 libliftoff-dev libliftoff0
  libxcb-dri3-dev libxcb-present-dev libxcb-sync-dev
)

mkdir -p "$DEBS_DIR" "$DEPS_ROOT/pkgconfig" "$SRC_CACHE"

# ---------------- 1. 下载并解包 deb ----------------
for p in "${PKG_DEBS[@]}"; do
  if ! ls "$DEBS_DIR/${p}_"*.deb >/dev/null 2>&1; then
    info "apt-get download $p"
    ( cd "$DEBS_DIR" && apt-get download "$p" ) || { err "下载 $p 失败"; exit 1; }
  fi
done
for d in "$DEBS_DIR"/*.deb; do
  dpkg-deb -x "$d" "$DEPS_ROOT"
done
ok "deb 已解包到 $DEPS_ROOT"

# ---------------- 2. 修复软链 / pkg-config / 头文件覆盖层 ----------------
info "修复软链、重写 pkg-config、合并头文件覆盖层"
DEPS_ROOT="$DEPS_ROOT" SYS_LIBDIR="$SYS_LIBDIR" MULTIARCH="$MULTIARCH" python3 - <<'PY'
import os, pathlib, re
deps = pathlib.Path(os.environ['DEPS_ROOT'])
syslib = pathlib.Path(os.environ['SYS_LIBDIR'])
multi = os.environ['MULTIARCH']

# 2a. -dev 包里的 libfoo.so -> libfoo.so.N 软链目标通常来自 runtime 包；
#     目标在本前缀里找不到时，改指向系统 multiarch 目录。
libdir = deps/'usr'/'lib'/multi
if libdir.is_dir():
    for l in libdir.iterdir():
        if l.is_symlink() and not l.exists():
            tgt = syslib/os.readlink(l)
            if tgt.exists():
                l.unlink(); l.symlink_to(tgt)

# 2b. pkg-config prefix 从 /usr 改到 $DEPS_ROOT/usr
out = deps/'pkgconfig'; out.mkdir(parents=True, exist_ok=True)
for pc in list(deps.glob(f'usr/lib/{multi}/pkgconfig/*.pc')) + list(deps.glob('usr/share/pkgconfig/*.pc')):
    txt = pc.read_text()
    txt = re.sub(r'^prefix=/usr\s*$', f'prefix={deps}/usr', txt, flags=re.M)
    (out/pc.name).write_text(txt)

# 2c. 头文件覆盖层：只对前缀里已有的目录（xcb/ X11/ sys/ acl/ 等）做符号链接合并，
#     否则 xcb/randr.h 里的 #include "xcb.h" 找不到同目录的 xcb.h。
src = pathlib.Path('/usr/include'); dst = deps/'usr'/'include'
n = 0
for root, dirs, files in os.walk(src):
    rel = os.path.relpath(root, src)
    if rel != '.' and not (dst/rel).is_dir():
        continue
    for f in files:
        s = pathlib.Path(root)/f
        t = dst/rel/f if rel != '.' else dst/f
        if not os.path.lexists(t):
            t.symlink_to(s); n += 1
print(f'overlay: linked {n} system headers into {dst}')
PY

# ---------------- 3. 编译 libinput ----------------
export PKG_CONFIG_PATH="$DEPS_ROOT/pkgconfig:$DEPS_ROOT/usr/lib/$MULTIARCH/pkgconfig"
if [ ! -f "$DEPS_ROOT/usr/lib/$MULTIARCH/pkgconfig/libinput.pc" ]; then
  info "源码编译 libinput $LIBINPUT_VER"
  mkdir -p "$SRC_CACHE"
  cd "$SRC_CACHE"
  [ -f "libinput-$LIBINPUT_VER.tar.gz" ] || \
    curl -4 -fL --retry 5 -o "libinput-$LIBINPUT_VER.tar.gz" \
      "https://gitlab.freedesktop.org/libinput/libinput/-/archive/$LIBINPUT_VER/libinput-$LIBINPUT_VER.tar.gz"
  rm -rf "libinput-$LIBINPUT_VER" build-libinput
  tar -xzf "libinput-$LIBINPUT_VER.tar.gz"
  env -u CC -u CXX -u CFLAGS meson setup build-libinput "libinput-$LIBINPUT_VER" \
    --prefix="$DEPS_ROOT/usr" --libdir="lib/$MULTIARCH" --buildtype=release \
    -Ddocumentation=false -Dtests=false -Dlibwacom=true -Dmtdev=true >/dev/null
  meson compile -C build-libinput -j"$(nproc)" >/dev/null
  meson install -C build-libinput >/dev/null
  ok "libinput $LIBINPUT_VER 已安装到 $DEPS_ROOT/usr"
else
  ok "libinput.pc 已存在，跳过"
fi

# ---------------- 4. 编译 wlroots ----------------
export PKG_CONFIG_PATH="$DEPS_ROOT/pkgconfig:$DEPS_ROOT/usr/lib/$MULTIARCH/pkgconfig"
if [ ! -f "$DEPS_ROOT/usr/lib/$MULTIARCH/pkgconfig/wlroots-0.20.pc" ]; then
  info "源码编译 wlroots $WLROOTS_VER"
  cd "$SRC_CACHE"
  [ -f "wlroots-$WLROOTS_VER.tar.gz" ] || \
    curl -4 -fL --retry 5 -o "wlroots-$WLROOTS_VER.tar.gz" \
      "https://gitlab.freedesktop.org/wlroots/wlroots/-/archive/$WLROOTS_VER/wlroots-$WLROOTS_VER.tar.gz"
  rm -rf "wlroots-$WLROOTS_VER" build-wlroots
  tar -xzf "wlroots-$WLROOTS_VER.tar.gz"
  env -u CC -u CXX -u CFLAGS meson setup build-wlroots "wlroots-$WLROOTS_VER" \
    --prefix="$DEPS_ROOT/usr" --libdir="lib/$MULTIARCH" --buildtype=release \
    -Dexamples=false -Dxwayland=enabled -Dsession=enabled -Dlibliftoff=enabled \
    -Dcolor-management=auto -Dbackends=auto,drm,libinput,x11 \
    -Dc_link_args="-L$DEPS_ROOT/usr/lib/$MULTIARCH" >/dev/null
  meson compile -C build-wlroots -j"$(nproc)" >/dev/null
  meson install -C build-wlroots >/dev/null
  ok "wlroots $WLROOTS_VER 已安装到 $DEPS_ROOT/usr"
else
  ok "wlroots-0.20.pc 已存在，跳过"
fi

# ---------------- 5. 汇总 ----------------
echo
info "依赖就绪，版本："
for m in libeis-1.0 libinput wlroots-0.20 libliftoff xcb-randr xcb-xkb xcb-errors xcb-dri3 xcb-present; do
  printf '  %-14s %s\n' "$m" "$(pkg-config --modversion "$m" 2>/dev/null || echo MISSING)"
done
info "后续构建请设置："
echo "  export PKG_CONFIG_PATH=$DEPS_ROOT/pkgconfig:$DEPS_ROOT/usr/lib/$MULTIARCH/pkgconfig"
