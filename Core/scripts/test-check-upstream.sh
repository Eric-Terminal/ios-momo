#!/bin/sh
set -eu

script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
project_dir=$(CDPATH= cd -- "$script_dir/../.." && pwd)
. "$project_dir/Core/VERSION"

test_root=$(mktemp -d)
trap 'rm -r "$test_root"' EXIT HUP INT TERM
fake_bin="$test_root/bin"
mkdir -p "$fake_bin"

base_version=${MIHOMO_TAG#v}
major=${base_version%%.*}
rest=${base_version#*.}
minor=${rest%%.*}
patch=${rest#*.}
next_stable_tag="v${major}.${minor}.$((patch + 1))"
next_prerelease_tag="v$((major + 1)).0.0-beta.1"

cat > "$fake_bin/git" <<EOF
#!/bin/sh
set -eu

if [ "\$1" != "ls-remote" ]; then
    echo "测试 git 只允许 ls-remote。" >&2
    exit 1
fi

printf '%s\t%s\n' "\$MIHOMO_COMMIT" "refs/tags/\$MIHOMO_TAG"
printf '%s\t%s\n' aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa "refs/tags/$next_stable_tag"
printf '%s\t%s\n' bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb "refs/tags/$next_prerelease_tag"
EOF
chmod +x "$fake_bin/git"

output=$(PATH="$fake_bin:$PATH" \
    MIHOMO_COMMIT="$MIHOMO_COMMIT" \
    MIHOMO_TAG="$MIHOMO_TAG" \
    MIHOMO_UPSTREAM_URL=https://example.invalid/mihomo.git \
    "$script_dir/check-upstream.sh")

case "$output" in
    *"$MIHOMO_TAG -> $next_stable_tag"*) ;;
    *)
        echo "稳定版本选择错误：$output" >&2
        exit 1
        ;;
esac

echo "上游版本检查器测试通过。"
