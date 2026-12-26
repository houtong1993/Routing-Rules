# Routing-Rules

[Alibaba 订阅](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/services/Alibaba/Alibaba.yaml) · [更新记录](https://github.com/houtong1993/Routing-Rules/actions/workflows/update.yml)

当前为 Alibaba 样板。**China 仅包含 Alibaba，请勿替换完整 China 分组。** 现有 SH 脚本继续负责域名、IP 提取和 SRS 编译。切换订阅前请核对原有规则覆盖情况。

## 维护

- 每项服务在 services/服务名/sources.yaml 配置来源。enabled 为 false 时不请求。urls 按顺序尝试，首个完整通过校验的地址生效。不同来源取并集，仅删除完全相同的规则。
- groups/组名/members.yaml 列出服务目录名。不要直接修改输出文件。
- 支持逐行 Classical 规则、同样语法的 conf 和 YAML payload。支持 DOMAIN、DOMAIN-SUFFIX、DOMAIN-KEYWORD、DOMAIN-REGEX、IP-CIDR、IP-CIDR6 和 PROCESS-NAME。其他类型需先扩展校验器。
- 每天北京时间 04:00 计划运行，也可在 Actions 手动运行。来源全部地址失败时，该服务及关联组不写入，其他成功结果照常提交，任务标为失败。UPDATED 仅随规则变更。文件无变化不提交。

使用 Python 3.12 或更高版本，在仓库根目录执行：

```sh
python -m pip install -r requirements.txt
python -m unittest discover -s tests
python scripts/build.py
```

## 数据来源与修改

- [ACL4SSR/ACL4SSR](https://github.com/ACL4SSR/ACL4SSR) 的 [Alibaba.list](https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/Ruleset/Alibaba.list) 和 [备用 YAML](https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/Providers/Ruleset/Alibaba.yaml)，按 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) 署名，相应改编部分沿用该许可。
- [LM-Firefly/Rules](https://github.com/LM-Firefly/Rules) 的 [Alibaba.list](https://raw.githubusercontent.com/LM-Firefly/Rules/master/Domestic-Services/Alibaba.list)，未确认再分发许可，不对该部分另行授予许可。
- [blackmatrix7/ios_rule_script](https://github.com/blackmatrix7/ios_rule_script) 的 [Alibaba_Classical.yaml](https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Clash/Alibaba/Alibaba_Classical.yaml) 作为第三个独立来源参与合并。该来源校验失败时同样保留上一版，不再单独生成对照报告。
- 处理包括去除来源注释、合并、精确去重、排序、添加统计及转换为 Classical YAML。
