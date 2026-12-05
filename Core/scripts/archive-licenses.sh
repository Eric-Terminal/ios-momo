#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "$script_dir/../.." && pwd)
. "$project_dir/Core/VERSION"

"$script_dir/prepare-upstream.sh"
swift package --package-path "$project_dir" resolve
GOFLAGS=-mod=readonly go -C "$project_dir/Core/mobile" mod download

artifact_root="$project_dir/Artifacts"
output="$artifact_root/ThirdPartyLicenses"
module_list=$(mktemp)
trap 'rm -f "$module_list"' EXIT HUP INT TERM

mkdir -p "$artifact_root"
if [ -d "$output" ]; then
    chmod -R u+w "$output"
    rm -rf "$output"
fi
mkdir -p "$output/mihomo" "$output/Yams" "$output/GoModules"

cp "$project_dir/Vendor/mihomo/LICENSE" "$output/mihomo/LICENSE"

yams_license="$project_dir/.build/checkouts/Yams/LICENSE"
if [ ! -f "$yams_license" ]; then
    echo "没有找到 Yams 许可证：$yams_license" >&2
    exit 1
fi
cp "$yams_license" "$output/Yams/LICENSE"

GOFLAGS=-mod=readonly go -C "$project_dir/Core/mobile" list \
    -tags "$BUILD_TAGS" \
    -deps \
    -f '{{with .Module}}{{if not .Main}}{{.Path}}{{"\t"}}{{.Version}}{{"\t"}}{{.Dir}}{{end}}{{end}}' \
    ./... | sed '/^[[:space:]]*$/d' | sort -u > "$module_list"

index="$output/INDEX.md"
{
    printf '# 第三方许可证归档\n\n'
    printf '生成依据：mihomo `%s`（`%s`）、Go `%s`、Yams `6.2.2`。\n\n' \
        "$MIHOMO_TAG" "$MIHOMO_COMMIT" "$GO_VERSION"
    printf '| 依赖 | 版本 | 已归档文件 |\n'
    printf '| --- | --- | --- |\n'
    printf '| mihomo | `%s` | `mihomo/LICENSE` |\n' "$MIHOMO_TAG"
    printf '| Yams | `6.2.2` | `Yams/LICENSE` |\n'
} > "$index"

while IFS="$(printf '\t')" read -r module_path module_version module_dir; do
    if [ -z "$module_path" ] || [ "$module_path" = "github.com/metacubex/mihomo" ]; then
        continue
    fi
    safe_name=$(printf '%s' "$module_path" | sed 's#[/@]#_#g; s#[^A-Za-z0-9._-]#_#g')
    destination="$output/GoModules/$safe_name"
    archived=""
    mkdir -p "$destination"
    for license_path in \
        "$module_dir"/LICENSE* \
        "$module_dir"/COPYING* \
        "$module_dir"/NOTICE*
    do
        if [ ! -f "$license_path" ]; then
            continue
        fi
        filename=$(basename "$license_path")
        cp "$license_path" "$destination/$filename"
        if [ -n "$archived" ]; then
            archived="$archived, "
        fi
        archived="$archived\`GoModules/$safe_name/$filename\`"
    done
    if [ -z "$archived" ]; then
        rmdir "$destination"
        archived="未在模块根目录找到，需人工检查"
    fi
    printf '| `%s` | `%s` | %s |\n' \
        "$module_path" "${module_version:--}" "$archived" >> "$index"
done < "$module_list"

echo "第三方许可证已归档到 $output"
