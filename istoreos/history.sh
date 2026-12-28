# State lives outside the replaceable manager directory.
state_init() {
    state=$BACKUP/state
    journal=$BACKUP/pending
    al=0; rl=0; av=未知; rv=未知
    if [ -e "$state" ]; then
        read -r al av rl rv < "$state" || return 1
        case "$al:$rl" in [01]:[01]) ;; *) return 1 ;; esac
        [ -n "$rv" ] || return 1
    fi
}
write_state() {
    mkdir -p "$BACKUP" &&
    printf '%s %s %s %s\n' "$al" "$av" "$rl" "$rv" > "$state.new" &&
    mv -f "$state.new" "$state"
}
scope() {
    case "$1" in
        1) label=广告; selected=$AD; flags=$al ;;
        2) label=分流; selected=$ROUTE; flags=$rl ;;
        4|5) label=全部; selected="$AD $ROUTE"; flags=$al$rl ;;
    esac
}
service_running() {
    "$SERVICE" running 8>&- >/dev/null 2>&1 && return 0
    # Some PassWall2 builds run managed processes outside procd.
    [ "$SERVICE" = /etc/init.d/passwall2 ] || return 1
    for proc in /proc/[0-9]*/exe; do
        case "$(readlink "$proc" 2>/dev/null)" in
            /tmp/etc/passwall2/bin/*) return 0 ;;
        esac
    done
    return 1
}
service_ready() {
    "$SERVICE" restart 8>&- || return 1
    for delay in 1 1 2 3; do
        service_running && return 0
        sleep "$delay"
    done
    service_running
}
recover_snapshot() (
    [ -f "$journal" ] || exit 0
    read -r dir < "$journal" || exit 1
    case "$dir" in "$BACKUP"/snapshot.??????) ;; *) exit 1 ;; esac
    log "恢复上次中断的操作，备份位于 $dir"
    [ -f "$dir/state" ] || exit 1
    for f in $AD $ROUTE; do
        if [ -f "$dir/$f" ]; then
            cp -p "$dir/$f" "$SRS_DIR/.restore" && mv -f "$SRS_DIR/.restore" "$SRS_DIR/$f" || exit 1
        elif [ -f "$dir/$f.absent" ]; then
            rm -f "$SRS_DIR/$f" || exit 1
        fi
    done
    cp "$dir/state" "$state.new" && mv -f "$state.new" "$state" &&
    service_ready && rm -f "$journal"
)
begin_snapshot() {
    printf '%s %s %s %s\n' "$al" "$av" "$rl" "$rv" > "$save/state" &&
    printf '%s\n' "$save" > "$journal.new" && mv -f "$journal.new" "$journal"
}
finish_snapshot() {
    if [ -f "$journal" ]; then
        recover_snapshot || log "自动恢复失败，请检查 $journal 和 $BACKUP"
    fi
}
change_lock() {
    if [ "$2" = 1 ]; then
        for f in $selected; do
            [ -f "$SRS_DIR/$f" ] && [ "$(head -c 3 "$SRS_DIR/$f")" = SRS ] ||
                { log "缺少有效规则 $f"; return 1; }
        done
    fi
    case "$1" in 1|4) al=$2 ;; esac
    case "$1" in 2|4) rl=$2 ;; esac
    write_state
}
rollback() (
    day=$2; ref=$3
    RAW="https://raw.githubusercontent.com/houtong1993/Routing-Rules/$ref/srs"
    MIRRORS="https://cdn.jsdelivr.net/gh/houtong1993/Routing-Rules@$ref/srs https://gcore.jsdelivr.net/gh/houtong1993/Routing-Rules@$ref/srs"
    manifest || { log "历史清单不可用"; exit 1; }
    trusted=yes
    trap 'finish_snapshot' EXIT
    trap 'exit 130' INT TERM HUP
    srs_group snapshot $selected
    case $? in
        10) service_ready || { log "服务检查失败"; exit 1; } ;;
        0) ;;
        *) exit 1 ;;
    esac
    case "$1" in 1|4) av=$day; al=1 ;; esac
    case "$1" in 2|4) rv=$day; rl=1 ;; esac
    write_state && rm -f "$journal" || exit 1
    log "$label SRS 已回滚并锁定至 $day"
)
show_state() {
    case "$1" in 1|4) printf '  广告 SRS   %s   %s\n' "$av" "$(lock_text "$al")" ;; esac
    case "$1" in 2|4) printf '  分流 SRS   %s   %s\n' "$rv" "$(lock_text "$rl")" ;; esac
}
lock_text() { if [ "$1" = 1 ]; then printf 已锁定; else printf 未锁定; fi; }
choose_day() (
    tmp=$(mktemp -d) || exit 1
    trap 'rm -rf "$tmp"' EXIT
    github_file srs-history daily.txt "$tmp/index" 8192 ||
        { log "无法获取历史索引"; exit 1; }
    now=$(date +%s) || exit 1
    start=$(TZ=CST-8 date -d "@$((now-29*86400))" +%F) || exit 1
    end=$(TZ=CST-8 date +%F)
    awk -v lo="$start" -v hi="$end" '
        NF==6 && $1~/^[0-9][0-9][0-9][0-9]-[01][0-9]-[0-3][0-9]$/ &&
        $1>=lo && $1<=hi && length($2)==40 && $2!~/[^a-f0-9]/ && !seen[$1]++
    ' "$tmp/index" > "$tmp/days"
    [ -s "$tmp/days" ] || { log "近 30 天无可用记录"; exit 1; }
    awk 'function tag(x,d){return x=="failed"?"失败沿用(" d ")":x=="skip"?"未计划":x=="same"?"无变化":"已更新"}
        {printf "  [%d] %s  广告 %s  分流 %s\n",NR,$1,tag($3,$4),tag($5,$6)}' "$tmp/days"
    printf '  选择日期编号，回车取消 > '
    read -r num || exit 0
    case "$num" in [1-9]|[12][0-9]|30) ;; *) exit 0 ;; esac
    row=$(awk -v n="$num" 'NR==n{print $1,$2}' "$tmp/days")
    [ -n "$row" ] || exit 1
    printf '  %s  %s SRS 回滚到 %s 并锁定？[y/N] ' "$device" "$label" "${row% *}"
    read -r answer || exit 0
    case "$answer" in y|Y) execute "$1" rollback "${row% *}" "${row#* }" ;; esac
)
submenu() (
    state_init || exit 1
    scope "$1"
    divider
    show_state "$1"
    default=1
    case "$flags" in
        1|11) default=0; action=解锁; menu_line 90 1 '更新到最新版（已锁定）' 249 ;;
        *) action=锁定; menu_line 92 1 '更新到最新版（跳过已锁定组）' 84 ;;
    esac
    menu_line 96 2 '回滚历史版本并锁定' 81
    case "$flags" in
        01) menu_line 93 3 '锁定广告' 221; menu_line 93 4 '解锁分流' 221 ;;
        10) menu_line 93 3 '锁定分流' 221; menu_line 93 4 '解锁广告' 221 ;;
        *) menu_line 93 3 "${action}当前版本" 221 ;;
    esac
    menu_line 90 0 返回 249
    printf '  请选择（默认 %s）> ' "$default"
    read -r pick || exit 0
    case "${pick:-$default}" in
        0) exit 0 ;;
        1) execute "$1" ;;
        2) choose_day "$1" ;;
        3) case "$flags" in
             01) execute 1 lock 1 ;; 10) execute 2 lock 1 ;;
             1|11) execute "$1" lock 0 ;; *) execute "$1" lock 1 ;;
           esac ;;
        4) case "$flags" in 01) execute 2 lock 0 ;; 10) execute 1 lock 0 ;; *) exit 1 ;; esac ;;
        *) exit 1 ;;
    esac
)
