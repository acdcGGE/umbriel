# Umbriel on loong64

在 **Deepin 25（loong64 / LoongArch）** 上编译、打包 [umbriel](https://github.com/noctalia-dev/umbriel)（C++23 Wayland 合成器，wlroots 0.20 + 内嵌 umbrielfx）的移植工程文件。

本目录位于仓库的 **`loong64` 分支**，只新增文件、**不改动 umbriel 上游源码**；`main` 分支是上游镜像。配套的桌面 shell [noctalia](https://github.com/acdcGGE/noctalia-loong64) 与文件管理器 [luciole](https://github.com/acdcGGE/luciole-loong64) 是独立仓库 / 独立 deb。

## 为什么需要这套东西

| 问题 | 处理 |
|---|---|
| 系统没有 `wlroots-0.20`（>=0.20.1，且需 session/libinput/xwayland/x11-backend） | `setup-deps.sh` 源码编译 **wlroots 0.20.3** 到用户态前缀 `$HOME/build/deps` |
| 系统 `libinput` 只有 1.28.1，umbriel 要求 >= 1.29 | 同脚本源码编译 **libinput 1.30.4** |
| 缺 `libeis-1.0`、`libliftoff`、`libxcb-errors`、`libxcb-randr/xkb/x11-xcb/xcb-dri3/xcb-present/xcb-sync` 的开发包 | `apt-get download` 解包到用户态前缀（无需 sudo），并补 `/usr/include` 覆盖层 |
| 系统 gcc-12.3 不支持完整 C++23 | 使用 `/opt/gcc-14.4.0`（`<print>`、`std::expected`、`std::move_only_function` 可用） |
| 系统 `libstdc++` 太旧、wlroots/libinput 版本高于系统 | 私有运行时全部打进 `/usr/lib/umbriel`，RUNPATH 烤成 `/usr/lib/umbriel`，不污染系统 |
| `dpkg-shlibdeps` 找不到私有库 | `-lroot/usr/lib/umbriel --ignore-missing-info`，并从 Depends 剔除 `libgcc-s1`/`libstdc++6`/`libinput10` |

产物是**一个独立 deb**：`umbriel_<上游 VERSION>_loong64.deb`（当前 `umbriel_1.1.0_loong64.deb`，同一上游版本多次本地修订追加 `-<rev>`，约 8 MB），自带 gcc-14 运行时 + wlroots 0.20.3 + libinput 1.30.4 + libliftoff + libeis + libxcb-errors。

**上游源码零补丁**：gcc-14.4.0 直接编过 v1.1.0，无需 patches/。

## 目录结构

```
loong64/
├── README.md                  # 本文件
├── docs/umbriel-build.md      # 完整依赖 / 编译 / 打包 / 安装 / 追上游文档
└── scripts/
    ├── setup-deps.sh          # 用户态准备依赖前缀 + 编译 libinput 1.30.4 / wlroots 0.20.3
    └── track-upstream.sh      # check / update / rebuild / sync
```

## 快速开始

```bash
# 1. 准备依赖前缀（无需 sudo；会下载 dev deb、编译 libinput + wlroots 到 $HOME/build/deps）
loong64/scripts/setup-deps.sh

# 2. 源码放到 $HOME/build/umbriel（默认路径，可用 UMBRIEL_DIR 覆盖）
#    首次 clone 后停在 loong64 分支即可

# 3. 编译 + 打包（首次自动 meson setup，4 核约 13 分钟）
loong64/scripts/track-upstream.sh rebuild

# 4. 安装
sudo apt install "$HOME/build/deb-umbriel/umbriel_1.1.0_loong64.deb"
```

之后追上游：

```bash
loong64/scripts/track-upstream.sh check   # 安全：只看有无新提交
loong64/scripts/track-upstream.sh sync    # update + 重编 + 重打包
```

路径均可用环境变量覆盖：`BUILD_ROOT`、`UMBRIEL_DIR`、`GCC_DIR`、`DEPS_ROOT`、`DEB_OUT`、`UMBRIEL_REMOTE`、`UMBRIEL_BRANCH`、`BUILD_REV`、`MULTIARCH`。

## 已固化的踩坑处理

1. **前缀必须是 `/usr`**：上游把数据目录（`UMBRIEL_DATA_DIR`）编进二进制，不能 configure 到 `/usr/local` 再挪到 `/usr`；本工程统一 `--prefix=/usr` + `DESTDIR` 暂存。
2. **xcb 头文件覆盖层**：`apt-get download` 出来的 `xcb/randr.h` 里是 `#include "xcb.h"`（相对包含），前缀里没有 `xcb.h` 会报错；`setup-deps.sh` 把 `/usr/include` 的缺失条目软链进 `$DEPS_ROOT/usr/include`。
3. **`dpkg-shlibdeps` 私有库参数用粘连写法**：`-lroot/usr/lib/umbriel`（`-l` 后不能有空格），并加 `--ignore-missing-info`。
4. **Depends 剔除私有打包项**：`libgcc-s1`、`libstdc++6`、`libinput10`；`libeis1`/`libliftoff0`/`libxcb-errors0` 已私有打包所以不会出现在 Depends。
5. **RUNPATH 配置期烤入**：`meson setup -Dinstall_rpath=/usr/lib/umbriel -Dbuild_rpath=/usr/lib/umbriel`，避免事后 patchelf 改大二进制；仅 2 MB 的 `libwlroots-0.20.so` 用 `patchelf --set-rpath '$ORIGIN'` 找同目录 libinput。
6. **libinput 的 Lua 插件**：1.30.4 自动检测到 lua 时链接 `liblua5.4.so.0`（Deepin 系统已有 `liblua5.4-0`）；极简系统可加 `-Dlua-plugins=disabled`。
7. **gcc-14 汇编器警告**（`Right shift of negative numbers...`）来自 LoongArch 后端，非错误，可忽略。
8. **`libstdc++.so.6.0.*` 通配要排除 `-gdb.py`**（文本文件），并校验选中的是真实 ELF。
9. **`meson install` 需要编译全部目标**：当前版本只有 `umbriel` 一个主目标，`-Dtests=disabled` 下 release 不编测试；直接 `meson compile -C build-release` 即可。

## 上游与许可

umbriel 上游：https://github.com/noctalia-dev/umbriel （MIT，见仓库 `LICENSE`）。本目录仅为 loong64 平台的构建/打包工程文件与文档。
