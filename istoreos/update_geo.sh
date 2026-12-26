update_geo() (
    # Run the existing updater against an isolated copy before committing both files.
    [ -f "$GEO_SCRIPT" ] && grep -q 'RULES_TARGET_DIR' "$GEO_SCRIPT" &&
        grep -q 'RULES_RESTART' "$GEO_SCRIPT" || {
        log "GEO 脚本缺失或不支持指定目录和禁用重启"; exit 1
    }
    mkdir -p "$GEO_DIR" || exit 1
    exec 9>"$GEO_DIR/.update-rules.lock" || exit 1
    flock -n 9 || { log "另一 GEO 更新正在执行"; exit 1; }
    prepare geo "$GEO_DIR" geoip.dat geosite.dat || exit 1
    for f in $files; do
        if [ -f "$dest/$f" ]; then cp -p "$dest/$f" "$stage/$f" || exit 1; fi
    done
    RULES_RESTART=none RULES_TARGET_DIR="$stage" sh "$GEO_SCRIPT" 8>&- || exit 1
    commit_group
)
