#!/usr/bin/env bash
# resolve-subtarget.sh —— 依据上游源码的 SUBTARGETS 与机型芯片，解析真实 subtarget
#   背景：master 主线（原 nnp 已并入）拆成 zx279133 + zx279132 两个 subtarget，
#   且把 zte_g7615 等 132 机型放到了 zx279132，机型符号随 subtarget 改变。
#   用法: bash scripts/resolve-subtarget.sh <openwrt-dir> <chip|auto>
#   stdout: 固定一行 SUBTARGET=<name>（便于 >> "$GITHUB_ENV"）；诊断信息走 stderr
set -euo pipefail

OW="${1:-$PWD}"
CHIP="${2:-auto}"
MK="$OW/target/linux/zte/Makefile"

[ -f "$MK" ] || { echo "::error::缺 $MK，无法解析 SUBTARGETS" >&2; exit 1; }

LIST="$(sed -n 's/^[[:space:]]*SUBTARGETS[[:space:]]*[:?+]*=[[:space:]]*//p' "$MK" | tail -1 | tr '\t' ' ')"
[ -n "$LIST" ] || { echo "::error::$MK 里没有 SUBTARGETS 定义" >&2; exit 1; }

FIRST="$(printf '%s' "$LIST" | awk '{print $1}')"
ST="$FIRST"

# 源码真的声明了该芯片对应的 subtarget 才切过去；否则回退 SUBTARGETS 第一项
if [ "$CHIP" != "auto" ]; then
  for s in $LIST; do
    if [ "$s" = "$CHIP" ]; then ST="$CHIP"; break; fi
  done
fi

[ -f "$OW/target/linux/zte/${ST}/target.mk" ] || {
  echo "::error::subtarget ${ST} 缺 target.mk（SUBTARGETS=${LIST}）" >&2; exit 1
}

echo "SUBTARGETS=${LIST} / chip=${CHIP} -> subtarget=${ST}" >&2
if [ "$CHIP" != "auto" ] && [ "$ST" != "$CHIP" ]; then
  echo "::warning::上游未拆出 ${CHIP} subtarget，按 ${ST} 编译（该分支沿用共用 subtarget）" >&2
fi
printf 'SUBTARGET=%s\n' "$ST"
