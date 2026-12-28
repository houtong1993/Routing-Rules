#!/bin/sh
umask 077
BASE=$(CDPATH='' cd "$(dirname "$0")" && pwd) || exit 1
for part in config common history update_ad update_route update_geo; do . "$BASE/$part.sh" || exit 1; done

run_group() {
    case "$1:$al:$rl" in
        ad:1:*|route:*:1) log "$1 已锁定，跳过"; return 0 ;;
    esac
    "update_$1"
    case $? in
        0) log "$1 无变化" ;;
        10) restart=yes; log "$1 已更新" ;;
        *) failed=1; log "$1 失败，请检查上方信息和备份"; return 1 ;;
    esac
    checked=$(TZ=CST-8 date +%F)
    case "$1" in
        ad) av="已同步@$checked" ;;
        route) rv="已同步@$checked" ;;
        *) return 0 ;;
    esac
    write_state || { failed=1; log "同步状态保存失败"; }
}
execute() (
    exec 8>"$LOCK" || exit 1
    flock -n 8 || { echo "已有更新或部署正在执行"; exit 1; }
    if [ -f "$LOG" ] && [ "$(wc -c < "$LOG")" -gt 262144 ]; then mv -f "$LOG" "$LOG.old"; fi
    [ -x "$SERVICE" ] || { log "未找到 $SERVICE"; exit 1; }
    work=$(mktemp -d "${TMPDIR:-/tmp}/srs-run.XXXXXX") || exit 1
    trap 'rm -rf "$work"' EXIT
    trap 'exit 130' HUP INT TERM
    state_init || { log "锁定状态损坏"; exit 1; }
    if [ -f "$journal" ]; then
        recover_snapshot || { log "恢复失败，请检查 $BACKUP"; exit 1; }
        log "已恢复上次操作，请重新选择"
        exit 1
    fi
    scope "$1"
    case "${2:-}" in
        lock) change_lock "$1" "$3" && show_state "$1"; exit $? ;;
        rollback) rollback "$1" "$3" "$4"; exit $? ;;
    esac
    trusted=no; failed=0; restart=no
    log "开始操作 $1"
    case "$1" in
        1|2|4|5)
            if [ "$flags" = 1 ] || [ "$flags" = 11 ]; then log "所选 SRS 已锁定"
            elif manifest; then trusted=yes; else log "官方清单不可用或格式不正确，保留现有 SRS"; fi ;;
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
    else log "无需重启"; fi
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
accent='' reset='' good='' warn='' bad='' color=0
if [ -t 1 ] && [ "${TERM:-}" != dumb ] && [ -z "${NO_COLOR:-}" ]; then
    color=1
    accent=$(printf '\033[1;36m'); good=$(printf '\033[92m')
    warn=$(printf '\033[93m'); bad=$(printf '\033[91m'); reset=$(printf '\033[0m')
fi
menu_line() {
    if [ "$color" = 1 ]; then
        shade=$1
        case "${TERM:-}" in
            *256color*|*truecolor*|*direct*) shade="38;5;$4" ;;
        esac
        printf '  \033[%sm[%s]  %s\033[0m\n' "$shade" "$2" "$3"
    else
        printf '  [%s]  %s\n' "$2" "$3"
    fi
}
divider() {
    printf '  ─────────────────────────────────────\n'
}
while :; do
    printf '\n  %siStoreOS  /  SRS 与 Geo 规则管理%s\n  %s\n' "$accent" "$reset" "$device"
    divider
    state_init || { log "无法读取锁定状态"; exit 1; }
    show_state 4
    printf '  单项更新\n'
    menu_line 96 1 '广告 SRS               2 个文件' 81
    printf '\n'
    menu_line 92 2 '分流 SRS               5 个文件' 84
    printf '\n'
    menu_line 93 3 'GEO' 221
    printf '\n  批量更新\n'
    menu_line 95 4 '全部 SRS               7 个文件' 213
    printf '\n'
    menu_line 94 5 '全部 SRS + GEO' 111
    printf '\n  服务管理\n'
    menu_line 33 6 '重启 PassWall2' 215
    printf '\n  历史版本\n'
    menu_line 96 7 '历史回滚与解锁' 81
    divider
    menu_line 90 0 '返回' 249
    printf '\n  请选择 [0-7] > '
    IFS= read -r choice || exit 0
    case "$choice" in
        0) exit 0 ;;
        7)
            history_menu || printf '  操作未完成，请检查上方提示。\n' ;;
        [1-6])
            if execute "$choice"; then
                printf '\n  %s操作完成%s\n' "$good" "$reset"
            else
                printf '\n  %s操作未完成，请核对上方提示。%s\n' "$bad" "$reset"
            fi ;;
        *) printf '  %s请输入 0 至 7%s\n' "$warn" "$reset" ;;
    esac
done
