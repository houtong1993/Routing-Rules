log() {
    printf '%s  %s\n' "$(date '+%F %T')" "$*" | tee -a "$LOG"
}
digest() {
    value=$(sha256sum "$1") || return 1
    printf '%s\n' "${value%% *}"
}
fetch() {
    # No user curlrc, plaintext redirects or unverified TLS.
    curl -q -fsS --proto '=https' --proto-redir '=https' --connect-timeout 7 \
        --max-time 45 --max-filesize "$3" -o "$2" "$1"
}
github_file() {
    repo=houtong1993/Routing-Rules
    fetch "https://raw.githubusercontent.com/$repo/$1/$2" "$3" "$4" ||
        curl -q -fsS --proto '=https' --connect-timeout 7 --max-time 20 --max-filesize "$4" \
            -H 'Accept: application/vnd.github.raw+json' -o "$3" \
            "https://api.github.com/repos/$repo/contents/$2?ref=$1"
}
manifest() {
    case "$RAW" in
        https://raw.githubusercontent.com/houtong1993/Routing-Rules/*/srs)
            revision=${RAW%/srs}
            github_file "${revision##*/}" srs/SHA256SUMS "$work/list" 4096 || return 1 ;;
        *) fetch "$RAW/SHA256SUMS" "$work/list" 4096 || return 1 ;;
    esac
    awk -v names="$AD $ROUTE" '
        BEGIN { n=split(names,a," "); for(i=1;i<=n;i++) allow[a[i]]=1 }
        NF!=2 || length($1)!=64 || $1~/[^a-f0-9]/ || !($2 in allow) || seen[$2]++ { bad=1 }
        END { exit (bad || NR!=n) }
    ' "$work/list"
}
download() {
    for base in ${MIRRORS%% *} "$RAW" ${MIRRORS#* }; do
        log "下载 $1  $base"
        if fetch "$base/$1" "$stage/$1" 33554432 &&
            [ "$(digest "$stage/$1")" = "$2" ]; then return 0; fi
        log "$1 下载或 SHA256 校验失败"
    done
    return 1
}
# Each group runs in a subshell. Stage on the destination volume for atomic per-file rename.
prepare() {
    group=$1; dest=$2; shift 2; files="$*"
    [ -d "$dest" ] && [ -w "$dest" ] || { log "请核实目标目录 $dest"; return 1; }
    for f in $files; do
        [ ! -L "$dest/$f" ] && { [ ! -e "$dest/$f" ] || [ -f "$dest/$f" ]; } || return 1
    done
    stage=$(mktemp -d "$dest/.srs-${group}.XXXXXX") || return 1
    pending=''
    trap 'cleanup_group' EXIT
    trap 'exit 130' INT TERM HUP
}
cleanup_group() {
    if [ -n "$pending" ]; then
        log "$group 写入失败，正在回退"
        for f in $pending; do
            if [ -f "$save/$f" ]; then
                cp -p "$save/$f" "$stage/restore" && mv -f "$stage/restore" "$dest/$f" ||
                    log "回退失败！请手动恢复 $save/$f"
            elif [ -f "$save/$f.absent" ]; then
                rm -f "$dest/$f" || log "回退失败！请检查 $dest/$f"
            fi
        done
    fi
    rm -rf "$stage"
}
commit_group() {
    changed=''
    for f in $files; do
        [ -s "$stage/$f" ] || return 1
        fresh=$(digest "$stage/$f") || return 1
        if [ -f "$dest/$f" ]; then
            old=$(digest "$dest/$f") || return 1
            [ "$fresh" != "$old" ] || continue
        fi
        changed="$changed $f"
    done
    [ -n "$changed" ] || return 0
    mkdir -p "$BACKUP" || return 1
    save=$(mktemp -d "$BACKUP/$group.XXXXXX") || return 1
    for f in $files; do
        if [ -f "$dest/$f" ]; then
            cp -p "$dest/$f" "$save/$f" || return 1
        else
            : > "$save/$f.absent" || return 1
        fi
    done
    if [ "$group" = snapshot ]; then begin_snapshot || return 1; fi
    log "$group 备份 $save"
    for f in $changed; do
        chmod 644 "$stage/$f" || return 1
        pending="$pending $f"
        mv -f "$stage/$f" "$dest/$f" || return 1
    done
    pending=''
    log "$group 已替换$changed"
    for previous in "$BACKUP/$group".??????; do
        [ -d "$previous" ] && [ "$previous" != "$save" ] || continue
        [ -f "$previous/.complete" ] && rm -rf "$previous"
    done
    touch "$save/.complete"
    return 10
}
srs_group() (
    [ "$trusted" = yes ] || { log "$1 无可信清单，跳过"; exit 1; }
    name=$1; shift
    prepare "$name" "$SRS_DIR" "$@" || exit 1
    for f in $files; do
        expected=$(awk -v file="$f" '$2==file {print $1}' "$work/list")
        [ -n "$expected" ] || exit 1
        if [ -f "$dest/$f" ] && [ "$(digest "$dest/$f")" = "$expected" ]; then
            log "$f 与目标一致"
            cp -p "$dest/$f" "$stage/$f" || exit 1
        else
            download "$f" "$expected" || exit 1
        fi
        [ "$(digest "$stage/$f")" = "$expected" ] || exit 1
    done
    commit_group
)
