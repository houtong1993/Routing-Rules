#!/bin/sh
export LC_ALL=C
set -u

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)" || exit 1
PROJECT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)" || exit 1
WORK_DIR="${WORK_DIR:-$PROJECT_DIR}"
mkdir -p "$WORK_DIR/srs"

OUT_DOMAIN="$WORK_DIR/srs/Ad_domains.srs"
OUT_IP="$WORK_DIR/srs/Ad_ips.srs"
TMP_DIR="$WORK_DIR/ad_rules_tmp.$$"

JQ="${JQ:-$PROJECT_DIR/Program/jq-windows-amd64.exe}"
SINGBOX="${SINGBOX:-$PROJECT_DIR/Program/sing-box.exe}"
CURL="${CURL:-curl}"

# 下载容错参数（可直接编辑，也可通过同名环境变量覆盖）
DOWNLOAD_CONNECT_TIMEOUT="${DOWNLOAD_CONNECT_TIMEOUT:-20}"
DOWNLOAD_MAX_TIME="${DOWNLOAD_MAX_TIME:-300}"
DOWNLOAD_ATTEMPTS="${DOWNLOAD_ATTEMPTS:-2}"  # 每个地址的总尝试次数（含首次）
DOWNLOAD_RETRY_DELAY="${DOWNLOAD_RETRY_DELAY:-2}"

# 2026-12-06：增加压缩、全错误重试、同源镜像回退、完整来源保护。

# ================================================================
# 用户可编辑订阅区
# 格式：名称|解析器|订阅地址
# 支持的解析器：clash、domain_suffix、hagezi（兼容别名）、domain_exact、yoyo
# 删除整行或在行首加 # 即可停用来源；不要删除两个 EOF 标记。
# ================================================================
write_embedded_source_config() {
    cat <<'EOF'
Blackmatrix7|clash|https://cdn.jsdelivr.net/gh/blackmatrix7/ios_rule_script@master/rule/Clash/Advertising/Advertising_Classical.yaml
AWAvenue|clash|https://gcore.jsdelivr.net/gh/TG-Twilight/AWAvenue-Ads-Rule@main/Filters/AWAvenue-Ads-Rule-Clash.yaml
Claire|clash|https://gcore.jsdelivr.net/gh/Claire9518/filters@main/rules/adblockmihomolite.yaml
HaGeZi|hagezi|https://cdn.jsdelivr.net/gh/hagezi/dns-blocklists@latest/wildcard/pro-onlydomains.txt
#217heidai Lite|domain_suffix|https://raw.githubusercontent.com/217heidai/adblockfilters/main/rules/adblockdomainlite.txt
#ShadowWhisperer Ads Exact|domain_exact|https://raw.githubusercontent.com/ShadowWhisperer/BlockLists/master/Lists/Ads
#Frogeye First-party Only|domain_exact|https://hostfiles.frogeye.fr/firstparty-only-trackers.txt
Yoyo Ad IPs|yoyo|https://pgl.yoyo.org/adservers/iplist.php?ipformat=plain&showintro=0&mimetype=plaintext
EOF
}
# ========================== 编辑区结束 ===========================

WARNING_COUNT=0
WARNINGS=""
UPDATED_COUNT=0
FAILED_SOURCES=0
SUCCESS_SOURCES=0

add_warning() {
    WARNING_COUNT=$((WARNING_COUNT + 1))
    WARNINGS="${WARNINGS}\n  - $*"
}

cleanup() {
    case "$TMP_DIR" in
        "$WORK_DIR"/ad_rules_tmp.*)
            [ ! -d "$TMP_DIR" ] || rm -rf -- "$TMP_DIR"
            ;;
    esac
}
trap cleanup EXIT
trap 'exit 130' HUP INT TERM

finish() {
    status=$1
    if [ "$WARNING_COUNT" -gt 0 ]; then
        echo "========================================="
        echo " ⚠ 本次构建警告汇总 ($WARNING_COUNT)"
        echo "========================================="
        printf '%b\n' "$WARNINGS"
        echo "========================================="
        if [ -t 0 ]; then
            printf '存在警告，按回车键关闭窗口...'
            IFS= read -r _pause_answer || true
        fi
    fi
    exit "$status"
}

line_count() {
    if [ -s "$1" ]; then
        wc -l < "$1" | tr -d ' '
    else
        echo 0
    fi
}

# 仅对已知 jsDelivr GitHub 地址构造同路径备用地址。
# @latest 是 jsDelivr 的版本选择语义，不可直接替换为 GitHub 的 latest 分支。
download_source() {
    dl_name=$1
    dl_url=$2
    dl_target=$3
    dl_parser=$4
    dl_prefix=$5
    dl_file="$dl_target.download"
    dl_clean="$dl_target.clean"

    set -- "$dl_url"
    case "$dl_url" in
        https://cdn.jsdelivr.net/gh/*)
            dl_path=${dl_url#https://cdn.jsdelivr.net/gh/}
            set -- "$@" "https://gcore.jsdelivr.net/gh/$dl_path"
            ;;
        https://gcore.jsdelivr.net/gh/*)
            dl_path=${dl_url#https://gcore.jsdelivr.net/gh/}
            set -- "$@" "https://cdn.jsdelivr.net/gh/$dl_path"
            ;;
        *) dl_path= ;;
    esac
    case "$dl_path" in
        *@master/*|*@main/*)
            dl_repo=${dl_path%%@*}
            dl_ref_path=${dl_path#*@}
            set -- "$@" "https://raw.githubusercontent.com/$dl_repo/$dl_ref_path"
            ;;
    esac

    for dl_candidate do
        dl_try=1
        while [ "$dl_try" -le "$DOWNLOAD_ATTEMPTS" ]; do
            rm -f -- "$dl_file" "$dl_clean" "$dl_target" \
                "${dl_prefix}_suffix.txt" "${dl_prefix}_domain.txt" \
                "${dl_prefix}_keyword.txt" "${dl_prefix}_ip.txt" \
                "${dl_prefix}_unknown.txt" || return 1
            echo "  -> 下载 $dl_name [$dl_try/$DOWNLOAD_ATTEMPTS]: $dl_candidate"
            # 手动重试全部 curl 错误（含 28、35、56），每次从头下载，
            # 不依赖较新 curl 的 --retry-all-errors，也不拼接不完整文件。
            if "$CURL" -fL -sS --compressed \
                --connect-timeout "$DOWNLOAD_CONNECT_TIMEOUT" \
                --max-time "$DOWNLOAD_MAX_TIME" \
                -o "$dl_file" \
                -w '     HTTP=%{http_code} SIZE=%{size_download} bytes SPEED=%{speed_download} B/s TIME=%{time_total}s\n' \
                "$dl_candidate"; then
                if [ -s "$dl_file" ] && \
                    ! head -n 8 "$dl_file" | grep -Eiq '^[[:space:]]*(<!doctype[[:space:]]+html|<html([[:space:]>]|$))' && \
                    sed 's/#.*//g' "$dl_file" > "$dl_clean" && \
                    tr -dc '[:print:]\n' < "$dl_clean" > "$dl_target" && \
                    [ -s "$dl_target" ]; then
                    if "$dl_parser" "$dl_name" "$dl_target" "$dl_prefix"; then
                        echo "  ✅ $dl_name 下载并解析成功"
                        [ "$dl_candidate" = "$dl_url" ] || echo "     已使用备用地址。"
                        rm -f -- "$dl_file" "$dl_clean"
                        return 0
                    fi
                    echo "     内容解析失败，尝试重新下载或备用地址。"
                else
                    echo "     空文件、HTML 响应或内容清洗失败。"
                fi
            else
                dl_rc=$?
                echo "     curl 退出码: $dl_rc"
            fi
            rm -f -- "$dl_file" "$dl_clean" "$dl_target"
            dl_try=$((dl_try + 1))
            if [ "$dl_try" -le "$DOWNLOAD_ATTEMPTS" ]; then
                sleep "$DOWNLOAD_RETRY_DELAY"
            fi
        done
        echo "     当前地址尝试用尽。"
    done
    add_warning "$dl_name 的全部下载地址均失败；本次不会覆盖旧 SRS。"
    return 1
}

parse_clash_source() {
    source_name=$1
    input_file=$2
    prefix=$3

    awk -F ',' '/^[[:space:]]*- DOMAIN-SUFFIX,/ {print $2}' "$input_file" \
        | tr -d "\"' " > "${prefix}_suffix.txt"
    grep -E "^[[:space:]]*- [\"']?[+][.]" "$input_file" 2>/dev/null \
        | sed 's/^[[:space:]]*- //g' | tr -d "\"' " \
        | sed 's/^+//; s/^[.]//' >> "${prefix}_suffix.txt" || true

    awk -F ',' '/^[[:space:]]*- DOMAIN,/ {print $2}' "$input_file" \
        | tr -d "\"' " > "${prefix}_domain.txt"
    grep -E "^[[:space:]]*- [\"']?[a-zA-Z0-9]" "$input_file" 2>/dev/null \
        | grep -Ev "^[[:space:]]*- [\"']?(DOMAIN(-[A-Z-]+)?|IP-CIDR6?)," \
        | sed 's/^[[:space:]]*- //g' | tr -d "\"' " \
        >> "${prefix}_domain.txt" || true

    awk -F ',' '/^[[:space:]]*- DOMAIN-KEYWORD,/ {print $2}' "$input_file" \
        | tr -d "\"' " | awk 'length($0)>2' > "${prefix}_keyword.txt"
    awk -F ',' '/^[[:space:]]*- IP-CIDR,/ {print $2}' "$input_file" \
        | tr -d "\"' " | grep -v ':' > "${prefix}_ip.txt" || true

    payload_count=$(grep -Ec '^[[:space:]]*- ' "$input_file" 2>/dev/null || true)
    suffix_count=$(line_count "${prefix}_suffix.txt")
    domain_count=$(line_count "${prefix}_domain.txt")
    keyword_count=$(line_count "${prefix}_keyword.txt")
    ip_count=$(line_count "${prefix}_ip.txt")
    ignored_ipv6=$(grep -Ec '^[[:space:]]*- IP-CIDR6,' "$input_file" 2>/dev/null || true)
    recognized_count=$((suffix_count + domain_count + keyword_count + ip_count + ignored_ipv6))
    unknown_count=$((payload_count - recognized_count))
    [ "$unknown_count" -ge 0 ] || unknown_count=0

    if [ $((suffix_count + domain_count + keyword_count + ip_count)) -eq 0 ]; then
        add_warning "$source_name 未解析出可用规则，已跳过该来源。"
        return 1
    fi
    if [ "$unknown_count" -gt 0 ]; then
        add_warning "$source_name 有 $unknown_count 行 payload 格式未识别。"
    fi

    printf '%s|%s|%s|%s|%s|%s\n' "$source_name" "$domain_count" \
        "$suffix_count" "$keyword_count" "$ip_count" "$unknown_count" >> source_stats.txt
    return 0
}

parse_domain_suffix_source() {
    source_name=$1
    input_file=$2
    prefix=$3

    # 裸域名形式的通配/后缀列表统一写入 domain_suffix。
    # 适用于 HaGeZi onlydomains 和 217heidai Lite domain list。
    awk -v invalid_file="${prefix}_unknown.txt" '
    {
        line = tolower($0)
        sub(/^[[:space:]]+/, "", line)
        sub(/[[:space:]]+$/, "", line)
        if (line == "" || line ~ /^[#!]/) next

        if (line ~ /^[a-z0-9_.-]+$/ && line ~ /[.]/) {
            sub(/[.]$/, "", line)
            print line
        } else {
            print line > invalid_file
        }
    }
    ' "$input_file" > "${prefix}_suffix.txt"

    : > "${prefix}_domain.txt"
    : > "${prefix}_keyword.txt"
    : > "${prefix}_ip.txt"
    [ -e "${prefix}_unknown.txt" ] || : > "${prefix}_unknown.txt"

    suffix_count=$(line_count "${prefix}_suffix.txt")
    unknown_count=$(line_count "${prefix}_unknown.txt")

    if [ "$suffix_count" -eq 0 ]; then
        add_warning "$source_name 未解析出有效域名后缀规则，已跳过该来源。"
        return 1
    fi
    if [ "$unknown_count" -gt 0 ]; then
        add_warning "$source_name 有 $unknown_count 行不是预期的裸域名格式，已忽略。"
    fi

    printf '%s|0|%s|0|0|%s\n' \
        "$source_name" "$suffix_count" "$unknown_count" >> source_stats.txt
    return 0
}

parse_domain_exact_source() {
    source_name=$1
    input_file=$2
    prefix=$3

    # 裸域名逐条精准匹配：只写入 domain，不扩大为 domain_suffix。
    # 适用于 ShadowWhisperer Ads、Frogeye First-party Only 这类需保留精准语义的裸域名清单。
    awk -v invalid_file="${prefix}_unknown.txt" '
    {
        line = tolower($0)
        sub(/^[[:space:]]+/, "", line)
        sub(/[[:space:]]+$/, "", line)
        if (line == "" || line ~ /^[#!]/) next

        if (line ~ /^[a-z0-9_.-]+$/ && line ~ /[.]/ &&
            line !~ /^([0-9]{1,3}[.]){3}[0-9]{1,3}$/) {
            sub(/[.]$/, "", line)
            print line
        } else {
            print line > invalid_file
        }
    }
    ' "$input_file" > "${prefix}_domain.txt"

    : > "${prefix}_suffix.txt"
    : > "${prefix}_keyword.txt"
    : > "${prefix}_ip.txt"
    [ -e "${prefix}_unknown.txt" ] || : > "${prefix}_unknown.txt"

    domain_count=$(line_count "${prefix}_domain.txt")
    unknown_count=$(line_count "${prefix}_unknown.txt")
    if [ "$domain_count" -eq 0 ]; then
        add_warning "$source_name 未解析出有效精准域名，已跳过该来源。"
        return 1
    fi
    if [ "$unknown_count" -gt 0 ]; then
        add_warning "$source_name 有 $unknown_count 行不是预期的裸域名格式，已忽略。"
    fi

    printf '%s|%s|0|0|0|%s\n' \
        "$source_name" "$domain_count" "$unknown_count" >> source_stats.txt
    return 0
}

parse_yoyo_source() {
    source_name=$1
    input_file=$2
    prefix=$3

    : > "${prefix}_suffix.txt"
    : > "${prefix}_domain.txt"
    : > "${prefix}_keyword.txt"

    # Yoyo 官方接口返回单个 IPv4。严格校验、排除非公网地址并规范化为 /32，
    # 避免把共享云/CDN 地址擅自扩大成 /24 或更大的网段。
    awk -v invalid_file="${prefix}_unknown.txt" '
    function reject(a,b,c,d) {
        if (a == 0 || a == 10 || a == 127 || a >= 224) return 1
        if (a == 100 && b >= 64 && b <= 127) return 1
        if (a == 169 && b == 254) return 1
        if (a == 172 && b >= 16 && b <= 31) return 1
        if (a == 192 && b == 0 && (c == 0 || c == 2)) return 1
        if (a == 192 && b == 88 && c == 99) return 1
        if (a == 192 && b == 168) return 1
        if (a == 198 && (b == 18 || b == 19)) return 1
        if (a == 198 && b == 51 && c == 100) return 1
        if (a == 203 && b == 0 && c == 113) return 1
        return 0
    }
    {
        line = $0
        sub(/^[[:space:]]+/, "", line)
        sub(/[[:space:]]+$/, "", line)
        if (line == "") next

        n = split(line, octet, ".")
        valid = (n == 4)
        for (i = 1; valid && i <= 4; i++) {
            if (octet[i] !~ /^[0-9]+$/ || octet[i] + 0 > 255) valid = 0
        }
        if (valid && !reject(octet[1]+0, octet[2]+0, octet[3]+0, octet[4]+0)) {
            printf "%d.%d.%d.%d/32\n", octet[1], octet[2], octet[3], octet[4]
        } else {
            print line > invalid_file
        }
    }
    ' "$input_file" > "${prefix}_ip.txt"
    [ -e "${prefix}_unknown.txt" ] || : > "${prefix}_unknown.txt"

    ip_count=$(line_count "${prefix}_ip.txt")
    unknown_count=$(line_count "${prefix}_unknown.txt")
    if [ "$ip_count" -eq 0 ]; then
        add_warning "$source_name 未解析出有效公网 IPv4，已跳过该来源。"
        return 1
    fi
    if [ "$unknown_count" -gt 0 ]; then
        add_warning "$source_name 有 $unknown_count 行不是有效公网 IPv4，已忽略。"
    fi

    printf '%s|0|0|0|%s|%s\n' \
        "$source_name" "$ip_count" "$unknown_count" >> source_stats.txt
    return 0
}

append_parsed_source() {
    prefix=$1
    for category in suffix domain keyword ip; do
        source_file="${prefix}_${category}.txt"
        target_file="all_${category}.txt"
        if [ -s "$source_file" ]; then
            cat "$source_file" >> "$target_file" || return 1
            printf '\n' >> "$target_file" || return 1
        fi
    done
}

mkdir -p "$WORK_DIR" || {
    echo "❌ 无法创建工作目录: $WORK_DIR" >&2
    exit 1
}
mkdir "$TMP_DIR" || {
    echo "❌ 无法创建临时目录: $TMP_DIR" >&2
    exit 1
}
cd "$TMP_DIR" || exit 1

: > source_stats.txt
: > all_suffix.txt
: > all_domain.txt
: > all_keyword.txt
: > all_ip.txt

for download_value in "$DOWNLOAD_CONNECT_TIMEOUT" "$DOWNLOAD_MAX_TIME" "$DOWNLOAD_ATTEMPTS" "$DOWNLOAD_RETRY_DELAY"; do
    case "$download_value" in
        ''|*[!0-9]*) add_warning "下载参数必须为非负整数。"; finish 1 ;;
    esac
done
if [ "$DOWNLOAD_CONNECT_TIMEOUT" -le 0 ] || [ "$DOWNLOAD_MAX_TIME" -le 0 ] || [ "$DOWNLOAD_ATTEMPTS" -le 0 ]; then
    add_warning "连接超时、下载超时和尝试次数必须大于 0。"
    finish 1
fi
if ! command -v "$CURL" >/dev/null 2>&1; then
    add_warning "找不到 curl: $CURL"
    finish 1
fi
echo "  -> 下载工具: $(command -v "$CURL")"
echo "  -> 单次下载上限: ${DOWNLOAD_MAX_TIME}s；每个地址尝试: $DOWNLOAD_ATTEMPTS 次"

echo "▶ [1/7] 正在按可编辑清单独立下载与校验上游..."
configured_count=0
if write_embedded_source_config > active_sources.conf; then
    source_index=0
    source_name=
    source_parser=
    source_url=
    source_extra=
    while IFS='|' read -r source_name source_parser source_url source_extra \
        || [ -n "${source_name}${source_parser}${source_url}${source_extra}" ]; do
        source_name=$(printf '%s' "$source_name" | sed 's/\r$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
        source_parser=$(printf '%s' "$source_parser" | sed 's/\r$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
        source_url=$(printf '%s' "$source_url" | sed 's/\r$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
        source_extra=$(printf '%s' "$source_extra" | sed 's/\r$//; s/^[[:space:]]*//; s/[[:space:]]*$//')
        case "$source_name" in
            ''|'#'*) continue ;;
        esac

        source_index=$((source_index + 1))
        if [ -n "$source_extra" ] || [ -z "$source_parser" ] || [ -z "$source_url" ]; then
            add_warning "订阅清单第 $source_index 个有效行格式不完整: $source_name"
            FAILED_SOURCES=$((FAILED_SOURCES + 1))
            continue
        fi

        source_prefix="source_$source_index"
        case "$source_parser" in
            clash) parser_function=parse_clash_source ;;
            hagezi|domain_suffix) parser_function=parse_domain_suffix_source ;;
            domain_exact) parser_function=parse_domain_exact_source ;;
            yoyo) parser_function=parse_yoyo_source ;;
            *)
                add_warning "$source_name 使用未知解析器 '$source_parser'。"
                FAILED_SOURCES=$((FAILED_SOURCES + 1))
                continue
                ;;
        esac
        configured_count=$((configured_count + 1))
        if download_source "$source_name" "$source_url" "${source_prefix}.raw" \
            "$parser_function" "$source_prefix" && append_parsed_source "$source_prefix"; then
            SUCCESS_SOURCES=$((SUCCESS_SOURCES + 1))
        else
            FAILED_SOURCES=$((FAILED_SOURCES + 1))
        fi
    done < active_sources.conf
else
    add_warning "无法读取脚本内嵌订阅清单；旧 SRS 将保持不变。"
    finish 1
fi

if [ "$configured_count" -eq 0 ]; then
    add_warning "订阅清单中没有可处理的订阅；旧 SRS 将保持不变。"
    finish 1
else
    echo "  -> 本次启用订阅: $configured_count 个"
fi

echo "  -> 已成功解析: $SUCCESS_SOURCES/$configured_count；失败或无效来源: $FAILED_SOURCES"
if [ "$FAILED_SOURCES" -gt 0 ] || [ "$SUCCESS_SOURCES" -ne "$configured_count" ]; then
    add_warning "存在未成功解析的启用来源；为避免规则缩水，本次取消编译与替换。"
    echo "❌ 更新取消：旧 Ad_domains.srs 与 Ad_ips.srs 保持不变。"
    finish 1
fi

echo "▶ [2/7] 正在归一化并分类域名与 IPv4 规则..."
awk 'NF>0 && /[.]/' all_suffix.txt | sort -u > temp_suffix_1.txt
awk 'NF>0' all_domain.txt | sort -u > temp_domain_1.txt
awk 'length($0)>2' all_keyword.txt | sort -u > raw_keyword.txt

grep -E '^([0-9]{1,3}[.]){3}[0-9]{1,3}$' temp_domain_1.txt >> all_ip.txt 2>/dev/null || true
sed -i -E '/^([0-9]{1,3}[.]){3}[0-9]{1,3}$/d' temp_domain_1.txt
awk 'NF>0' all_ip.txt > raw_ips.txt
awk 'NF>0 { if ($0 !~ /\//) print $0 "/32"; else print }' raw_ips.txt \
    | sort -u > clean_ipv4.txt
cp clean_ipv4.txt clean_ips.txt

count_raw_kw=$(line_count raw_keyword.txt)
count_raw_suf=$(line_count temp_suffix_1.txt)
count_raw_dom=$(line_count temp_domain_1.txt)
count_raw_ip=$(line_count raw_ips.txt)

echo "▶ [3/7] 执行 Keyword 自噬剪枝..."
awk '{ print length($0), $0 }' raw_keyword.txt | sort -n | cut -d ' ' -f 2- > sorted_kw.txt
awk '
{
    is_redundant = 0
    for (i=1; i<=count; i++) {
        if (index($0, kw[i]) > 0) {
            is_redundant = 1
            break
        }
    }
    if (!is_redundant) {
        kw[++count] = $0
        print $0
    }
}' sorted_kw.txt > clean_keyword.txt

echo "▶ [4/7] 执行 Keyword 跨维过滤..."
if [ -s clean_keyword.txt ]; then
    grep -v -F -f clean_keyword.txt temp_suffix_1.txt > temp_suffix_2.txt || true
    grep -v -F -f clean_keyword.txt temp_domain_1.txt > temp_domain_2.txt || true
else
    cp temp_suffix_1.txt temp_suffix_2.txt
    cp temp_domain_1.txt temp_domain_2.txt
fi

echo "▶ [5/7] 执行全局逆向基数树剪枝..."
awk '{ rev=""; for(i=length($0); i>0; i--) rev=rev substr($0,i,1); print rev "." }' \
    temp_suffix_2.txt | sort > tree_suffix_raw.txt
awk '
BEGIN { current_prefix = "IMPOSSIBLE_PREFIX" }
{
    if (index($1, current_prefix) != 1) {
        current_prefix = $1
        str = substr($1, 1, length($1)-1)
        rev = ""
        for(i=length(str); i>0; i--) rev = rev substr(str, i, 1)
        print rev
    }
}' tree_suffix_raw.txt > clean_suffix.txt

awk '{ rev=""; for(i=length($0); i>0; i--) rev=rev substr($0,i,1); print rev ".\t1_suffix" }' \
    clean_suffix.txt > reverse_tree.txt
awk '{ rev=""; for(i=length($0); i>0; i--) rev=rev substr($0,i,1); print rev ".\t2_domain" }' \
    temp_domain_2.txt >> reverse_tree.txt
sort reverse_tree.txt | awk '
BEGIN { current_prefix = "IMPOSSIBLE_PREFIX" }
{
    if ($2 == "1_suffix") {
        if (index($1, current_prefix) != 1) current_prefix = $1
    } else if ($2 == "2_domain" && index($1, current_prefix) != 1) {
        str = substr($1, 1, length($1)-1)
        rev = ""
        for(i=length(str); i>0; i--) rev = rev substr(str, i, 1)
        print rev
    }
}' > clean_domain.txt

count_clean_kw=$(line_count clean_keyword.txt)
count_clean_suf=$(line_count clean_suffix.txt)
count_clean_dom=$(line_count clean_domain.txt)
count_clean_ip=$(line_count clean_ipv4.txt)
removed_kw=$((count_raw_kw - count_clean_kw))
removed_suf=$((count_raw_suf - count_clean_suf))
removed_dom=$((count_raw_dom - count_clean_dom))
removed_ip=$((count_raw_ip - count_clean_ip))

echo "▶ [6/7] 输出来源统计与覆盖守恒结果..."
echo "========================================="
echo " 📊 分来源解析统计"
echo "========================================="
printf ' %-14s %10s %10s %10s %10s %8s\n' "Source" "Domain" "Suffix" "Keyword" "IPv4" "Unknown"
while IFS='|' read -r stat_name stat_dom stat_suf stat_kw stat_ip stat_unknown; do
    [ -n "$stat_name" ] || continue
    printf ' %-14s %10s %10s %10s %10s %8s\n' "$stat_name" "$stat_dom" \
        "$stat_suf" "$stat_kw" "$stat_ip" "$stat_unknown"
done < source_stats.txt
echo "========================================="
echo " [Keyword] $count_raw_kw -> $count_clean_kw  (等价覆盖删除 $removed_kw)"
echo " [Suffix]  $count_raw_suf -> $count_clean_suf  (等价覆盖删除 $removed_suf)"
echo " [Domain]  $count_raw_dom -> $count_clean_dom  (等价覆盖删除 $removed_dom)"
echo " [IPv4]    $count_raw_ip -> $count_clean_ip  (重复归一删除 $removed_ip)"
echo "========================================="

echo "▶ [7/7] 在临时路径编译并安全替换 SRS..."
DOMAIN_READY=0
IP_READY=0
COMPILE_FAILED=0
if [ ! -x "$JQ" ]; then
    add_warning "jq 不存在或不可执行: $JQ；旧 SRS 已保留。"
elif [ ! -x "$SINGBOX" ]; then
    add_warning "sing-box 不存在或不可执行: $SINGBOX；旧 SRS 已保留。"
else
    if [ -s clean_suffix.txt ] || [ -s clean_domain.txt ] || [ -s clean_keyword.txt ]; then
        if "$JQ" -n --rawfile suffixes clean_suffix.txt \
            --rawfile domains clean_domain.txt \
            --rawfile keywords clean_keyword.txt \
            '{version:2,rules:[{domain_suffix:($suffixes|split("\n")|map(select(length>0))),domain:($domains|split("\n")|map(select(length>0))),domain_keyword:($keywords|split("\n")|map(select(length>0)))}|with_entries(select(.value|length>0))]}' \
            > custom_domains.json \
            && [ -s custom_domains.json ] \
            && "$SINGBOX" rule-set compile custom_domains.json -o domain_output.new.srs \
            && [ -s domain_output.new.srs ]; then
            DOMAIN_READY=1
        else
            add_warning "域名 JSON 生成或 SRS 编译失败。"
            COMPILE_FAILED=1
        fi
    else
        add_warning "没有可用域名规则，旧域名 SRS 已保留。"
    fi

    if [ -s clean_ips.txt ]; then
        if "$JQ" -n --rawfile ips clean_ips.txt \
            '{version:2,rules:[{ip_cidr:($ips|split("\n")|map(select(length>0)))}]}' \
            > custom_ips.json \
            && [ -s custom_ips.json ] \
            && "$SINGBOX" rule-set compile custom_ips.json -o ip_output.new.srs \
            && [ -s ip_output.new.srs ]; then
            IP_READY=1
        else
            add_warning "IPv4 JSON 生成或 SRS 编译失败。"
            COMPILE_FAILED=1
        fi
    else
        add_warning "没有可用 IPv4 规则，旧 IPv4 SRS 已保留。"
    fi
fi

# 在全部待更新文件成功编译之后，才允许发布。
if [ "$COMPILE_FAILED" -gt 0 ]; then
    add_warning "编译未全部成功，取消替换；旧 SRS 保持不变。"
    finish 1
fi
if [ "$DOMAIN_READY" -eq 1 ]; then
    if mv -f domain_output.new.srs "$OUT_DOMAIN"; then
        UPDATED_COUNT=$((UPDATED_COUNT + 1))
        echo "✅ 域名规则已安全替换: $OUT_DOMAIN"
    else
        add_warning "无法替换域名 SRS；取消后续发布。"
        finish 1
    fi
fi
if [ "$IP_READY" -eq 1 ]; then
    if mv -f ip_output.new.srs "$OUT_IP"; then
        UPDATED_COUNT=$((UPDATED_COUNT + 1))
        echo "✅ IPv4 规则已安全替换: $OUT_IP"
    else
        add_warning "无法替换 IPv4 SRS，旧 IPv4 文件已保留。"
    fi
fi

if [ "$UPDATED_COUNT" -eq 0 ]; then
    [ "$WARNING_COUNT" -gt 0 ] || add_warning "本次没有生成任何有效 SRS。"
    echo "❌ 构建失败：没有更新任何 SRS。"
    finish 1
elif [ "$WARNING_COUNT" -gt 0 ]; then
    echo "⚠ 降级构建完成：已更新 $UPDATED_COUNT 个 SRS，详见警告。"
    finish 2
else
    echo "🎉 完整构建成功：已更新域名与 IPv4 SRS。"
    finish 0
fi
