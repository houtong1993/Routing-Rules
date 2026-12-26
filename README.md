# Routing-Rules

[Alibaba 订阅](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/services/Alibaba/Alibaba.yaml) · [更新记录](https://github.com/houtong1993/Routing-Rules/actions/workflows/update.yml)

共 36 个[独立服务](services)，按 [OpenAI](groups/OpenAI)、[Global_HK](groups/Global_HK)、[Global_NoHK](groups/Global_NoHK)、[Global](groups/Global)、[China](groups/China) 汇总。GitHub Actions 读取当前分组 YAML，用 sing-box 1.14.9 编译域名规则。各组之间可能存在重复规则，分流顺序由下游决定。

订阅路径为 `https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/services/<服务名>/<服务名>.yaml`。名称区分大小写。

## sing-box 二进制订阅

广告域名和 IP 每天更新，五组分流域名每周与 YAML 同步更新。五组域名规则全部通过校验后一起发布。广告规则从 scripts/ads.sh 中的独立来源生成，降级或失败时保留上一版广告文件。分组 YAML 更新失败时沿用该组上一次成功的内容。工作流不连接路由器。

- [OpenAI_domains.srs](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/srs/OpenAI_domains.srs)
- [Global_HK_domains.srs](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/srs/Global_HK_domains.srs)
- [Global_NoHK_domains.srs](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/srs/Global_NoHK_domains.srs)
- [Global_domains.srs](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/srs/Global_domains.srs)
- [China_domains.srs](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/srs/China_domains.srs)
- [Ad_domains.srs](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/srs/Ad_domains.srs)
- [Ad_ips.srs](https://raw.githubusercontent.com/houtong1993/Routing-Rules/main/srs/Ad_ips.srs)

## 维护

- 每项服务在 services/服务名/sources.yaml 配置来源。enabled 为 false 时不请求。urls 按顺序尝试，首个完整通过校验的地址生效。GitHub Raw 的 main/master 地址返回 502、503 或 504 时，尝试同仓库同分支的 jsDelivr 缓存，内容可能稍有延迟，仍执行原有校验。不同来源取并集，仅删除完全相同的规则。
- groups/组名/members.yaml 列出服务目录名。不要直接修改输出文件。
- 支持逐行规则、同样语法的 conf 和 YAML payload。保留 DOMAIN、DOMAIN-SUFFIX、DOMAIN-KEYWORD、DOMAIN-REGEX、IP-CIDR、IP-CIDR6、IP-ASN、PROCESS-NAME 和 USER-AGENT。下游仅提取所需类型，直接用于其他客户端前请确认类型兼容性。
- 北京时间每天 04:00 构建广告规则，周一同时更新服务 YAML、分组 YAML 和五组分流 SRS。Actions 手动运行会更新全部规则。来源全部地址失败时，该服务及关联组不写入，其他成功结果照常提交，任务标为失败。UPDATED 仅随规则变更。文件无变化不提交。

使用 Python 3.12 或更高版本，在仓库根目录执行：

```sh
python -m pip install -r requirements.txt
python -m unittest discover -s tests
python scripts/build.py
```

## 数据来源与修改

每项服务的 sources.yaml 列出具体地址。保留 blackmatrix7 原订阅，按其来源说明加入可用的 ACL4SSR 与 LM-Firefly 规则。LM-Firefly 的 Twitter 文件含未对齐的网段，暂时停用该来源。以下以 Alibaba 为例。

- [ACL4SSR/ACL4SSR](https://github.com/ACL4SSR/ACL4SSR) 的 [Alibaba.list](https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/Ruleset/Alibaba.list) 和 [备用 YAML](https://raw.githubusercontent.com/ACL4SSR/ACL4SSR/master/Clash/Providers/Ruleset/Alibaba.yaml)，按 [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/) 署名，相应改编部分沿用该许可。
- [LM-Firefly/Rules](https://github.com/LM-Firefly/Rules) 的 [Alibaba.list](https://raw.githubusercontent.com/LM-Firefly/Rules/master/Domestic-Services/Alibaba.list)，未确认再分发许可，不对该部分另行授予许可。
- [blackmatrix7/ios_rule_script](https://github.com/blackmatrix7/ios_rule_script) 的 [Alibaba_Classical.yaml](https://raw.githubusercontent.com/blackmatrix7/ios_rule_script/master/rule/Clash/Alibaba/Alibaba_Classical.yaml) 作为第三个独立来源参与合并。该来源校验失败时同样保留上一版，不再单独生成对照报告。
- 处理包括去除来源注释、合并、精确去重、排序、添加统计及转换为 Classical YAML。

每次发布均按 Git 暂存区中的 7 个 SRS 文件生成 [SHA256SUMS](srs/SHA256SUMS)。下载后在文件目录执行 sha256sum -c SHA256SUMS 验证。
