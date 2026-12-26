#!/bin/sh
# Input: trusted tar archive sent by the local deployment tool over SSH.
set -eu
umask 077
root=/root
target=$root/srs-manager
for x in tar flock curl sha256sum awk mktemp tee; do
    command -v "$x" >/dev/null || { echo "缺少 $x"; exit 1; }
done
exec 8>/tmp/srs-manager.lock
flock -n 8 || { echo "已有更新或部署正在执行"; exit 1; }
[ -x /etc/init.d/passwall2 ] || { echo "请先确认 /root/srs 与 PassWall2 服务路径"; exit 1; }
if [ -e "$target" ] || [ -L "$target" ]; then
    [ ! -L "$target" ] && [ -f "$target/.srs-manager" ] || { echo "目标目录已有其他文件，停止"; exit 1; }
fi
stage=$(mktemp -d "$root/.srs-deploy.XXXXXX")
trap 'rm -rf "$stage"' EXIT
trap 'exit 130' HUP INT TERM
tar -xf - -C "$stage"
cd "$stage"
sha256sum -c checksums.txt
for f in main config common update_ad update_route update_geo; do
    sh -n "$f.sh"
    chmod 700 "$f.sh"
done
mkdir -p /root/srs
touch .srs-manager
if ! grep -q RULES_RESTART /root/update_rules_ensure_aria2.sh 2>/dev/null ||
   ! grep -q RULES_TARGET_DIR /root/update_rules_ensure_aria2.sh 2>/dev/null ||
   ! command -v aria2c >/dev/null; then echo "提示：GEO 依赖未就绪，详见 README"; fi
cd "$root"
prev=''
if [ -d "$target" ]; then
    prev=$(mktemp -d "$root/.srs-previous.XXXXXX")
    mv "$target" "$prev/manager"
    echo "旧脚本备份：$prev/manager"
fi
if ! mv "$stage" "$target"; then
    if [ -n "$prev" ]; then mv "$prev/manager" "$target"; fi
    exit 1
fi
echo "脚本部署完成。规则与服务保持原状。"
