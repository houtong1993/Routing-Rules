# iStoreOS 规则管理

仅用于已安装 PassWall2 的设备。通过 SSH 在设备上下载本目录的 manager.tar，核对与所选提交对应的 SHA256 后再安装。部署到 /root/srs-manager，首次创建 /root/srs，不自动修改 PassWall2 配置。

```sh
set -e
d=$(mktemp -d /tmp/srs-install.XXXXXX)
cd "$d"
curl -q -fsS --max-time 60 https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/istoreos/manager.tar -o manager.tar
echo '2e354eb6ac58ef79326f0623f2937c0d5f78c50adac404ab7befdd21a87fadb9  manager.tar' | sha256sum -c -
tar -xf manager.tar install.sh
sh install.sh < manager.tar
```

安装后运行 `sh /root/srs-manager/main.sh`。仅下载并校验七个 SRS，不重启服务时用 `sh /root/srs-manager/main.sh --files-only`。正常菜单在规则有变化时统一重启一次。内置 geo_fetch.sh，安装与更新时若缺少 aria2c，将通过设备配置的 apk 或 opkg 软件源安装 aria2。仅更新 GEO 且不重启用 `sh /root/srs-manager/main.sh --geo-only`。从 Loyalsoldier/v2ray-rules-dat 同一版本核对官方 SHA256，通过后写入 /usr/share/v2ray/geoip.dat 和 geosite.dat。

脚本改动后运行 python istoreos/package.py 重建安装包，同时更新本文校验值。
