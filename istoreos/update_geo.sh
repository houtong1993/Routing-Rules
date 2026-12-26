update_geo() (
    # Run the existing updater against an isolated copy before committing both files.
    [ -f "$GEO_SCRIPT" ] && grep -q 'RULES_TARGET_DIR' "$GEO_SCRIPT" &&
        grep -q 'RULES_RESTART' "$GEO_SCRIPT" || {
        log "GEO 脚本缺失或不支持指定目录和禁用重启"; exit 1
    }
    command -v aria2c >/dev/null || { log "缺少 aria2c，请先安装 aria2"; exit 1; }
    prepare geo "$GEO_DIR" geoip.dat geosite.dat || exit 1
    for f in $files; do
        if [ -f "$dest/$f" ]; then cp -p "$dest/$f" "$stage/$f" || exit 1; fi
    done
    RULES_RESTART=none RULES_TARGET_DIR="$stage" sh "$GEO_SCRIPT" 8>&- || exit 1
    commit_group
)
