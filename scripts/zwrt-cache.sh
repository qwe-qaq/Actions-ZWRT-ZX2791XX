#!/usr/bin/env bash
# zwrt-cache.sh —— ZWRT 整体构建缓存助手（移植自 VIKINGYFY/OpenWRT-CI / 758x 的 pwrt-cache.sh）
#   构建缓存对象：staging_dir/host*、staging_dir/tool*（不含 target-*）；
#   key = 前缀 + 工具链指纹（tools/ toolchain/ include/ scripts/ rules.mk Makefile feeds.conf.default 的 git 树哈希）；
#   与上游 HEAD 解耦：上游只改 target/、package/ 时 key 不变，工具链缓存仍精确命中；前缀用于 restore-keys 回退。
#   ccache 单独滚动缓存：.ccache，key = zwrt-ccache-<源>-<分支>-<subtarget>-<mode>-<run_id>-<attempt>，
#   恢复按前缀取最新一份，每轮编译成功存新的一份（actions/cache 的 key 不可覆盖）；旧代由 rollover 清掉只留最新。
#   恢复后必须 prepare（刷新非 target 戳 + 写 tmp/.build），否则 make 不认账会全量重编。
#   子命令: key <dir> | prefix | prepare <dir> | rollover | pack <ow> <out> | unpack <ow> <in> | status <dir>
#   环境变量: SOURCE / REPO_BRANCH / SUBTARGET / HOST_MODE 参与前缀；REPORT_DIR 默认 /tmp

set -u

CMD="${1:-}"
OW="${2:-$PWD}"

# 同时写 GITHUB_OUTPUT（CI 里）和 stdout
out() {
  echo "$1"
  [ -n "${GITHUB_OUTPUT:-}" ] && echo "$1" >> "$GITHUB_OUTPUT"
  return 0
}

# 环境变量写 GITHUB_ENV（后续 step 可读）
env_out() {
  [ -n "${GITHUB_ENV:-}" ] && echo "$1" >> "$GITHUB_ENV"
  return 0
}

# key 只允许 [A-Za-z0-9._-]，其余换连字符；⚠ 用 printf 避免尾随换行被 tr 换成 '-' 而与另一端的 key 对不上
slug() { printf '%s' "${1:-unknown}" | tr -c 'A-Za-z0-9._-' '-'; }

# prefix —— 只算前缀（不需要 git 仓库；warm-cache 轮换 job 用，与 key 共用同一函数）
cache_prefix() {
  # ⚠ HOST_MODE 必须进前缀：prebuilt = 指向 runner 的符号链接，source = 源码真二进制；
  #   混用会命中对方那份而拿到悬空链接 / 缺目标 std。
  local mode; mode=$(slug "${HOST_MODE:-prebuilt}")
  # 前缀只到 subtarget：master 主线两代 SoC 分属 zx279133 / zx279132，同 subtarget 的机型共用一份缓存
  printf 'zwrt-%s-%s-%s-%s' \
    "$(slug "${SOURCE:-unknown}")" \
    "$(slug "${REPO_BRANCH:-unknown}")" \
    "$(slug "${SUBTARGET:-zx279133}")" \
    "$mode"
}

cmd_prefix() {
  local prefix; prefix=$(cache_prefix)
  out "prefix=$prefix"
  env_out "CACHE_PREFIX=$prefix"
  echo "前缀: $prefix"
}

# 工具链指纹 —— 只取决定 tools / toolchain 产物的目录与文件，对 HEAD 上各对象的哈希再取 sha1。
# ⚠ 与上游提交号脱钩：上游天天改 target/、package/ 也不会换 key；改这些路径才会换（旧代由轮换清理）。
toolchain_fingerprint() {
  local p tree h="" found=0
  for p in tools toolchain include scripts rules.mk Makefile feeds.conf.default; do
    if tree=$(git rev-parse "HEAD:$p" 2>/dev/null); then
      found=$((found + 1))
    else
      tree="missing"
    fi
    h="${h}${p}:${tree}"$'\n'
  done
  # 一个都取不到（不是 git 仓库 / 无 HEAD）就别编常量哈希，让上层退回 unknown
  [ "$found" -gt 0 ] || { echo unknown; return 0; }
  if command -v sha1sum >/dev/null 2>&1; then
    printf '%s' "$h" | sha1sum | awk '{print $1}'
  else
    printf '%s' "$h" | openssl dgst -sha1 -r | awk '{print $1}'
  fi
}

# key —— 前缀 + 工具链指纹；⚠ 不把 .config / configs / diy 脚本算进 key（只影响 target 侧，算进去就永不全量复用）
cmd_key() {
  cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }

  local commit tc_hash prefix key cc_prefix cc_key
  commit=$(git rev-parse HEAD 2>/dev/null) || commit=unknown
  tc_hash=$(toolchain_fingerprint 2>/dev/null) || tc_hash=""
  [ -n "$tc_hash" ] || { echo "::warning::工具链指纹计算失败，退回 unknown"; tc_hash=unknown; }
  prefix=$(cache_prefix)
  key="${prefix}-${tc_hash}"
  # ccache 滚动缓存：前缀由构建缓存前缀派生（rollover 里也按同一规则反推）；key 每轮唯一才能把新累计的对象存回去
  cc_prefix="zwrt-ccache-${prefix#zwrt-}"
  cc_key="${cc_prefix}-${GITHUB_RUN_ID:-0}-${GITHUB_RUN_ATTEMPT:-1}"

  out "commit=$commit"
  out "toolchain_hash=$tc_hash"
  out "prefix=$prefix"
  out "key=$key"
  out "ccache_prefix=$cc_prefix"
  out "ccache_key=$cc_key"
  env_out "CACHE_PREFIX=$prefix"
  env_out "CACHE_KEY=$key"
  # ⚠ 别用 CCACHE_* 命名（ccache 自己读 CCACHE_PREFIX 当编译器前缀程序，撞名会让所有编译报 "No such file or directory"）
  env_out "ZWRT_CCACHE_PREFIX=$cc_prefix"
  env_out "ZWRT_CCACHE_KEY=$cc_key"

  echo "========================================"
  echo "源站      : ${SOURCE:-?}"
  echo "分支      : ${REPO_BRANCH:-?}"
  echo "Subtarget : ${SUBTARGET:-zx279133}"
  echo "提交      : $commit"
  echo "工具链指纹: $tc_hash（tools/ toolchain/ include/ scripts/ rules.mk Makefile feeds.conf.default）"
  echo "前缀      : $prefix"
  echo "本次 key  : $key"
  echo "ccache key: $cc_key"
  echo "========================================"
}

# host 包的 build_dir 戳：installed 戳在 staging_dir（随缓存走），built / configured / prepared 戳在
# build_dir（不缓存）。恢复后 make 认为没编过 → 整条链重做（source 模式 = golang/rust 完整自举）。
# 故只把空戳冻进 staging_dir/host/.builddir-stamps（不能把 build_dir 加进 cache path：十几 GB，超配额）。
# ⚠ prebuilt 模式不冻：那里的 go/rust 指向 runner，换镜像会悬空（rust-prebuilt.mk 已置空，重跑只花几秒）。
HOST_STAMP_MIRROR="staging_dir/host/.builddir-stamps"

cmd_freeze() {
  cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }

  if [ "${HOST_MODE:-prebuilt}" != "source" ]; then
    # 顺手清掉上一次 source 模式留下的镜像，免得跟着 prebuilt 缓存滚下去
    rm -rf "$HOST_STAMP_MIRROR"
    echo "prebuilt 模式：不冻 build_dir 戳（产物是符号链接，重跑一遍更安全）"
    return 0
  fi

  rm -rf "$HOST_STAMP_MIRROR"
  mkdir -p "$HOST_STAMP_MIRROR"

  local n=0 rel
  while IFS= read -r -d '' f; do
    rel="${f#./}"
    mkdir -p "$HOST_STAMP_MIRROR/$(dirname "$rel")"
    cp -a "$f" "$HOST_STAMP_MIRROR/$rel" 2>/dev/null || continue
    n=$((n + 1))
  done < <(find build_dir/host build_dir/hostpkg \
             -maxdepth 2 -type f \
             \( -name '.prepared*' -o -name '.configured' -o -name '.built' \) \
             -print0 2>/dev/null)

  echo "已冻结 build_dir 戳 $n 个（$(du -sh "$HOST_STAMP_MIRROR" 2>/dev/null | cut -f1)）-> $HOST_STAMP_MIRROR"
  [ "$n" -gt 0 ] || echo "::warning::一个戳都没找到 —— build_dir 可能已被清理，下一轮仍会自举"

  # 列出包名：下一轮能不能跳过自举全看这里有没有 golang / rust
  local pkgs
  pkgs=$(cd "$HOST_STAMP_MIRROR" && find . -mindepth 3 -name '.built' -printf '%h\n' 2>/dev/null \
         | sed 's#^\./##' | sort -u | head -20 | tr '\n' ' ')
  [ -n "$pkgs" ] && echo "  覆盖的 host 包: $pkgs"
}

thaw_host_stamps() {
  [ -d "$HOST_STAMP_MIRROR" ] || return 0

  if [ "${HOST_MODE:-prebuilt}" != "source" ]; then
    echo "prebuilt 模式：忽略 build_dir 戳镜像"
    return 0
  fi

  local n=0 rel
  while IFS= read -r -d '' f; do
    rel="${f#./}"
    mkdir -p "$(dirname "$rel")"
    cp -a "$HOST_STAMP_MIRROR/$rel" "$rel" 2>/dev/null || continue
    n=$((n + 1))
  done < <(cd "$HOST_STAMP_MIRROR" && find . -type f -print0)

  if [ "$n" -gt 0 ]; then
    echo "已还原 build_dir 戳 $n 个 —— 这些 host 包 make 会跳过，不再自举 go/rust"
  else
    echo "::warning::戳镜像存在但还原了 0 个，本轮仍会自举"
  fi
}

# prepare —— 恢复后刷新戳让 make 认账：只动 host 侧（staging_dir/host*/stamp、toolchain-*/stamp），
# 不碰 target-*/stamp（那是固件包安装标记，碰了会让 target 包不重编）。
cmd_prepare() {
  cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }

  # 先还原 build_dir 的 host 戳（保持旧 mtime），再刷新 staging 戳成「现在」，installed 比 built 新才不会重跑 install
  thaw_host_stamps

  local nstamp=0
  while IFS= read -r d; do
    [ -d "$d" ] || continue
    find "$d" -type f -exec touch {} + 2>/dev/null || true
    nstamp=$(( nstamp + $(find "$d" -type f 2>/dev/null | wc -l) ))
  done <<< "$(find staging_dir -type d -name stamp -not -path '*target*' 2>/dev/null)"

  # ⚠ 绝不 touch tools/stamp-compile / toolchain/stamp-compile：它们是 make 变量，在源码树造同名
  #   文件会被 timestamp.pl 判成源码变了，每轮重编（+13 分钟）。只有精确命中（CACHE_EXACT：工具链指纹一致）
  #   才保留戳；前缀回退 / Release 恢复都删戳迫使重编。
  if [ "${CACHE_EXACT:-false}" = "true" ]; then
    echo "精确命中：保留 tools / toolchain 的 compile 戳，world 会跳过这两步"
  else
    rm -f staging_dir/host/stamp/.tools_compile* 2>/dev/null || true
    for d in staging_dir/toolchain-*/stamp; do
      [ -d "$d" ] || continue
      rm -f "$d"/.toolchain_compile 2>/dev/null || true
    done
    echo "非精确命中：清掉 tools / toolchain 的 compile 戳，本轮重编这两步（ccache 会加速）"
  fi

  # 构建环境已初始化标记；否则 make 会重走 prereq / prepare，tools/toolchain 被重编
  mkdir -p tmp
  echo "1" > tmp/.build

  # 目录也刷 mtime，避免「目录比内容旧」触发重建
  find staging_dir -maxdepth 1 -type d -exec touch {} + 2>/dev/null || true

  echo "已刷新 stamp: ${nstamp} 个（不含 target）"
  echo "已写入 tmp/.build"

  host_self_check
}

# 落地校验：看 build_dir 的戳在不在（installed 在而 built 不在 → source 模式会重新自举；
# prebuilt 模式 Rust 链重跑只要几秒即自愈）。
host_self_check() {
  local miss=""
  [ -x staging_dir/host/bin/gcc ] || miss="$miss gcc"

  # ⚠ go / rustc 常是指向 hostpkg 或 runner rustup 的符号链接，检查须 -type f -o -type l
  local go_hit rustc_hit cargo_hit
  go_hit=$(find staging_dir -path '*/bin/go'    \( -type f -o -type l \) 2>/dev/null | head -1)
  rustc_hit=$(find staging_dir -path '*/bin/rustc' \( -type f -o -type l \) 2>/dev/null | head -1)
  cargo_hit=$(find staging_dir -path '*/bin/cargo' \( -type f -o -type l \) 2>/dev/null | head -1)

  echo "=== host 工具链自检 ==="
  probe_bin() {  # <名字> <路径>
    local name="$1" p="$2"
    if [ -z "$p" ]; then echo "  $name : 不存在"; return 0; fi
    if [ -L "$p" ] && [ ! -e "$p" ]; then
      echo "  $name : ❌ 悬空符号链接 -> $(readlink "$p")"
    elif [ -L "$p" ]; then
      echo "  $name : 符号链接 -> $(readlink "$p")"
    else
      echo "  $name : 真实文件 $p"
      "$p" --version 2>/dev/null | head -1 | sed "s/^/          /" || true
    fi
  }
  probe_bin gcc   "$([ -x staging_dir/host/bin/gcc ] && echo staging_dir/host/bin/gcc)"
  probe_bin go    "$go_hit"
  probe_bin rustc "$rustc_hit"
  probe_bin cargo "$cargo_hit"

  # build_dir 的戳还在不在：决定 source 模式要不要重新自举
  local nbuilt nconf nprep ninst
  nbuilt=$(find build_dir/host build_dir/hostpkg -maxdepth 2 -type f -name '.built'      2>/dev/null | wc -l)
  nconf=$( find build_dir/host build_dir/hostpkg -maxdepth 2 -type f -name '.configured' 2>/dev/null | wc -l)
  nprep=$( find build_dir/host build_dir/hostpkg -maxdepth 2 -type f -name '.prepared*'  2>/dev/null | wc -l)
  ninst=$(find staging_dir/host/stamp staging_dir/hostpkg/stamp -maxdepth 1 -type f -name '*_installed' 2>/dev/null | wc -l)
  echo "  host 戳 installed=$ninst（staging_dir）  built=$nbuilt configured=$nconf prepared=$nprep（build_dir）"

  if [ "$ninst" -gt 0 ] && [ "$nbuilt" -eq 0 ]; then
    echo "::warning::host 包只有 installed 戳、build_dir 的 built 戳一个都没有 ——"
    echo "          make 会重跑 installed←built←configured←prepared 整条链"
    if [ "${HOST_MODE:-prebuilt}" = "source" ]; then
      echo "          source 模式下这就是 golang / rust 自举，实测多花 20~40 分钟、多写 13~14 GB"
      echo "          （build_dir 不在缓存路径里，所以同 key 精确命中也躲不掉）"
    else
      echo "          prebuilt 模式下被 rust-prebuilt.mk 挡掉（几秒），影响很小"
    fi
  elif [ "$nbuilt" -gt 0 ]; then
    echo "✅ build_dir 的 built 戳也在，host 包的自举会整段跳过"
  fi

  if [ -n "$miss" ]; then
    echo "::warning::恢复出来的缓存缺:$miss —— host 工具链不完整，本次仍会补编"
    for d in staging_dir/host/bin staging_dir/hostpkg/bin; do
      [ -d "$d" ] || continue
      echo "  $d（前 15 项）:"
      ls -1 "$d" 2>/dev/null | head -15 | sed 's/^/    /'
    done
  fi
}

# rollover —— 删掉同前缀的旧代，只留当前这一代（10 GB 配额）。
# ⚠ 必须确认当前 key 已在缓存里再删：actions/cache/save 异步收尾，紧接着的 job 可能查不到。
cmd_rollover() {
  local prefix="${PREFIX:-${CACHE_PREFIX:-}}"
  local key="${KEY:-${CACHE_KEY:-}}"
  local repo="${GITHUB_REPOSITORY:-}"

  [ -n "$prefix" ] || { echo "::warning::缺 PREFIX，跳过轮换"; exit 0; }
  [ -n "$repo" ] || { echo "::warning::缺 GITHUB_REPOSITORY，跳过轮换"; exit 0; }
  command -v gh >/dev/null 2>&1 || { echo "::warning::无 gh，跳过轮换"; exit 0; }

  # 未给 KEY（warm-cache 轮换 job）：保留创建时间最新的一代；
  # ⚠ 优先非 -early（只有 tools/toolchain；同指纹重跑时反而更新），没有正式 key 才留 -early。
  if [ -z "$key" ]; then
    key=$(gh cache list -R "$repo" --key "${prefix}-" --limit 100 \
            --json key,createdAt \
            --jq 'sort_by(.createdAt) | reverse
                  | ((map(select(.key | endswith("-early") | not)) | .[0])
                     // .[0]) | .key' 2>/dev/null || true)
    if [ -z "$key" ] || [ "$key" = "null" ]; then
      echo "${prefix}- 下没有任何缓存，无需轮换"
      exit 0
    fi
    echo "未指定 KEY，按创建时间保留最新一代: $key"
  fi

  echo "目标：保留 $key，删除 ${prefix}- 下的其它条目"

  if ! gh cache list -R "$repo" --key "$key" --json key --jq '.[].key' 2>/dev/null \
       | grep -qx "$key"; then
    echo "当前 key 尚不可用（save 可能还没落库），跳过本轮轮换"
    exit 0
  fi

  local deleted=0 failed=0
  while IFS=$'\t' read -r id k; do
    [ -n "${id:-}" ] || continue
    [ "$k" = "$key" ] && continue
    echo "删除旧缓存: $k (id=$id)"
    if gh cache delete "$id" -R "$repo" 2>/dev/null; then
      deleted=$(( deleted + 1 ))
    else
      failed=$(( failed + 1 ))
      echo "::warning::删除失败 $k"
    fi
  done <<< "$(gh cache list -R "$repo" --key "${prefix}-" --limit 100 \
              --json id,key --jq '.[] | [.id,.key] | @tsv' 2>/dev/null || true)"

  echo "轮换完成：删除 $deleted 个，失败 $failed 个"

  # ccache 滚动缓存：每轮编译成功都会存一份新 key（内容累计增长），只留创建时间最新的一份
  local cc_prefix cc_newest cc_del=0 cc_fail=0
  cc_prefix="zwrt-ccache-${prefix#zwrt-}"
  cc_newest=$(gh cache list -R "$repo" --key "${cc_prefix}-" --limit 100 \
                --json key,createdAt \
                --jq 'sort_by(.createdAt) | reverse | .[0].key // ""' 2>/dev/null || true)
  if [ -z "$cc_newest" ] || [ "$cc_newest" = "null" ]; then
    echo "${cc_prefix}- 下暂无 ccache 缓存，跳过"
    return 0
  fi
  echo "ccache：保留最新 $cc_newest，删除 ${cc_prefix}- 下的旧份"
  while IFS=$'\t' read -r id k; do
    [ -n "${id:-}" ] || continue
    [ "$k" = "$cc_newest" ] && continue
    echo "删除旧 ccache: $k (id=$id)"
    if gh cache delete "$id" -R "$repo" 2>/dev/null; then
      cc_del=$(( cc_del + 1 ))
    else
      cc_fail=$(( cc_fail + 1 ))
      echo "::warning::删除失败 $k"
    fi
  done <<< "$(gh cache list -R "$repo" --key "${cc_prefix}-" --limit 100 \
              --json id,key --jq '.[] | [.id,.key] | @tsv' 2>/dev/null || true)"
  echo "ccache 轮换完成：保留 1 份，删除 $cc_del 个，失败 $cc_fail 个"
}

# pack / unpack —— Release 备份通道（actions/cache 7 天回收，Release 资产不会）。
# 只打 staging_dir 三个大件（相对路径），与 actions/cache 的构建缓存 path 逐字一致；
# ⚠ .ccache 不进 Release 备份：它每轮累计增长（可达 1~2 GB），由 actions/cache 滚动缓存单独维护。
cache_paths() {   # 打印要打包的顶层条目（不存在的跳过）
  ls -d staging_dir/host staging_dir/hostpkg staging_dir/toolchain* 2>/dev/null
  return 0
}

cmd_pack() {
  # ⚠ 参数必须显式传：函数里拿不到脚本的 $3（set -u 会 unbound）
  local out="${1:-}"
  cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }
  [ -n "$out" ] || { echo "::error::用法: $0 pack <openwrt_dir> <outfile>"; exit 1; }

  local list; list=$(mktemp)
  cache_paths > "$list"

  if [ ! -s "$list" ]; then
    echo "::warning::没有可打包的目录（staging_dir 还是空的？）"
    rm -f "$list"; exit 1
  fi

  echo "打包清单："
  sed 's/^/  /' "$list"

  mkdir -p "$(dirname "$out")"
  rm -f "$out"
  # zstdmt 多线程；没有 zstd 就退回普通 tar
  if tar -I zstdmt -cf "$out" -T "$list" 2>/dev/null \
     || tar -I zstd -cf "$out" -T "$list" 2>/dev/null \
     || tar -cf "$out" -T "$list"; then
    ls -lh "$out"
    echo "packed=true"
  else
    echo "::warning::打包失败"
    rm -f "$out"; exit 1
  fi
  rm -f "$list"
}

cmd_unpack() {
  local in="${1:-}"
  cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }
  [ -n "$in" ] || { echo "::error::用法: $0 unpack <openwrt_dir> <infile>"; exit 1; }
  [ -f "$in" ] || { echo "::warning::$in 不存在"; exit 1; }

  if tar -I unzstd -xf "$in" 2>/dev/null \
     || tar -I zstd -xf "$in" 2>/dev/null \
     || tar -xf "$in"; then
    echo "unpacked=true"
  else
    echo "::warning::解压失败"
    exit 1
  fi
}

# status —— 打印体积与版本，写 $REPORT_DIR/zwrt-cache.txt
cmd_status() {
  cd "$OW" || { echo "::warning::无法进入 $OW"; exit 0; }

  local dir="${REPORT_DIR:-/tmp}"
  mkdir -p "$dir"

  {
    echo "=== staging_dir ==="
    for d in staging_dir/host staging_dir/hostpkg staging_dir/toolchain*; do
      [ -e "$d" ] || continue
      printf '%-52s %s\n' "$d" "$(du -sh "$d" 2>/dev/null | cut -f1)"
    done
    echo ""
    echo "=== .ccache ==="
    if [ -d .ccache ]; then
      printf '%-52s %s\n' ".ccache" "$(du -sh .ccache 2>/dev/null | cut -f1)"
      local cc_bin=""
      [ -x staging_dir/host/bin/ccache ] && cc_bin="staging_dir/host/bin/ccache" || cc_bin=$(command -v ccache 2>/dev/null || true)
      [ -n "$cc_bin" ] && CCACHE_DIR="$PWD/.ccache" "$cc_bin" -s 2>/dev/null | head -12
    else
      echo "（未启用 ccache）"
    fi
    echo ""
    echo "=== 版本 ==="
    [ -x staging_dir/host/bin/gcc ] && echo "gcc : $(staging_dir/host/bin/gcc --version 2>&1 | head -1)"
    for g in staging_dir/hostpkg/bin/go1.* staging_dir/host/bin/go; do
      [ -x "$g" ] && echo "go  : $("$g" version 2>&1 | head -1)" && break
    done
    [ -x staging_dir/host/bin/rustc ] && echo "rust: $(staging_dir/host/bin/rustc --version 2>&1 | head -1)"
    ls -d staging_dir/toolchain* 2>/dev/null | head -3
    echo ""
    echo "=== build_dir（不在缓存里，决定要不要重新自举） ==="
    for d in build_dir/host build_dir/hostpkg; do
      [ -e "$d" ] || continue
      printf '%-52s %s\n' "$d" "$(du -sh "$d" 2>/dev/null | cut -f1)"
    done
    printf '%-52s %s\n' "  .built 戳" \
      "$(find build_dir/host build_dir/hostpkg -maxdepth 2 -type f -name '.built' 2>/dev/null | wc -l) 个"
    printf '%-52s %s\n' "$HOST_STAMP_MIRROR（冻进缓存的镜像）" \
      "$([ -d "$HOST_STAMP_MIRROR" ] && echo "$(du -sh "$HOST_STAMP_MIRROR" 2>/dev/null | cut -f1) / $(find "$HOST_STAMP_MIRROR" -type f 2>/dev/null | wc -l) 个戳" || echo 无)"
    echo ""
    echo "=== 标记 ==="
    for f in tools/stamp-compile toolchain/stamp-compile tmp/.build; do
      printf '%-28s %s\n' "$f" "$([ -e "$f" ] && echo 有 || echo 无)"
    done
    echo ""
    echo "=== 提交 ==="
    git rev-parse HEAD 2>/dev/null || echo "（非 git 仓库）"
    echo "工具链指纹: $(toolchain_fingerprint 2>/dev/null || echo unknown)"
  } | tee "$dir/zwrt-cache.txt"
}

case "$CMD" in
  key)      cmd_key ;;
  prefix)   cmd_prefix ;;
  prepare)  cmd_prepare ;;
  rollover) cmd_rollover ;;
  pack)     cmd_pack   "${3:-}" ;;
  freeze)   cmd_freeze ;;
  unpack)   cmd_unpack "${3:-}" ;;
  status)   cmd_status ;;
  *)
    echo "用法: $0 {key|prefix|prepare|freeze|rollover|pack|unpack|status} <openwrt_dir> [file]" >&2
    exit 1
    ;;
esac
