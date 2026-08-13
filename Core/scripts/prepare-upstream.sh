#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "$script_dir/../.." && pwd)
. "$project_dir/Core/VERSION"

upstream_dir="$project_dir/Vendor/mihomo"
upstream_url="https://github.com/MetaCubeX/mihomo.git"

if [ ! -d "$upstream_dir/.git" ]; then
    # 默认分支不属于内核发布通道；只建立对象库，随后按固定 commit 检出。
    git clone --filter=blob:none --no-checkout "$upstream_url" "$upstream_dir"
fi

current_remote=$(git -C "$upstream_dir" remote get-url origin)
if [ "$current_remote" != "$upstream_url" ]; then
    echo "mihomo origin 不符合预期：$current_remote" >&2
    exit 1
fi

if ! git -C "$upstream_dir" cat-file -e "$MIHOMO_COMMIT^{commit}" 2>/dev/null; then
    git -C "$upstream_dir" fetch --depth 1 origin "refs/tags/$MIHOMO_TAG:refs/tags/$MIHOMO_TAG"
fi

if [ -n "$(git -C "$upstream_dir" status --porcelain)" ]; then
    all_patches_present=true
    for patch_file in "$project_dir"/Core/patches/*.patch; do
        if ! git -C "$upstream_dir" apply --reverse --check "$patch_file" 2>/dev/null; then
            all_patches_present=false
            break
        fi
    done
    if [ "$all_patches_present" != true ]; then
        echo "Vendor/mihomo 含有无法由补丁集解释的本地修改，请先人工处理。" >&2
        exit 1
    fi
else
    git -C "$upstream_dir" checkout --detach "$MIHOMO_COMMIT"
    for patch_file in "$project_dir"/Core/patches/*.patch; do
        git -C "$upstream_dir" apply --check "$patch_file"
        git -C "$upstream_dir" apply "$patch_file"
    done
fi

actual_commit=$(git -C "$upstream_dir" rev-parse HEAD)
if [ "$actual_commit" != "$MIHOMO_COMMIT" ]; then
    echo "mihomo commit 不符合预期：$actual_commit" >&2
    exit 1
fi

echo "mihomo $MIHOMO_TAG ($MIHOMO_COMMIT) 已准备完成。"
