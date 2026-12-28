# iStoreOS 规则管理

仅用于已安装 PassWall2 的设备。通过 SSH 在设备上下载本目录的 manager.tar，核对与所选提交对应的 SHA256 后再安装。部署到 /root/srs-manager，首次创建 /root/srs，不自动修改 PassWall2 配置。

```sh
set -e
d=$(mktemp -d /tmp/srs-install.XXXXXX)
cd "$d"
curl -q -fsS --max-time 60 https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/istoreos/manager.tar -o manager.tar
echo 'c31b76469570b5541de926db4f334a45d3ea8361d9575edb38786e6adfd54583  manager.tar' | sha256sum -c -
tar -xf manager.tar install.sh
sh install.sh < manager.tar
```

安装后运行 `sh /root/srs-manager/main.sh`。仅下载并校验七个 SRS，不重启服务时用 `sh /root/srs-manager/main.sh --files-only`。正常菜单在规则有变化时统一重启一次。内置 geo_fetch.sh，安装与更新时若缺少 aria2c，将通过设备配置的 apk 或 opkg 软件源安装 aria2。仅更新 GEO 且不重启用 `sh /root/srs-manager/main.sh --geo-only`。从 Loyalsoldier/v2ray-rules-dat 同一版本核对官方 SHA256，通过后写入 /usr/share/v2ray/geoip.dat 和 geosite.dat。

脚本改动后运行 python istoreos/package.py 重建安装包，同时更新本文校验值。

## 历史回滚与锁定

主菜单 1、2、4 直接更新广告、分流或全部 SRS，5 同时更新 GEO。更新自动跳过已锁定组。选择 7「历史回滚与解锁」后，1–3 回滚、4–6 解锁、7–9 锁定当前版本，每组三项依次对应广告、分流、全部。回滚时选择日期，核对设备后输入 y 确认。

回滚成功即锁定。解锁只移除锁定，下次更新才同步最新规则。已同步日期表示本机核对最新版的时间，回滚日期表示所选快照。锁定保存在 /root/srs-manager-backup/state，升级或历史过期不会解除。仅本管理程序遵守锁定，其他直接写文件的程序不受控制。

[每日索引](https://github.com/houtong1993/Routing-Rules/blob/srs-history/daily.txt) 按北京时间保留今天及前 29 天的可用日期。同日取最后一次通过校验的完整记录，失败沿用表示该组构建失败，括号内为已知来源日期，短横线表示未知。普通更新无需读取索引。

历史回滚在文件变化时重启并检查服务，失败会尝试恢复。中断后如存在 /root/srs-manager-backup/pending，下次执行操作先恢复。恢复失败请保留备份，核对日志中的路径和服务状态。
