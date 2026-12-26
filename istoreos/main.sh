#!/bin/sh
umask 077
BASE=$(CDPATH='' cd "$(dirname "$0")" && pwd) || exit 1
for part in config common update_ad update_route update_geo; do . "$BASE/$part.sh" || exit 1; done

run_group() {
    "update_$1"
    case $? in
        0) log "$1 无变化" ;;
        10) restart=yes; log "$1 已更新" ;;
        *) failed=1; log "$1 失败，请检查上方信息和备份" ;;
    esac
}
execute() (
    exec 8>"$LOCK" || exit 1
    flock -n 8 || { echo "已有更新或部署正在执行"; exit 1; }
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 262144 ]; then mv -f "$LOG" "$LOG.old"; fi
    [ -x "$SERVICE" ] || { log "未找到 $SERVICE"; exit 1; }
    work=$(mktemp -d "${TMPDIR:-/tmp}/srs-run.XXXXXX") || exit 1
    trap 'rm -rf "$work"' EXIT
    trap 'exit 130' HUP INT TERM
    trusted=no; failed=0; restart=no
    log "开始操作 $1"
    case "$1" in
        1|2|4|5)
            if manifest; then trusted=yes; else log "官方清单不可用或格式不正确，保留现有 SRS"; fi ;;
    esac
    case "$1" in 1|4|5) run_group ad ;; esac
    case "$1" in 2|4|5) run_group route ;; esac
    case "$1" in 3|5) run_group geo ;; esac
    if [ "${2:-}" = --files-only ]; then
        log "仅更新文件，未重启服务"
    elif [ "$restart" = yes ] || [ "$1" = 6 ]; then
        if "$SERVICE" restart 8>&-; then log "PassWall2 重启命令成功"
        else log "PassWall2 重启失败，检查服务日志和 $BACKUP"; failed=1; fi
    elif [ "$failed" = 1 ]; then log "未替换规则，跳过重启"
    else log "规则已是最新，无需重启"; fi
    if [ "$failed" = 1 ]; then log "部分或全部操作失败"; else log "操作完成"; fi
    exit "$failed"
)
if [ "$#" -eq 1 ] && [ "$1" = --geo-only ]; then
    execute 3 --files-only
    exit $?
fi
if [ "$#" -eq 1 ] && [ "$1" = --files-only ]; then
    execute 4 --files-only
    exit $?
fi
if [ "$#" -gt 0 ]; then
    case "$1" in [1-6]) execute "$1"; exit $? ;; *) exit 2 ;; esac
fi
device=''
if [ -r /proc/sys/kernel/hostname ]; then
    IFS= read -r device < /proc/sys/kernel/hostname || :
fi
[ -n "$device" ] || device=$(uname -n 2>/dev/null || :)
device=${device:-本机}
# SSH_CONNECTION contains client IP, client port, server IP and server port.
case "${SSH_CONNECTION:-}" in
    *" "*" "*" "*) peer=${SSH_CONNECTION% *}; device="$device  ${peer##* }" ;;
esac
while :; do
    printf '\n  iStoreOS  |  规则管理  ·  %s\n\n' "$device"
    printf '%s\n' '  1  广告 SRS     2 个文件' '  2  分流 SRS     5 个文件' '  3  GEO' \
        '  4  全部 SRS     7 个文件' '  5  全部 SRS + GEO' '  6  重启 PassWall2' '  0  返回'
    printf '\n请选择 > '
    IFS= read -r choice || exit 0
    case "$choice" in
        0) exit 0 ;;
        [1-6]) execute "$choice" ;;
        *) echo "请输入 0 至 6" ;;
    esac
done
