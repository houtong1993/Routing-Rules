#!/bin/bash
# Compile the current checkout's aggregate YAML files in deterministic order.
export LC_ALL=C
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)" || exit 1
PROJECT_DIR="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)" || exit 1
WORK_DIR="${WORK_DIR:-$PROJECT_DIR}"
JQ="${JQ:-$PROJECT_DIR/Program/jq-windows-amd64.exe}"
SINGBOX="${SINGBOX:-$PROJECT_DIR/Program/sing-box.exe}"

# 更新保护。删除大量订阅等预期内的大幅缩减，可临时使用：
#   ALLOW_RULE_COUNT_DROP=true bash scripts/domains.sh
MIN_RETAIN_PERCENT="${MIN_RETAIN_PERCENT:-60}"
ALLOW_RULE_COUNT_DROP="${ALLOW_RULE_COUNT_DROP:-false}"
AUDIT_DIR="${AUDIT_DIR:-$WORK_DIR/srs/audit}"

# Sing-box 二进制规则集格式版本：v2 优化了 domain_suffix 的内存占用。
RULE_SET_VERSION=2

# 暂时关闭 IP-CIDR 的提取和 SRS 编译；改为 true 即可恢复。
GENERATE_IP=false

# ------------------------- 分组配置区 -----------------------------
# 这里决定执行哪些组；删除一项即可停用该组，增加一项即可启用新组。
RULE_GROUPS=(
    OpenAI
    Global_HK
    Global_NoHK
    Global
    China
)

for group in "${RULE_GROUPS[@]}"; do
    declare -a "${group}_urls"
    declare -n inputs="${group}_urls"
    inputs=("$PROJECT_DIR/groups/$group/$group.yaml")
    unset -n inputs
done
count_nonempty_lines() {
    awk 'NF { count++ } END { print count + 0 }' "$1"
}

sha256_file() {
    sha256sum "$1" | awk '{ print $1 }'
}

count_domain_rules_json() {
    "$JQ" -r '
      def field_count:
        if . == null then 0 elif type == "array" then length else 1 end;
      [
        .rules[]? |
        (.domain | field_count) +
        (.domain_suffix | field_count) +
        (.domain_keyword | field_count) +
        (.domain_regex | field_count)
      ] | add // 0
    ' < "$1" | tr -d '\r'
}

count_ip_rules_json() {
    "$JQ" -r '
      def field_count:
        if . == null then 0 elif type == "array" then length else 1 end;
      [.rules[]? | (.ip_cidr | field_count)] | add // 0
    ' < "$1" | tr -d '\r'
}

copy_input() {
    cp "$1" "$2" && printf 'local\ttext/yaml\t%s\n' "$1" > "$3"
}
extract_rule_values() {
    local rule_type="$1"
    local input_file="$2"
    local output_file="$3"

    awk -v wanted="$rule_type" '
      {
        line = $0
        sub(/\r$/, "", line)
        if (match(line, "^[[:space:]]*-[[:space:]]*" wanted ",[[:space:]]*")) {
          value = substr(line, RSTART + RLENGTH)
          sub(/^[[:space:]]+/, "", value)
          sub(/[[:space:]]+$/, "", value)
          if ((substr(value, 1, 1) == "\"" && substr(value, length(value), 1) == "\"") ||
              (substr(value, 1, 1) == "\047" && substr(value, length(value), 1) == "\047")) {
            value = substr(value, 2, length(value) - 2)
          }
          if (length(value) > 0) print value
        }
      }
    ' "$input_file" | sort -u > "$output_file"
}

validate_source_file() {
    local source_file="$1"
    local content_type="${2,,}"
    local recognized_count

    [[ -s "$source_file" ]] || return 1
    grep -Eq '^[[:space:]]*payload:[[:space:]]*$' "$source_file" || return 1
    if grep -Eiq '<(!doctype[[:space:]]+html|html([[:space:]>]))' "$source_file"; then
        return 1
    fi

    case "$content_type" in
        ""|text/*|application/octet-stream*|application/yaml*|application/x-yaml*) ;;
        *) return 1 ;;
    esac

    recognized_count="$(grep -Ec '^[[:space:]]*-[[:space:]]*(DOMAIN|DOMAIN-SUFFIX|DOMAIN-KEYWORD|DOMAIN-REGEX|IP-CIDR|IP-CIDR6|IP-ASN),' "$source_file" || true)"
    ((recognized_count > 0))
}

# TXT 与 TSV 数据行一一对应，只展示冲突，不改变分流。
export_conflict_txt() (
    local report="$SCRIPT_DIR/cross_group_conflicts.txt"
    local tmp="$report.tmp.$$"
    trap 'rm -f -- "$tmp"' EXIT
    awk -F '\t' '
      BEGIN {
        prefix["domain"] = "full:"
        prefix["suffix"] = "domain:"
        prefix["keyword"] = "keyword:"
        print "# 跨组冲突清单（仅供审计）"
        print "# full: 精确域名  domain: 域名及其子域名  keyword: 关键词"
      }
      NR == 1 { sub(/\r$/, ""); if ($1 != "conflict_type" || NF != 6) exit 1; next }
      {
        sub(/\r$/, "")
        if (NF != 6 || !($2 in prefix) || !$3) exit 1
        if ($1 == "exact") note = "重复规则 | " $6
        else if ($1 == "suffix_contains") note = "后缀覆盖 | " $4 " 的规则被 " $6 " 的 domain:" $5 " 覆盖"
        else exit 1
        if (note != last) print "\n# " note
        print prefix[$2] $3
        last = note
      }
      END {
        if (!NR) exit 1
        printf "\n# 共 %d 条冲突记录\n", NR - 1
      }
    ' "$AUDIT_DIR/cross_group_conflicts.tsv" > "$tmp" || return 1
    mv -f -- "$tmp" "$report" || return 1
)

audit_cross_group_conflicts() (
    local tmp_dir="$WORK_DIR/.cross_group_audit_tmp.$$"
    local all_rules="all_rules.tsv"
    local output_tmp="cross_group_conflicts.tsv"
    local group srs_local json_local line

    cleanup_audit() {
        cd "$WORK_DIR" 2>/dev/null || true
        rm -rf -- "$tmp_dir"
    }
    trap cleanup_audit EXIT INT TERM

    rm -rf -- "$tmp_dir"
    mkdir -p "$tmp_dir" "$AUDIT_DIR" || return 1
    cd "$tmp_dir" || return 1
    : > "$all_rules"

    for group in "${RULE_GROUPS[@]}"; do
        [[ -s "$WORK_DIR/srs/${group}_domains.srs" ]] || continue
        srs_local="${group}.srs"
        json_local="${group}.json"
        cp -f -- "$WORK_DIR/srs/${group}_domains.srs" "$srs_local" || continue
        "$SINGBOX" rule-set decompile "$srs_local" -o "$json_local" >/dev/null 2>&1 || continue
        while IFS= read -r line; do
            printf '%s\t%s\n' "$group" "$line" >> "$all_rules"
        done < <(
            "$JQ" -r '
              def field_values:
                if . == null then empty elif type == "array" then .[] else . end;
              .rules[]? |
              (.domain | field_values | ["domain", .] | @tsv),
              (.domain_suffix | field_values | ["suffix", .] | @tsv),
              (.domain_keyword | field_values | ["keyword", .] | @tsv)
            ' < "$json_local" | tr -d '\r'
        )
    done

    printf 'conflict_type\trule_type\tvalue\tgroup\tcovered_by\tother_groups\n' > "$output_tmp"
    awk -F '\t' -v OFS='\t' '
      function add_group(existing, group, wrapped) {
        wrapped = "," existing ","
        if (wrapped !~ "," group ",") return existing ? existing "," group : group
        return existing
      }
      {
        group[NR] = $1; type[NR] = $2; value[NR] = $3
        exact[$2 SUBSEP $3] = add_group(exact[$2 SUBSEP $3], $1)
        if ($2 == "suffix") suffix_groups[$3] = add_group(suffix_groups[$3], $1)
      }
      END {
        for (key in exact) {
          split(key, parts, SUBSEP)
          if (exact[key] ~ /,/) print "exact", parts[1], parts[2], "-", parts[2], exact[key]
        }
        for (i = 1; i <= NR; i++) {
          if (type[i] != "domain" && type[i] != "suffix") continue
          probe = value[i]
          first = 1
          while (probe ~ /\./) {
            if (type[i] == "domain" || !first) {
              others = suffix_groups[probe]
              wrapped = "," others ","
              if (others && wrapped !~ "," group[i] ",") {
                print "suffix_contains", type[i], value[i], group[i], probe, others
                break
              }
            }
            sub(/^[^.]+\./, "", probe)
            first = 0
          }
        }
      }
    ' "$all_rules" | sort -u >> "$output_tmp"

    mv -f -- "$output_tmp" "$AUDIT_DIR/cross_group_conflicts.tsv" || return 1
)

build_group() (
    local group="$1"
    local urls_variable="${group}_urls"
    local -n urls="$urls_variable"
    local tmp_dir="$WORK_DIR/${group}_rules_tmp"
    local out_domain="$WORK_DIR/srs/${group}_domains.srs"
    local out_ip="$WORK_DIR/srs/${group}_ips.srs"
    # 以下均为 $tmp_dir 内的纯 ASCII 相对文件名，避免向原生 .exe 传入 POSIX/中文绝对路径
    local candidate_domain="${group}_domains.candidate.srs"
    local candidate_ip="${group}_ips.candidate.srs"
    local audit_sources="${group}.sources.tsv"
    local audit_summary="${group}.summary.json"
    local url source_file meta_file
    local http_code content_type effective_url source_bytes source_rules source_sha256
    local source_index=0 previous_domain_count=0 candidate_domain_count=0 verified_domain_count=0
    local previous_ip_count=0 candidate_ip_count=0 verified_ip_count=0 discarded_asn_count=0
    local old_srs old_json new_json output_sha256 generated_at

    cleanup_group() {
        cd "$WORK_DIR" 2>/dev/null || true
        rm -rf -- "$tmp_dir"
    }
    trap cleanup_group EXIT INT TERM

    if ((${#urls[@]} == 0)); then
        echo "❌ [$group] 未配置任何订阅地址，跳过该组。"
        return 1
    fi

    rm -rf -- "$tmp_dir"
    mkdir -p "$tmp_dir"
    cd "$tmp_dir" || return 1

    echo "▶ [$group] [1/4] 读取分组规则..."
    : > merged.yaml
    printf 'index\thttp_code\tcontent_type\tbytes\trecognized_rules\tsha256\trequested_url\teffective_url\n' > "$audit_sources"
    for url in "${urls[@]}"; do
        if [[ -n "$url" ]]; then
            source_index=$((source_index + 1))
            source_file="source_${source_index}.yaml"
            meta_file="source_${source_index}.meta"
            copy_input "$url" "$source_file" "$meta_file" || return 1
            http_code="$(awk -F '\t' 'NR == 1 { print $1 }' "$meta_file")"
            content_type="$(awk -F '\t' 'NR == 1 { print $2 }' "$meta_file")"
            effective_url="$(awk -F '\t' 'NR == 1 { print $3 }' "$meta_file")"
            if ! validate_source_file "$source_file" "$content_type"; then
                echo "❌ [$group] 订阅内容校验失败，保留现有 SRS：$url"
                echo "    HTTP=${http_code:-<empty>} Content-Type=${content_type:-<empty>}"
                return 1
            fi

            source_bytes="$(wc -c < "$source_file" | tr -d '[:space:]')"
            source_rules="$(grep -Ec '^[[:space:]]*-[[:space:]]*(DOMAIN|DOMAIN-SUFFIX|DOMAIN-KEYWORD|DOMAIN-REGEX|IP-CIDR|IP-CIDR6|IP-ASN),' "$source_file" || true)"
            source_sha256="$(sha256_file "$source_file")" || return 1
            printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
                "$source_index" "$http_code" "$content_type" "$source_bytes" "$source_rules" \
                "$source_sha256" "$url" "$effective_url" >> "$audit_sources"

            printf '\n' >> merged.yaml
            sed 's/\r$//' "$source_file" >> merged.yaml
            printf '\n' >> merged.yaml
        fi
    done

    if [[ ! -s merged.yaml ]]; then
        echo "❌ [$group] 合并后的 YAML 文件为空，请检查分组文件。"
        return 1
    fi

    echo "▶ [$group] [2/4] 清洗 YAML 格式头，提取 payload 内容..."
    grep -v '^[[:space:]]*#' merged.yaml | sed '/^[[:space:]]*payload:[[:space:]]*$/d' > merged_clean.yaml

    echo "▶ [$group] [3/4] 分类、清洗并去重..."
    extract_rule_values DOMAIN merged_clean.yaml temp_domain.txt
    extract_rule_values DOMAIN-SUFFIX merged_clean.yaml temp_suffix.txt
    extract_rule_values DOMAIN-KEYWORD merged_clean.yaml temp_keyword.txt
    extract_rule_values DOMAIN-REGEX merged_clean.yaml temp_regex.txt
    touch temp_domain.txt temp_suffix.txt temp_keyword.txt temp_regex.txt

    candidate_domain_count=$((
        $(count_nonempty_lines temp_domain.txt) +
        $(count_nonempty_lines temp_suffix.txt) +
        $(count_nonempty_lines temp_keyword.txt) +
        $(count_nonempty_lines temp_regex.txt)
    ))
    if ((candidate_domain_count == 0)); then
        echo "❌ [$group] 未提取到任何域名规则，保留现有 SRS。"
        return 1
    fi

    if [[ "$GENERATE_IP" == true ]]; then
        extract_rule_values IP-CIDR merged_clean.yaml temp_ipv4.txt
        extract_rule_values IP-CIDR6 merged_clean.yaml temp_ipv6.txt
        cat temp_ipv4.txt temp_ipv6.txt | sed 's/,.*$//' | sort -u > temp_ips.txt
        touch temp_ips.txt
        candidate_ip_count="$(count_nonempty_lines temp_ips.txt)"
        discarded_asn_count="$(grep -Ec '^[[:space:]]*-[[:space:]]*IP-ASN,' merged_clean.yaml || true)"
        if ((discarded_asn_count > 0)); then
            echo "⚠️ [$group] sing-box 源格式不支持直接写入 IP-ASN，已记录但未编译：$discarded_asn_count 条。"
        fi
    fi

    echo "▶ [$group] [4/4] 生成 JSON 并编译 SRS..."
    "$JQ" -n \
        --argjson version "$RULE_SET_VERSION" \
        --rawfile domains temp_domain.txt \
        --rawfile suffixes temp_suffix.txt \
        --rawfile keywords temp_keyword.txt \
        --rawfile regexes temp_regex.txt \
        '{
          version: $version,
          rules: [
            {
              domain: ($domains | split("\n") | map(select(length > 0))),
              domain_suffix: ($suffixes | split("\n") | map(select(length > 0))),
              domain_keyword: ($keywords | split("\n") | map(select(length > 0))),
              domain_regex: ($regexes | split("\n") | map(select(length > 0)))
            } | with_entries(select(.value | length > 0))
          ] | map(select(length > 0))
        }' | tr -d '\r' > temp_domains.json || return 1

    "$SINGBOX" rule-set compile temp_domains.json -o "$candidate_domain" || return 1

    new_json="${group}_domains.verify.json"
    "$SINGBOX" rule-set decompile "$candidate_domain" -o "$new_json" >/dev/null || return 1
    verified_domain_count="$(count_domain_rules_json "$new_json")" || return 1
    if ((verified_domain_count != candidate_domain_count)); then
        # sing-box 可将同名 DOMAIN 合并到 DOMAIN-SUFFIX。只允许这一种差异。
        if ! "$JQ" -e -s '
          def normalize:
            .rules | select(length == 1) | .[0] |
            with_entries(.value |= (if type == "array" then sort else [.] end));
          (.[0] | normalize) as $src |
          (.[1] | normalize) as $dst |
          ($src.domain_suffix // [] | INDEX(.)) as $suffix |
          ($src | .domain = [($src.domain // [])[] | select($suffix[.] == null)]
                | with_entries(select(.value | length > 0))) == $dst
        ' temp_domains.json "$new_json" >/dev/null; then
            echo "❌ [$group] 编译结果与原始规则不符，保留现有 SRS。"
            return 1
        fi
        echo "ℹ️ [$group] 已逐条核实同名后缀覆盖：$candidate_domain_count -> $verified_domain_count"
        candidate_domain_count=$verified_domain_count
    fi

    if [[ -s "$out_domain" ]]; then
        old_srs="${group}_domains.previous.srs"
        old_json="${group}_domains.previous.json"
        cp -f -- "$out_domain" "$old_srs" || return 1
        if "$SINGBOX" rule-set decompile "$old_srs" -o "$old_json" >/dev/null 2>&1; then
            previous_domain_count="$(count_domain_rules_json "$old_json")" || return 1
        else
            echo "⚠️ [$group] 现有域名 SRS 无法反编译，将使用已验证的新文件替换。"
        fi
    fi

    if ((previous_domain_count > 0 && candidate_domain_count * 100 < previous_domain_count * MIN_RETAIN_PERCENT)) && \
        [[ "$ALLOW_RULE_COUNT_DROP" != true ]]; then
        echo "❌ [$group] 规则数异常下降：$previous_domain_count -> $candidate_domain_count。"
        echo "   新规则不足旧规则的 ${MIN_RETAIN_PERCENT}%，已拒绝覆盖。"
        echo "   若这是预期内的订阅删减，请使用 ALLOW_RULE_COUNT_DROP=true 重新运行。"
        return 1
    fi

    if [[ "$GENERATE_IP" == true ]]; then
        "$JQ" -n \
            --argjson version "$RULE_SET_VERSION" \
            --rawfile ips temp_ips.txt \
            '{
              version: $version,
              rules: [
                {
                  ip_cidr: ($ips | split("\n") | map(select(length > 0)))
                } | with_entries(select(.value | length > 0))
              ] | map(select(length > 0))
            }' | tr -d '\r' > temp_ips.json || return 1

        if ((candidate_ip_count > 0)); then
            "$SINGBOX" rule-set compile temp_ips.json -o "$candidate_ip" || return 1
            new_json="${group}_ips.verify.json"
            "$SINGBOX" rule-set decompile "$candidate_ip" -o "$new_json" >/dev/null || return 1
            verified_ip_count="$(count_ip_rules_json "$new_json")" || return 1
            if ((verified_ip_count != candidate_ip_count)); then
                echo "❌ [$group] IP 规则编译后数量不一致，保留现有 SRS。"
                return 1
            fi

            if [[ -s "$out_ip" ]]; then
                old_srs="${group}_ips.previous.srs"
                old_json="${group}_ips.previous.json"
                cp -f -- "$out_ip" "$old_srs" || return 1
                if "$SINGBOX" rule-set decompile "$old_srs" -o "$old_json" >/dev/null 2>&1; then
                    previous_ip_count="$(count_ip_rules_json "$old_json")" || return 1
                fi
            fi
            if ((previous_ip_count > 0 && candidate_ip_count * 100 < previous_ip_count * MIN_RETAIN_PERCENT)) && \
                [[ "$ALLOW_RULE_COUNT_DROP" != true ]]; then
                echo "❌ [$group] IP 规则数异常下降：$previous_ip_count -> $candidate_ip_count，已拒绝覆盖。"
                return 1
            fi
        else
            echo "⚠️ [$group] 没有可编译的 IP-CIDR/IP-CIDR6，现有 IP SRS 保持不变。"
        fi
    fi

    generated_at="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
    output_sha256="$(sha256_file "$candidate_domain")" || return 1
    "$JQ" -n \
        --arg group "$group" \
        --arg generated_at "$generated_at" \
        --arg sha256 "$output_sha256" \
        --argjson source_count "$source_index" \
        --argjson previous_domain_rules "$previous_domain_count" \
        --argjson domain_rules "$candidate_domain_count" \
        --argjson previous_ip_rules "$previous_ip_count" \
        --argjson ip_rules "$candidate_ip_count" \
        --argjson discarded_ip_asn "$discarded_asn_count" \
        '{
          group: $group,
          generated_at: $generated_at,
          source_count: $source_count,
          previous_domain_rules: $previous_domain_rules,
          domain_rules: $domain_rules,
          previous_ip_rules: $previous_ip_rules,
          ip_rules: $ip_rules,
          discarded_ip_asn: $discarded_ip_asn,
          domain_srs_sha256: $sha256
        }' | tr -d '\r' > "$audit_summary" || return 1

    # 所有读取、编译、反编译、计数检查全部通过后，才替换正式文件。
    mv -f -- "$candidate_domain" "$out_domain" || return 1
    if [[ "$GENERATE_IP" == true && -s "$candidate_ip" ]]; then
        mv -f -- "$candidate_ip" "$out_ip" || return 1
    fi
    mkdir -p "$AUDIT_DIR" || return 1
    mv -f -- "$audit_sources" "$AUDIT_DIR/${group}.sources.tsv" || return 1
    mv -f -- "$audit_summary" "$AUDIT_DIR/${group}.summary.json" || return 1

    echo "✅ [$group] 编译完成："
    echo "   $out_domain（$previous_domain_count -> $candidate_domain_count 条）"
    echo "   审计：$AUDIT_DIR/${group}.sources.tsv"
    if [[ "$GENERATE_IP" == true ]]; then
        echo "   $out_ip（$previous_ip_count -> $candidate_ip_count 条）"
    fi
)

if [[ ! -x "$JQ" ]]; then
    echo "❌ 找不到或无法执行 jq：$JQ"
    exit 1
fi
if [[ ! -x "$SINGBOX" ]]; then
    echo "❌ 找不到或无法执行 sing-box：$SINGBOX"
    exit 1
fi

if ! command -v sha256sum >/dev/null 2>&1; then
    echo "❌ 找不到 sha256sum，无法生成订阅审计校验值。"
    exit 1
fi
if [[ ! "$MIN_RETAIN_PERCENT" =~ ^[0-9]+$ ]] || ((MIN_RETAIN_PERCENT < 1 || MIN_RETAIN_PERCENT > 100)); then
    echo "❌ MIN_RETAIN_PERCENT 必须是 1 到 100 之间的整数。"
    exit 1
fi

mkdir -p "$WORK_DIR/srs"

failed_groups=()
for group in "${RULE_GROUPS[@]}"; do
    if [[ ! "$group" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
        echo "❌ 非法组名：$group"
        failed_groups+=("$group")
        continue
    fi

    urls_variable="${group}_urls"
    if ! declare -p "$urls_variable" &>/dev/null; then
        echo "❌ [$group] 缺少配置数组：${urls_variable}=()"
        failed_groups+=("$group")
        continue
    fi

    if ! build_group "$group"; then
        failed_groups+=("$group")
    fi
done

if ((${#failed_groups[@]} > 0)); then
    echo "❌ 以下分组生成失败：${failed_groups[*]}"
    exit 1
fi

if audit_cross_group_conflicts; then
    conflict_count=$(( $(count_nonempty_lines "$AUDIT_DIR/cross_group_conflicts.tsv") - 1 ))
    echo "ℹ️ 跨组冲突审计完成：$AUDIT_DIR/cross_group_conflicts.tsv（$conflict_count 条）"
    if export_conflict_txt; then
        echo "ℹ️ 冲突清单：$SCRIPT_DIR/cross_group_conflicts.txt"
    else
        echo "⚠️ TXT 导出失败，请以本次 TSV 审计为准。"
    fi
else
    echo "⚠️ 跨组冲突审计生成失败，但已验证的 SRS 文件不受影响。"
fi

echo "🎉 所有分组的 SRS 规则均已生成完成。"
