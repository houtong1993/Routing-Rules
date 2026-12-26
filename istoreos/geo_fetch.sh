#!/bin/sh
# v3: iStoreOS / BusyBox ash. Compare each local file to the release SHA-256.
# Basic execution messages also appear in PassWall2's LuCI log (best effort).
# No release-state cache is needed: identical content is skipped even across tags;
# missing/corrupt files are repaired even when the release tag has not changed.
# Managed by update_geo.sh. The manager owns service restarts.
# Optional: RULES_TARGET_DIR=/path RULES_RESTART=none sh SCRIPT
set -eu
umask 022
REPO=Loyalsoldier/v2ray-rules-dat
TARGET_DIR=${RULES_TARGET_DIR:-/usr/share/v2ray}
PROXY=${RULES_PROXY:-https://ghproxy.net}
RESTART=${RULES_RESTART:-none}
RULES_LOG_FILE=${RULES_LOG_FILE:-/tmp/log/passwall2.log}
log() {
    printf '>> %s\n' "$*"
    # Append per message rather than keeping an open fd: service restarts/log
    # clearing may replace the log file. A log-write failure must not stop updates.
    (
        mkdir -p "$(dirname "$RULES_LOG_FILE")" &&
        printf '%s: [规则更新] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*" >> "$RULES_LOG_FILE"
    ) 2>/dev/null || true
}
die() { log "错误：$*" >&2; exit 1; }

for tool in curl jsonfilter sha256sum flock timeout; do
    command -v "$tool" >/dev/null 2>&1 || die "缺少必要命令：$tool"
done

ensure_aria2c() {
    if ! command -v aria2c >/dev/null 2>&1; then
        log '未检测到 aria2c，正在从设备已配置的软件源安装 aria2...'
        if command -v apk >/dev/null 2>&1; then
            apk add --no-cache aria2 || die 'apk 安装 aria2 失败，请检查软件源'
        elif command -v opkg >/dev/null 2>&1; then
            opkg update && opkg install aria2 || die 'opkg 安装 aria2 失败，请检查软件源'
        else
            die '未找到 apk 或 opkg'
        fi
        command -v aria2c >/dev/null 2>&1 || die 'aria2c 安装完成后仍未找到可执行命令'
        log 'aria2c 安装成功。'
    fi
}
ensure_aria2c
[ "${1:-}" != --ensure-only ] || exit 0

case "$RESTART" in none) ;; *) die 'RULES_RESTART 必须是 none' ;; esac
case "$PROXY" in https://*) ;; *) die 'RULES_PROXY 必须是 HTTPS 地址' ;; esac
mkdir -p "$TARGET_DIR"
TARGET_DIR=$(cd "$TARGET_DIR" && pwd -P)
# Kernel lock releases automatically on exit, kill or reboot; do not unlink this file.
exec 9> "$TARGET_DIR/.update-rules.lock"
flock -n 9 || die '另一个规则更新进程正在运行，本次退出'
WORK=$(mktemp -d "$TARGET_DIR/.rules-update.XXXXXX")
COMMITTING=0
CHANGED=''
cleanup() {
    local result=$? name
    [ "$result" = 0 ] || log "执行未完成（退出码 $result），请查看前面的错误信息。" >&2
    if [ "$COMMITTING" = 1 ]; then
        for name in $CHANGED; do
            if [ -f "$WORK/old-$name" ]; then
                mv -f "$WORK/old-$name" "$TARGET_DIR/$name" || log "回退失败：$name，备份位于 $WORK" >&2
            elif [ -f "$WORK/absent-$name" ]; then
                rm -f "$TARGET_DIR/$name"
            fi
        done
        # Keep recovery material when a commit was interrupted.
    else
        rm -f "$WORK"/*
        rmdir "$WORK" 2>/dev/null || true
    fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
hash_file() { sha256sum "$1" | awk '{print $1}'; }
valid_hash() {
    [ "${#1}" = 64 ] || return 1
    case "$1" in *[!0-9a-f]*) return 1 ;; esac
}
small_get() {
    curl -q --proto =https -fLsS --connect-timeout 6 --max-time 15 --retry 0 \
        --max-filesize 2097152 -o "$2" "$1"
}
log '检查官方最新发布信息（仅获取小型元数据，不下载规则文件）...'
META="$WORK/release.json"
TAG=''
if small_get "https://api.github.com/repos/$REPO/releases/latest" "$META"; then
    TAG=$(jsonfilter -i "$META" -e '@.tag_name' 2>/dev/null || true)
fi
if [ -z "$TAG" ]; then
    # API unavailable/rate limited: resolve the release page with HEAD, then pin
    # both checksum downloads to that exact tag to avoid a mid-run release race.
    for url in "https://github.com/$REPO/releases/latest"; do
        final=$(curl -q --proto =https -fIsSL --connect-timeout 6 --max-time 15 -o /dev/null -w '%{url_effective}' "$url" || true)
        case "$final" in */"$REPO"/releases/tag/*) TAG=${final##*/}; break ;; esac
    done
    rm -f "$META"
fi
case "$TAG" in ''|latest|*[!a-zA-Z0-9._-]*) die '无法确认最新发布版本，保留现有规则，不盲目下载' ;; esac
log "发布版本：$TAG"
for name in geoip.dat geosite.dat; do
    expected=''
    if [ -s "$META" ]; then
        digest=$(jsonfilter -i "$META" -e "@.assets[@.name=\"$name\"].digest" 2>/dev/null || true)
        case "$digest" in sha256:*) expected=${digest#sha256:} ;; esac
    fi
    if ! valid_hash "$expected"; then
        checksum="https://github.com/$REPO/releases/download/$TAG/$name.sha256sum"
        for url in "$checksum"; do
            if small_get "$url" "$WORK/checksum"; then
                expected=$(awk -v n="$name" 'NF==1 || $2==n || $2=="*"n {print $1; exit}' "$WORK/checksum")
                valid_hash "$expected" && break
            fi
        done
    fi
    valid_hash "$expected" || die "无法确认 $name 的 SHA-256，保留现有规则"
    printf '%s\n' "$expected" > "$WORK/hash-$name"
    actual=''
    [ ! -f "$TARGET_DIR/$name" ] || actual=$(hash_file "$TARGET_DIR/$name")
    if [ "$actual" = "$expected" ]; then
        log "$name 内容已是最新，跳过下载。"
    else
        log "$name 内容有变化或本地文件缺失/损坏，需要更新。"
        CHANGED="$CHANGED $name"
    fi
done
if [ -z "$CHANGED" ]; then
    log '两个规则文件均未变化：下载 0 个规则文件，不替换文件，不重启服务。'
    exit 0
fi
download_rule() {
    local name expected source url rc
    name=$1; expected=$2
    source="https://github.com/$REPO/releases/download/$TAG/$name"
    for url in "$source" "https://gcore.jsdelivr.net/gh/$REPO@release/$name" \
        "https://cdn.jsdelivr.net/gh/$REPO@release/$name" "$PROXY/$source" "https://gh-proxy.com/$source"; do
        log "下载 $name：$url"
        rm -f "$WORK/$name" "$WORK/$name.aria2"
        rc=0
        case "$url" in
            https://*.jsdelivr.net/*)
                # A CDN branch can lag the release. Only the official digest authorizes it.
                curl -qfsSL --proto =https --connect-timeout 10 --max-time 300 \
                    --speed-time 35 --speed-limit 1024 --max-filesize 67108864 \
                    -o "$WORK/$name" "$url" || rc=$?
                ;;
            *)
                timeout 180 aria2c --no-conf=true -s 8 -x 8 -k 1M \
                    --check-certificate=true --checksum="sha-256=$expected" \
                    --connect-timeout=6 --timeout=15 --max-tries=1 \
                    --lowest-speed-limit=100K --file-allocation=none \
                    --allow-overwrite=true --auto-file-renaming=false \
                    --show-console-readout=false --summary-interval=0 --console-log-level=warn --download-result=hide \
                    -d "$WORK" -o "$name" "$url" || rc=$?
                ;;
        esac
        if [ "$rc" = 0 ] && [ -s "$WORK/$name" ] && [ "$(hash_file "$WORK/$name")" = "$expected" ]; then
            chmod 0644 "$WORK/$name"
            return 0
        fi
        log "$name 下载失败或 SHA-256 不符，切换来源。"
    done
    return 1
}
for name in $CHANGED; do
    download_rule "$name" "$(cat "$WORK/hash-$name")" || die "$name 更新失败，尚未替换任何原有规则"
done
# Stage and verify every changed file before replacing any live file.
# Same-filesystem rename makes each replacement atomic; rollback on commit errors.
for name in $CHANGED; do
    if [ -e "$TARGET_DIR/$name" ]; then
        cp -p "$TARGET_DIR/$name" "$WORK/old-$name"
    else
        : > "$WORK/absent-$name"
    fi
done
COMMITTING=1
for name in $CHANGED; do
    mv -f "$WORK/$name" "$TARGET_DIR/$name"
done
COMMITTING=0
log "规则更新成功：$CHANGED；版本 $TAG。"
log 'GEO 暂存完成，交由总控决定是否重启。'
