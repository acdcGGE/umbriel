# Umbriel loong64 构建 / 打包文档

在 **Deepin 25 (loong64)** 上从源码编译、打包、安装 Umbriel 的完整流程。全部命令都按实际踩坑整理，照着做可复现。

- 上游：https://github.com/noctalia-dev/umbriel
- 工具链：`/opt/gcc-14.4.0`（C++23）+ 系统 gcc 12.3（编译 C 依赖 libinput / wlroots）
- 依赖前缀：`$HOME/build/deps`（用户态，无需 sudo）
- 产物：`umbriel_<VERSION>_loong64.deb`

---

## 1. 系统依赖

系统本身（Deepin 25）已有以下依赖（apt 版本满足）：

| 依赖 | 本机版本 | 要求 |
|---|---|---|
| wayland-server / wayland-client | 1.26.0 | >= 1.24 |
| wayland-protocols | 1.49 | >= 1.47（luciole 也要 >= 1.49） |
| xkbcommon | 1.13.1 | >= 1.10 |
| pixman-1 | 0.46.4 | >= 0.43 |
| libdrm | 2.4.134 | >= 2.4.129 |
| libdisplay-info | 0.3.0 | >= 0.3 |
| libseat / libudev / lcms2 / jemalloc | 0.9.3 / 255 / 2.16 / 5.3.0 | — |
| cairo / pangocairo / pango | 1.18.4 / 1.56.0 | — |
| tomlplusplus / nlohmann_json | 3.4.0 / 3.11.3 | — |
| wayland-scanner / meson / ninja | /usr/bin / 1.7.0 / 1.12.1 | meson >= 1.3 |

**缺失或版本不够、需要用户态补的：**

- `wlroots-0.20`（>=0.20.1, <0.21）——系统没有，源码编译 **0.20.3**
- `libinput` >= 1.29——系统只有 1.28.1，源码编译 **1.30.4**
- `libeis-1.0` >= 1.3（`libei-dev` / `libeis-dev` / `libeis1` 1.3.901）
- `libliftoff`（`libliftoff-dev` / `libliftoff0` 0.5.0）
- `xcb-randr`、`xcb-xkb`、`x11-xcb`、`xcb-errors` 开发包
- `libevdev-dev` / `libmtdev-dev` / `libwacom-dev` / `liblua5.4-0`（编 libinput 用，本机已装）
- `libgudev-1.0-dev` / `hwdata`（本机已装）

如果机器有 sudo，也可以直接 `sudo apt install` 对应 `-dev` 包；没有 sudo 就靠下面的 `setup-deps.sh`。

---

## 2. 工具链

```bash
/opt/gcc-14.4.0/bin/g++ --version   # gcc 14.4.0
```

gcc-14.4.0 的 libstdc++ 已提供 `<print>`、`std::expected`、`std::move_only_function`、`std::ranges::to`，v1.1.0 直接编过，**不需要源码补丁**。

libstdc++ 所在目录 `/opt/gcc-14.4.0/lib/`，私有打包时注意：

- `libstdc++.so.6.0.33` 是真实 ELF；同目录的 `libstdc++.so.6.0.33-gdb.py` 是文本文件，通配 `libstdc++.so.6.0.*` 时必须排除 `.py/.la/.a`
- 额外需要 `libgcc_s.so.1`、`libatomic.so.1.2.0`

---

## 3. 准备用户态依赖前缀

```bash
cd <repo>
loong64/scripts/setup-deps.sh
```

脚本依次做：

1. `apt-get download`（无需 root）下载并解包到 `$DEPS_ROOT`：
   `libei-dev libeis-dev libeis1 libxcb-randr0-dev libxcb-xkb-dev libx11-xcb-dev libxcb-errors-dev libxcb-errors0 libliftoff-dev libliftoff0 libxcb-dri3-dev libxcb-present-dev libxcb-sync-dev`
2. 修复 `-dev` 包中 `lib*.so -> lib*.so.N` 指向系统库的悬空软链
3. 生成 `$DEPS_ROOT/pkgconfig/`：把 `.pc` 的 `prefix=/usr` 改为 `prefix=$DEPS_ROOT/usr`
4. **头文件覆盖层**：把 `/usr/include` 的缺失条目软链进 `$DEPS_ROOT/usr/include`（只合并前缀里已有的目录）。原因：`xcb/randr.h` 内部是 `#include "xcb.h"`，前缀里的 `xcb.h` 缺失会直接编译失败
5. 源码编译 libinput 1.30.4：`--prefix=$DEPS_ROOT/usr --libdir=lib/<multiarch> -Ddocumentation=false -Dtests=false -Dlibwacom=true -Dmtdev=true`
6. 源码编译 wlroots 0.20.3：`--prefix=$DEPS_ROOT/usr --libdir=lib/<multiarch> -Dexamples=false -Dxwayland=enabled -Dsession=enabled -Dlibliftoff=enabled -Dcolor-management=auto -Dbackends=auto,drm,libinput,x11 -Dc_link_args="-L$DEPS_ROOT/usr/lib/<multiarch>"`

完成后 `PKG_CONFIG_PATH` 指向：

```bash
export PKG_CONFIG_PATH="$HOME/build/deps/pkgconfig:$HOME/build/deps/usr/lib/loongarch64-linux-gnu/pkgconfig"
```

验收（应输出 1.3.901 / 1.30.4 / 0.20.3）：

```bash
pkg-config --modversion libeis-1.0 libinput wlroots-0.20
```

> 注：wlroots 已启用 `x11-backend`（`-Dbackends=auto,drm,libinput,x11`，需要 `xcb-dri3`/`xcb-present`/`xcb-sync` 开发包）；`drm-backend`、`libinput-backend`、`x11-backend`、`xwayland`、`session` 均为 YES。

---

## 4. 获取源码

源码目录默认 `$HOME/build/umbriel`（`UMBRIEL_DIR` 可覆盖）：

```bash
git clone https://github.com/acdcGGE/umbriel "$HOME/build/umbriel"
cd "$HOME/build/umbriel"
git checkout loong64   # 本移植分支（main 为上游镜像）
```

---

## 5. 配置与编译

```bash
cd "$HOME/build/umbriel"
export CC=/opt/gcc-14.4.0/bin/gcc CXX=/opt/gcc-14.4.0/bin/g++
export PKG_CONFIG_PATH="$HOME/build/deps/pkgconfig:$HOME/build/deps/usr/lib/loongarch64-linux-gnu/pkgconfig"

meson setup build-release --buildtype=release --prefix=/usr \
  -Dcpp_std=c++23 -Dtests=disabled \
  -Dinstall_rpath=/usr/lib/umbriel -Dbuild_rpath=/usr/lib/umbriel

meson compile -C build-release
```

要点：

- **`--prefix=/usr`**：上游把 `UMBRIEL_DATA_DIR` 编译进二进制（`/usr/share/umbriel`），不能 configure 成 `/usr/local` 再挪文件。
- **`-Dtests=disabled`**：release 下 `tests=auto` 本来就不编测试，显式写死。
- **`install_rpath` / `build_rpath`**：把 `/usr/lib/umbriel` 在链接期烤进 RUNPATH，安装后 `readelf -d` 只有 `/usr/lib/umbriel`，不会残留 `$DEPS_ROOT` 路径。
- 4 核全量编译约 **13 分钟**；大量 `Right shift of negative numbers may be changed...` 是 gcc LoongArch 汇编器警告，不是错误。
- 不需要 stb 头文件。

验收：

```bash
readelf -d build-release/umbriel | grep -E 'RUNPATH|RPATH'
# Library runpath: [/usr/lib/umbriel]
```

---

## 6. 暂存安装树

```bash
ROOT="$HOME/build/deb-umbriel/root"
rm -rf "$ROOT" && mkdir -p "$ROOT"
meson install -C build-release --destdir "$ROOT" --no-rebuild
```

安装内容（29 个文件）：

```
/usr/bin/umbriel
/usr/bin/start-umbriel                     # 会话启动包装脚本
/usr/share/wayland-sessions/umbriel.desktop
/usr/lib/systemd/user/umbriel.service
/usr/lib/systemd/user/umbriel-session.target
/usr/lib/systemd/user/umbriel-shutdown.target
/usr/lib/dinit.d/user/umbriel*             # 默认 -Dinit=all，dinit 单元可留可删
/usr/share/umbriel/config.toml
/usr/share/umbriel/effects/...
```

---

## 7. 私有运行时

全部放进 `$ROOT/usr/lib/umbriel/`：

| 库 | 来源 | 说明 |
|---|---|---|
| `libstdc++.so.6` | `/opt/gcc-14.4.0/lib/libstdc++.so.6.0.33` | 排除 `-gdb.py` |
| `libgcc_s.so.1`、`libatomic.so.1` | `/opt/gcc-14.4.0/lib/` | |
| `libwlroots-0.20.so` | `$DEPS_ROOT/usr/lib/<multiarch>/` | 需 `patchelf --set-rpath '$ORIGIN'` |
| `libinput.so.10` | 同上（1.30.4 的 `libinput.so.10.13.0`） | 系统只有 1.28.1 |
| `libeis.so.1` | 同上 | 系统未安装 libeis1 |
| `libliftoff.so.0` | 同上 | 系统未安装 |
| `libxcb-errors.so.0` | 同上 | 系统未安装 |

```bash
PRIV="$ROOT/usr/lib/umbriel"; DLIB="$HOME/build/deps/usr/lib/loongarch64-linux-gnu"
mkdir -p "$PRIV"
cp -a /opt/gcc-14.4.0/lib/libstdc++.so.6.0.33 "$PRIV/libstdc++.so.6"
cp -a /opt/gcc-14.4.0/lib/libgcc_s.so.1 "$PRIV/"
cp -a /opt/gcc-14.4.0/lib/libatomic.so.1.2.0 "$PRIV/libatomic.so.1"
for s in libwlroots-0.20.so libinput.so.10 libeis.so.1 libliftoff.so.0 libxcb-errors.so.0; do
  cp -L "$DLIB/$s" "$PRIV/$s"
done
patchelf --set-rpath '$ORIGIN' "$PRIV/libwlroots-0.20.so"
```

`umbriel`（及 libwlroots、libinput）本身 RUNPATH 是 `/usr/lib/umbriel`，直接依赖都能从私有目录解析；`libwlroots` 的 RUNPATH 改成 `$ORIGIN`，让它在同目录找到 libinput / libliftoff / libxcb-errors。libinput 的其余依赖（libevdev、libmtdev、libwacom、liblua5.4）系统都有。

---

## 8. 依赖推导与封包

```bash
mkdir -p "$HOME/build/deb-umbriel/debian"
cat > "$HOME/build/deb-umbriel/debian/control" <<'EOF'
Source: umbriel-loong64
Section: x11
Priority: optional
Maintainer: local-build <local@build>

Package: umbriel
Architecture: loong64
Description: Umbriel Wayland compositor (self-built)
EOF
cd "$HOME/build/deb-umbriel"
dpkg-shlibdeps --ignore-missing-info -lroot/usr/lib/umbriel -O \
  -e root/usr/bin/umbriel > deps.txt
```

要点：

- **`-lroot/usr/lib/umbriel` 必须粘连写**（`-l` 与路径之间不能有空格），否则报 `cannot read root/usr/lib/umbriel: Is a directory`。
- 必须 `--ignore-missing-info`，否则私有库 `libwlroots-0.20.so`、`libeis.so.1` 找不到 shlibs 信息直接报错。
- 从 `shlibs:Depends` 剔除私有打包的包：`libgcc-s1`、`libstdc++6`、`libinput10`。

`DEBIAN/control` 的 Depends 形如（以 1.1.0 为例）：

```
libc6 (>= 2.38), libcairo2 (>= 1.2.4), libdisplay-info3 (>= 0.3.0), libdrm2 (>= 2.4.113),
libegl1, libgbm1 (>= 7.11~1), libgles2, libglib2.0-0 (>= 2.12.0), libjemalloc2 (>= 5.0.0),
liblcms2-2 (>= 2.6), libpango-1.0-0 (>= 1.18.0), libpangocairo-1.0-0 (>= 1.14.0),
libpixman-1-0 (>= 0.44.0), libtomlplusplus3 (>= 3.2.0), libudev1 (>= 183),
libwayland-server0 (>= 1.23.0), libxcb-icccm4 (>= 0.4.2), libxcb-randr0 (>= 1.3),
libxcb-shape0, libxcb1 (>= 1.6), libxkbcommon0 (>= 1.12.3)
```

`postinst` / `postrm` 只做 `ldconfig`。封包：

```bash
dpkg-deb --build --root-owner-group root umbriel_1.1.0_loong64.deb
```

以上全部由 `loong64/scripts/track-upstream.sh rebuild` 自动完成，并做四项校验：

1. RUNPATH 仅 `/usr/lib/umbriel`，不含 `/opt`、`/home`
2. `LD_LIBRARY_PATH=$priv ldd` 零 `not found`
3. 提取二进制 `umbriel --version` 输出 `umbriel 1.1.0`
4. `apt-get -s install` 依赖模拟通过

---

## 9. 安装与启用

```bash
sudo apt install ./umbriel_1.1.0_loong64.deb
```

- 会话入口：`/usr/share/wayland-sessions/umbriel.desktop`（LightDM 等显示管理器可见，名称 Umbriel）
- 启动器：`/usr/bin/start-umbriel`（自动处理 `dbus-run-session`、登录 shell 重入）
- 用户配置：首次运行参考 `/usr/share/umbriel/config.toml`，放到 `~/.config/umbriel/`（上游文档约定）
- **登录后黑屏 / 只有空白背景**：上游默认配置的 `[general] autostart` 是注释示例，不会启动任何 shell。必须创建 `~/.config/umbriel/config.toml` 指定 autostart，否则合成器本身正常而桌面空白：
  ```toml
  [include]
  files = ["/usr/share/umbriel/config.toml"]

  [general]
  autostart = ["noctalia"]
  ```
  校验：`umbriel config validate` 输出 `config: ok (/home/<user>/.config/umbriel/config.toml)`
- **进入会话后花屏（横向条纹/色块）**：老 AMD 显卡（如 Oland / R7 200，amdgpu/radeon）上，上游 PR #485 的“保留当前模式、不重新 modeset”会让开机/登录后残留的坏显示状态一直不恢复（上游 issue #777；截图正常、物理屏花）。日志里对应 `output '<connector>': keeping live mode WxH@RmHz`。解决：在用户配置里给该输出指定另一个刷新率模式，强制首次提交做一次 modeset，例如：
  ```toml
  [output.HDMI-A-1]
  mode = "1920x1080@59.94"
  ```
  重新登录后日志不再出现 `keeping live mode`，屏幕正常。
- 与 noctalia 配套：安装 noctalia deb 后即可在 umbriel 会话中启动；`umbriel` 的 control 以 `Recommends: noctalia` 声明关系
- 修改 `install` 后无需手动 `depmod`；卸载用 `sudo apt remove umbriel`

---

## 10. 追上游

```bash
loong64/scripts/track-upstream.sh check     # git fetch + 对比 HEAD 与 origin/main
loong64/scripts/track-upstream.sh update    # git checkout -f origin/main
loong64/scripts/track-upstream.sh rebuild   # 增量编译 + 重新打包（版本取自 VERSION，BUILD_REV 追加 -<rev>）
loong64/scripts/track-upstream.sh sync      # update + rebuild
```

分支流程：把上游 `main` 合并进本 fork 的 `loong64` 分支（保留 `loong64/` 目录），push 后 `rebuild`，再按 `umbriel_loong64-v<VERSION>` 打 tag 并发布 Release（资产：deb + `SHA256SUMS`）。

---

## 11. 常见问题

- **`xcb/randr.h:15:10: 致命错误：xcb.h：没有那个文件或目录`**：依赖前缀没做头文件覆盖层，重跑 `setup-deps.sh`。
- **`Dependency 'wlroots-0.20' not found` / `libinput >= 1.29 not found`**：`PKG_CONFIG_PATH` 没包含 `$DEPS_ROOT/usr/lib/<multiarch>/pkgconfig`。
- **`ERROR: File ... could not be found`（meson install）**：只编了单目标，用 `meson compile -C build-release` 编全部默认目标。
- **RUNPATH 里出现 `/home/yuri/build/deps/...`**：configure 时没设 `install_rpath`/`build_rpath`，执行 `meson configure build-release -Dinstall_rpath=/usr/lib/umbriel -Dbuild_rpath=/usr/lib/umbriel` 后重新链接。
- **`dpkg-shlibdeps: cannot find library libwlroots-0.20.so`**：补 `-lroot/usr/lib/umbriel --ignore-missing-info`。
- **apt 安装时报 `libinput10 (>= ...)` 不满足**：Depends 忘了剔除 `libinput10`。
