#!/usr/bin/env bash
#
# track-upstream.sh — 追踪 umbriel 上游更新，并重编重打包为独立 deb
# 平台：Deepin 25 / loong64 (LoongArch)，工具链 gcc-14.4.0
#
# 子命令：
#   check    拉取上游、报告当前/上游 commit 与新提交数（不改任何文件，安全）
#   update   将源码切到上游最新（detached HEAD，强制覆盖本地改动）
#   rebuild  重编 + 重新打包 umbriel deb（打包私有运行时、剔除 gcc-14 依赖）
#   sync     update + rebuild 一步到位
#
# 默认（无参数）等同 check。
#
# 所有路径都可用环境变量覆盖，便于换机复用：
#   BUILD_ROOT      构建根目录              默认 $HOME/build
#   UMBRIEL_DIR     umbriel 源码目录        默认 $BUILD_ROOT/umbriel
#   GCC_DIR         gcc-14.4.0 安装前缀     默认 /opt/gcc-14.4.0
#   DEPS_ROOT       用户态依赖前缀          默认 $BUILD_ROOT/deps（由 setup-deps.sh 生成）
#   DEB_OUT         deb 输出 / 暂存目录      默认 $BUILD_ROOT/deb-umbriel
#   UMBRIEL_REMOTE  追踪的远端名            默认 origin
#   UMBRIEL_BRANCH  上游分支名              默认 main
#   BUILD_REV       本地修订号              默认 1
#
set -euo pipefail

BUILD_ROOT=${BUILD_ROOT:-"$HOME/build"}
UMBRIEL_DIR=${UMBRIEL_DIR:-"$BUILD_ROOT/umbriel"}
GCC_DIR=${GCC_DIR:-/opt/gcc-14.4.0}
DEPS_ROOT=${DEPS_ROOT:-"$BUILD_ROOT/deps"}
DEB_OUT=${DEB_OUT:-"$BUILD_ROOT/deb-umbriel"}
UMBRIEL_REMOTE=${UMBRIEL_REMOTE:-origin}
UMBRIEL_BRANCH=${UMBRIEL_BRANCH:-main}
BUILD_REV=${BUILD_REV:-1}
MULTIARCH=${MULTIARCH:-$(gcc -print-multiarch 2>/dev/null || echo loongarch64-linux-gnu)}
# 私有运行时目录（同时烤入 RUNPATH）
PRIV_LIBDIR=/usr/lib/umbriel

if [ -t 1 ]; then
  C_R=$'\033[31m'; C_G=$'\033[32m'; C_Y=$'\033[33m'; C_B=$'\033[34m'; C_RST=$'\033[0m'
else C_R=; C_G=; C_Y=; C_B=; C_RST=; fi
info(){ echo "${C_B}[*]${C_RST} $*"; }
ok(){ echo "${C_G}[+]${C_RST} $*"; }
warn(){ echo "${C_Y}[!]${C_RST} $*"; }
err(){ echo "${C_R}[x]${C_RST} $*" >&2; }

# ---------------- 前置检查 ----------------
check_prereqs(){
  local miss=0
  for cmd in meson ninja dpkg-deb dpkg-shlibdeps git python3 patchelf; do
    command -v "$cmd" >/dev/null 2>&1 || { err "缺少命令: $cmd"; miss=1; }
  done
  [ -x "$GCC_DIR/bin/g++" ] || { err "缺失: $GCC_DIR/bin/g++"; miss=1; }
  local D="$DEPS_ROOT/usr/lib/$MULTIARCH/pkgconfig"
  for f in libeis-1.0.pc libinput.pc wlroots-0.20.pc; do
    [ -f "$D/$f" ] || { err "缺失依赖: $D/$f（先运行 loong64/scripts/setup-deps.sh）"; miss=1; }
  done
  [ -d "$UMBRIEL_DIR" ] || { err "缺失源码目录: $UMBRIEL_DIR"; miss=1; }
  [ "$miss" -eq 0 ] || { err "前置检查未通过，见 docs/umbriel-build.md"; return 1; }
  ok "前置检查通过"
}

# ---------------- check ----------------
cmd_check(){
  info "检查 umbriel ($UMBRIEL_REMOTE/$UMBRIEL_BRANCH)"
  git -C "$UMBRIEL_DIR" fetch -q "$UMBRIEL_REMOTE" 2>/dev/null \
    || warn "fetch 失败（可能离线，沿用旧数据）"
  local cur up count
  cur=$(git -C "$UMBRIEL_DIR" rev-parse --short=8 HEAD)
  up=$(git -C "$UMBRIEL_DIR" rev-parse --short=8 "$UMBRIEL_REMOTE/$UMBRIEL_BRANCH" 2>/dev/null || echo "??")
  count=$(git -C "$UMBRIEL_DIR" rev-list --count "HEAD..$UMBRIEL_REMOTE/$UMBRIEL_BRANCH" 2>/dev/null || echo "?")
  echo "  umbriel: cur=$cur  upstream=$up  new_commits=$count"
  if [ "$count" != "?" ] && [ "$count" -gt 0 ] 2>/dev/null; then
    warn "有 $count 个新提交（按上游 VERSION 升版本号）"
    git -C "$UMBRIEL_DIR" log --oneline -8 "HEAD..$UMBRIEL_REMOTE/$UMBRIEL_BRANCH" | sed 's/^/      /'
  elif [ "$count" = "?" ]; then
    warn "无法比较（检查 UMBRIEL_REMOTE / UMBRIEL_BRANCH）"
  else
    ok "已是最新（cur=$cur）"
  fi
}

# ---------------- update ----------------
cmd_update(){
  info "将 umbriel 切到 $UMBRIEL_REMOTE/$UMBRIEL_BRANCH 最新（detached HEAD，强制覆盖本地改动）"
  git -C "$UMBRIEL_DIR" checkout -f -q "$UMBRIEL_REMOTE/$UMBRIEL_BRANCH"
  cmd_check
}

# ---------------- rebuild ----------------
cmd_rebuild(){
  check_prereqs
  local rev=$BUILD_REV
  local pkgver debver
  pkgver=$(tr -d '[:space:]' < "$UMBRIEL_DIR/VERSION")
  [ -n "$pkgver" ] || { err "读取 $UMBRIEL_DIR/VERSION 失败"; return 1; }
  debver="$pkgver"
  [ "$rev" -gt 1 ] 2>/dev/null && debver="${debver}-${rev}"
  info "上游版本=$pkgver  deb 版本=$debver"

  local deps_pc="$DEPS_ROOT/pkgconfig:$DEPS_ROOT/usr/lib/$MULTIARCH/pkgconfig"
  local bdir="$UMBRIEL_DIR/build-release"

  # ===== 配置（首次）=====
  if [ ! -f "$bdir/build.ninja" ]; then
    info "首次构建：meson setup"
    ( cd "$UMBRIEL_DIR"
      export CC="$GCC_DIR/bin/gcc" CXX="$GCC_DIR/bin/g++"
      export PKG_CONFIG_PATH="$deps_pc"
      # prefix 必须用 /usr：数据目录编译进二进制（上游 PACKAGING.md 要求）
      meson setup build-release --buildtype=release --prefix=/usr \
        -Dcpp_std=c++23 -Dtests=disabled \
        -Dinstall_rpath="$PRIV_LIBDIR" -Dbuild_rpath="$PRIV_LIBDIR" ) >/dev/null \
      || { err "meson setup 失败，见 docs/umbriel-build.md"; return 1; }
  fi

  # ===== 编译 =====
  info "重编 umbriel（gcc-14.4.0）"
  ( cd "$UMBRIEL_DIR"
    export CC="$GCC_DIR/bin/gcc" CXX="$GCC_DIR/bin/g++"
    export PKG_CONFIG_PATH="$deps_pc"
    meson compile -C build-release ) 2>&1 | tail -5

  # ===== 暂存树 =====
  local root="$DEB_OUT/root"
  info "meson install 暂存到 $root"
  rm -rf "$root"
  mkdir -p "$root" "$DEB_OUT/debian"
  meson install -C "$bdir" --destdir "$root" --no-rebuild >/dev/null

  # ===== 私有运行时 =====
  # gcc-14.4.0 运行时 + wlroots 0.20.3 + libinput 1.30.4 + libeis/libliftoff/libxcb-errors
  # 全部放进 /usr/lib/umbriel；libwlroots 设 RUNPATH=$ORIGIN 找同目录的 libinput 等。
  local priv="$root$PRIV_LIBDIR"
  local dlib="$DEPS_ROOT/usr/lib/$MULTIARCH"
  mkdir -p "$priv"
  local stdc
  # 注意排除 .py/.la/.a（libstdc++.so.6.0.*-gdb.py 是文本文件）
  stdc=$(for f in "$GCC_DIR"/lib/libstdc++.so.6.0.*; do
           case "$f" in *.py|*.la|*.a) continue;; esac
           [ -f "$f" ] && echo "$f"
         done | sort -V | tail -1)
  [ -n "$stdc" ] || { err "找不到 $GCC_DIR/lib/libstdc++.so.6.0.*"; return 1; }
  file -b "$stdc" | grep -q ELF || { err "选中的 libstdc++ 不是 ELF: $stdc"; return 1; }
  cp -a "$stdc" "$priv/libstdc++.so.6"
  cp -a "$GCC_DIR/lib/libgcc_s.so.1" "$priv/"
  cp -a "$GCC_DIR/lib/libatomic.so.1.2.0" "$priv/libatomic.so.1"
  for spec in \
      "libwlroots-0.20.so:libwlroots-0.20.so" \
      "libinput.so.10:libinput.so.10" \
      "libeis.so.1:libeis.so.1" \
      "libliftoff.so.0:libliftoff.so.0" \
      "libxcb-errors.so.0:libxcb-errors.so.0"; do
    src="${spec%%:*}"; dst="${spec##*:}"
    [ -e "$dlib/$src" ] || { err "缺失私有库: $dlib/$src（先运行 setup-deps.sh）"; return 1; }
    cp -L "$dlib/$src" "$priv/$dst"
  done
  patchelf --set-rpath '$ORIGIN' "$priv/libwlroots-0.20.so"
  ok "私有运行时已暂存: $(du -sh "$priv" | cut -f1)"

  # ===== 依赖推导 =====
  cat > "$DEB_OUT/debian/control" <<'EOF'
Source: umbriel-loong64
Section: x11
Priority: optional
Maintainer: local-build <local@build>

Package: umbriel
Architecture: loong64
Description: Umbriel Wayland compositor (self-built)
EOF
  local deps_file="$DEB_OUT/umbriel-deps.txt" shlib_err="$DEB_OUT/umbriel-shlib-err.txt"
  if ! ( cd "$DEB_OUT"
         dpkg-shlibdeps --ignore-missing-info -l"root$PRIV_LIBDIR" -O \
           -e root/usr/bin/umbriel > "$deps_file" 2> "$shlib_err" ); then
    err "dpkg-shlibdeps 失败："; cat "$shlib_err" >&2; return 1
  fi
  # 剔除已私有打包的运行时：libgcc-s1 / libstdc++6 / libinput10
  local umb_deps
  umb_deps=$(sed -n 's/^shlibs:Depends=//p' "$deps_file" \
    | tr ',' '\n' | sed -E 's/^[[:space:]]+//; s/[[:space:]]+$//' \
    | grep -vE '^(libgcc-s1|libstdc\+\+6|libinput10)([[:space:]]|$)' \
    | grep -v '^$' | paste -sd, - | sed 's/,/, /g')
  [ -n "$umb_deps" ] || { err "依赖推导结果为空"; return 1; }
  ok "依赖（已剔除私有运行时）: $umb_deps"

  # ===== control + 钩子 =====
  mkdir -p "$root/DEBIAN"
  cat > "$root/DEBIAN/control" <<EOF
Package: umbriel
Version: $debver
Section: x11
Priority: optional
Architecture: loong64
Depends: $umb_deps
Recommends: noctalia
Maintainer: local-build <local@build>
Description: Umbriel - C++23 Wayland compositor (loong64 port)
 Scrolling, dwindle, master, and stacking layouts, per-output workspaces,
 window rules, blur, shadows, and fluid animations. Built with gcc-14.4.0;
 private runtime (libstdc++, libgcc_s, libatomic, wlroots 0.20.3, libinput
 1.30.4, libliftoff, libeis, libxcb-errors) bundled under $PRIV_LIBDIR.
EOF
  cat > "$root/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
case "$1" in configure|abort-upgrade) ldconfig ;; esac
EOF
  cat > "$root/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
case "$1" in remove|purge) ldconfig ;; esac
EOF
  chmod 755 "$root/DEBIAN/postinst" "$root/DEBIAN/postrm"

  # ===== 封包 =====
  local deb="$DEB_OUT/umbriel_${debver}_loong64.deb"
  dpkg-deb --build --root-owner-group "$root" "$deb" >/dev/null
  ok "打包完成: $deb ($(du -h "$deb" | cut -f1))"

  # ===== 校验 =====
  local bin="$root/usr/bin/umbriel"
  info "校验 1: RUNPATH（应仅 $PRIV_LIBDIR，无 /opt、/home）"
  local rpath
  rpath=$(readelf -d "$bin" | grep -iE 'runpath|rpath' || true)
  echo "  $rpath"
  if printf '%s' "$rpath" | grep -qE '/opt/|/home/'; then
    err "RUNPATH 含构建机硬编码路径"; return 1
  fi
  info "校验 2: ldd（强制私有路径，排除双装载假象）"
  if LD_LIBRARY_PATH="$priv" ldd "$bin" 2>&1 | grep -q 'not found'; then
    LD_LIBRARY_PATH="$priv" ldd "$bin" 2>&1 | grep 'not found' >&2
    err "有未解析的动态库"; return 1
  fi
  ok "OK: 零 not found"
  info "校验 3: 版本"
  LD_LIBRARY_PATH="$priv" "$bin" --version 2>&1 | sed 's/^/  /'
  info "校验 4: apt-get -s install（依赖可解析）"
  if apt-get -s install "$deb" >"$DEB_OUT/apt-sim.txt" 2>&1; then
    ok "OK: 依赖模拟通过"
  else
    warn "apt 模拟未通过，查看 $DEB_OUT/apt-sim.txt"
    tail -8 "$DEB_OUT/apt-sim.txt" || true
  fi

  echo
  info "安装: sudo apt install ./$(basename "$deb")"
  info "登录会话入口: /usr/share/wayland-sessions/umbriel.desktop；启动器 /usr/bin/start-umbriel"
  info "校验和: $(cd "$DEB_OUT" && sha256sum "$(basename "$deb")")"
}

cmd_sync(){ cmd_update; cmd_rebuild; }

usage(){
  cat <<'USG'
用法: track-upstream.sh [check|update|rebuild|sync]

  check    拉取上游并报告 umbriel 差异（默认，安全不改文件）
  update   将 umbriel 切到上游最新 commit
  rebuild  重编并重新打包 umbriel deb（私有运行时、剔除 gcc-14 依赖、按 VERSION 升版本）
  sync     update + rebuild 一步到位

版本号策略: <上游 VERSION>[-本地修订]
  - 版本取自源码 VERSION 文件（如 1.1.0），架构由文件名 _loong64 标识
  - BUILD_REV=1 时不带修订后缀；同一上游版本修 bug 用 BUILD_REV=2 递增

环境变量: BUILD_ROOT UMBRIEL_DIR GCC_DIR DEPS_ROOT DEB_OUT
          UMBRIEL_REMOTE UMBRIEL_BRANCH BUILD_REV MULTIARCH
USG
}

case "${1:-check}" in
  check)   cmd_check ;;
  update)  cmd_update ;;
  rebuild) cmd_rebuild ;;
  sync)    cmd_sync ;;
  -h|--help|help) usage ;;
  *) err "未知子命令: $1"; usage; exit 1 ;;
esac
