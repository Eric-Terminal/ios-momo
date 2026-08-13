#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "$script_dir/../.." && pwd)
. "$project_dir/Core/VERSION"

upstream_url=${MIHOMO_UPSTREAM_URL:-https://github.com/MetaCubeX/mihomo.git}
tag_refs=$(git ls-remote --tags "$upstream_url" 'refs/tags/v*')

if [ -z "$tag_refs" ]; then
    echo "没有从 mihomo 上游读到版本 tag。" >&2
    exit 1
fi

pinned_ref="refs/tags/$MIHOMO_TAG"
pinned_commit=$(printf '%s\n' "$tag_refs" | awk -v pinned="$pinned_ref" '
    $2 == pinned { direct = $1 }
    $2 == pinned "^{}" { peeled = $1 }
    END { print (peeled != "" ? peeled : direct) }
')

if [ -z "$pinned_commit" ]; then
    echo "固定版本 $MIHOMO_TAG 已不在上游 tag 中。" >&2
    exit 1
fi

if [ "$pinned_commit" != "$MIHOMO_COMMIT" ]; then
    echo "固定 tag 指向发生变化：$MIHOMO_TAG 预期 $MIHOMO_COMMIT，实际 $pinned_commit。" >&2
    exit 1
fi

latest_record=$(printf '%s\n' "$tag_refs" | awk '
    {
        ref = $2
        peeled = sub(/\^\{\}$/, "", ref)
        if (peeled || !(ref in commits)) {
            commits[ref] = $1
        }
    }
    END {
        prefix = "refs/tags/v"
        found = 0
        for (ref in commits) {
            if (index(ref, prefix) != 1) {
                continue
            }
            version = substr(ref, length(prefix) + 1)
            count = split(version, parts, ".")
            if (count != 3 ||
                parts[1] !~ /^[0-9][0-9]*$/ ||
                parts[2] !~ /^[0-9][0-9]*$/ ||
                parts[3] !~ /^[0-9][0-9]*$/) {
                continue
            }
            major = parts[1] + 0
            minor = parts[2] + 0
            patch = parts[3] + 0
            if (!found ||
                major > latest_major ||
                (major == latest_major && minor > latest_minor) ||
                (major == latest_major && minor == latest_minor && patch > latest_patch)) {
                found = 1
                latest_major = major
                latest_minor = minor
                latest_patch = patch
                latest_tag = "v" version
                latest_commit = commits[ref]
            }
        }
        if (found) {
            print latest_tag " " latest_commit
        }
    }
')

if [ -z "$latest_record" ]; then
    echo "上游 tag 中没有可识别的稳定语义版本。" >&2
    exit 1
fi

latest_tag=${latest_record%% *}
latest_commit=${latest_record#* }

if [ "$latest_tag" = "$MIHOMO_TAG" ]; then
    echo "mihomo 已是最新稳定版本：$MIHOMO_TAG ($MIHOMO_COMMIT)。"
else
    echo "发现 mihomo 稳定更新：$MIHOMO_TAG -> ${latest_tag}。"
    echo "新版本 commit：$latest_commit"
    echo "先审查发行说明与许可证，再在 Alpha 上重放 Core/patches。"
fi
