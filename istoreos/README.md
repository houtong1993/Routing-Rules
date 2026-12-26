# iStoreOS 规则管理

仅用于已安装 PassWall2 的设备。通过 SSH 在设备上下载本目录的 manager.tar，核对与所选提交对应的 SHA256 后再安装。部署到 /root/srs-manager，首次创建 /root/srs，不自动修改 PassWall2 配置。

```sh
set -e
d=$(mktemp -d /tmp/srs-install.XXXXXX)
cd "$d"
curl -q -fsS --max-time 60 https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/istoreos/manager.tar -o manager.tar
echo '8df69be4dde1de8042f661c334b52902295c07c9e14b2ffbda79b817ccbff70b  manager.tar' | sha256sum -c -
tar -xf manager.tar install.sh
sh install.sh < manager.tar
```

安装后运行 `sh /root/srs-manager/main.sh`。仅下载并校验七个 SRS，不重启服务时用 `sh /root/srs-manager/main.sh --files-only`。正常菜单在规则有变化时统一重启一次。GEO 功能另需已有的 /root/update_rules_ensure_aria2.sh（支持 RULES_RESTART 和 RULES_TARGET_DIR）及 aria2c。

脚本改动后运行 python istoreos/package.py 重建安装包，同时更新本文校验值。
