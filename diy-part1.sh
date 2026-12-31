#!/bin/bash
# diy-part1.sh —— 本地包 / zmesh 注入（cwd = ZWRT 源码根；feeds 之后、生成 .config 之前）
#   1) 本仓库 packages/<包名>/ → package/zwrt-custom/
#   2) xxxpush/xxmesh（zmesh、luci-app-zmesh）与 xxxpush/xxmesh-agent（zmesh-agent）→ 同上，
#      并删源码内建 package/fxfall/zmesh、package/fxfall/zmesh-agent 避免同名包重复定义
#   注入后统一重建包索引；要让包装进固件还需在 configs/optional-packages.config 写 CONFIG_PACKAGE_<名>=y。

set -uo pipefail

echo "=========================================="
echo "可选插件 / 本地包注入 (diy-part1.sh)"
echo "=========================================="

# 本 CI 仓库根目录（脚本随 checkout 一起下来，workflow 用绝对路径调用）
REPO_DIR="$(cd "$(dirname "$0")" && pwd)"
PKG_SRC="$REPO_DIR/packages"
DST="package/zwrt-custom"

NEED_INDEX=0
EXPECT=""

# 1) 本地包：packages/<包名>/（各自必须带 Makefile）
if [ -d "$PKG_SRC" ]; then
  PKGS=()
  for d in "$PKG_SRC"/*/; do
    [ -d "$d" ] || continue
    [ -f "${d}Makefile" ] || { echo "::warning::$(basename "$d") 缺 Makefile，不是有效 OpenWrt 包目录，跳过"; continue; }
    PKGS+=("$(basename "$d")")
  done

  if [ "${#PKGS[@]}" -eq 0 ]; then
    echo "ℹ packages/ 下没有可用包，跳过本地包注入"
  else
    mkdir -p "$DST"
    for p in "${PKGS[@]}"; do
      rm -rf "$DST/$p"
      cp -r "$PKG_SRC/$p" "$DST/$p"
      echo "✅ 注入本地包: $p"
      EXPECT="$EXPECT $p"
    done
    NEED_INDEX=1
  fi
else
  echo "ℹ 无 packages/ 目录，跳过本地包注入（仅使用 ZWRT 源码树与 feeds 内建包）"
fi

# 2) ZMesh（跨厂商 Mesh 控制端 + 受控端微代理）：源 xxxpush/xxmesh、xxxpush/xxmesh-agent
#    ADD_ZMESH=false 可整体跳过（此时仍用源码内建 package/fxfall/zmesh*）
: "${ADD_ZMESH:=true}"
ZMESH_REPO="${ZMESH_REPO:-https://github.com/xxxpush/xxmesh}"
ZMESH_AGENT_REPO="${ZMESH_AGENT_REPO:-https://github.com/xxxpush/xxmesh-agent}"
ZMESH_BRANCH="${ZMESH_BRANCH:-main}"

if [ "$ADD_ZMESH" = "true" ]; then
  # 内建同名包（package/fxfall/zmesh、package/fxfall/zmesh-agent）先删掉，否则重复定义
  rm -rf package/fxfall/zmesh package/fxfall/zmesh-agent
  echo "🧹 已移除源码内建 zmesh / zmesh-agent（改用 xxxpush 仓库）"

  TMPD="$(mktemp -d)"
  clone_pkg() {   # clone_pkg <仓库 URL> <包目录名...>
    local url="$1"; shift
    local tmp="$TMPD/$(basename "$url")" p
    if ! git clone -q --depth 1 -b "$ZMESH_BRANCH" "$url" "$tmp"; then
      echo "::error::拉取 $url 失败（分支 $ZMESH_BRANCH）"
      return 1
    fi
    for p in "$@"; do
      [ -f "$tmp/$p/Makefile" ] || { echo "::error::$url 下缺 $p/Makefile"; return 1; }
      mkdir -p "$DST"
      rm -rf "$DST/$p"
      cp -r "$tmp/$p" "$DST/$p"
      echo "✅ 注入 $url: $p"
    done
  }

  clone_pkg "$ZMESH_REPO" zmesh luci-app-zmesh || exit 1
  clone_pkg "$ZMESH_AGENT_REPO" zmesh-agent || exit 1
  rm -rf "$TMPD"

  # zmesh 目录是多包（zmeshd-ir / zmeshd / zmesh-ctl / zmesh-mod-*），校验代表包名
  EXPECT="$EXPECT zmeshd-ir zmeshd zmesh-ctl luci-app-zmesh zmesh-agent"
  NEED_INDEX=1
fi

# 3) luci-app-natmode：源 qwe-qaq/luci-app（monorepo），只取 luci-app-natmode/ 子目录
#    其他插件（pon-status / igmpproxy / ledpanel / fttr-bootsel）不拷，避免无关包进索引
: "${ADD_NATMODE:=true}"
LUCI_APP_REPO="${LUCI_APP_REPO:-https://github.com/qwe-qaq/luci-app}"
LUCI_APP_BRANCH="${LUCI_APP_BRANCH:-main}"

if [ "$ADD_NATMODE" = "true" ]; then
  LUCI_APP_TMP="$(mktemp -d)/luci-app"
  if ! git clone -q --depth 1 -b "$LUCI_APP_BRANCH" "$LUCI_APP_REPO" "$LUCI_APP_TMP"; then
    echo "::error::拉取 $LUCI_APP_REPO 失败（分支 $LUCI_APP_BRANCH），luci-app-natmode 会被 defconfig 剔除"
    rm -rf "$(dirname "$LUCI_APP_TMP")"
    exit 1
  fi
  if [ ! -f "$LUCI_APP_TMP/luci-app-natmode/Makefile" ]; then
    echo "::error::$LUCI_APP_REPO 下缺 luci-app-natmode/Makefile（结构变动？）"
    rm -rf "$(dirname "$LUCI_APP_TMP")"
    exit 1
  fi
  mkdir -p "$DST"
  rm -rf "$DST/luci-app-natmode"
  cp -r "$LUCI_APP_TMP/luci-app-natmode" "$DST/luci-app-natmode"
  rm -rf "$DST/luci-app-natmode/.git"
  echo "✅ 注入 $LUCI_APP_REPO: luci-app-natmode"
  rm -rf "$(dirname "$LUCI_APP_TMP")"

  EXPECT="$EXPECT luci-app-natmode"
  NEED_INDEX=1
fi

# 4) 重建包索引（任何注入后跑一次）；失败只 warning，缺的符号由 defconfig + validate-config.sh 点名
if [ "$NEED_INDEX" -eq 1 ]; then
  if ! make prepare-tmpinfo V=s > /tmp/prepare-tmpinfo.log 2>&1; then
    echo "::warning::make prepare-tmpinfo 失败，注入的包可能识别不到（尾部日志如下）"
    tail -30 /tmp/prepare-tmpinfo.log || true
  else
    echo "✅ 已重建包索引（make prepare-tmpinfo）"
  fi
  for p in $EXPECT; do
    if ! grep -q "^Package: $p\$" tmp/.packageinfo 2>/dev/null; then
      echo "::warning::tmp/.packageinfo 里没有 Package: $p —— 即使 config 写 =y 也会被 defconfig 剔除"
    fi
  done
fi

echo "✅ diy-part1.sh 完成"
exit 0
