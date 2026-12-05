#!/usr/bin/env bash
set -euo pipefail

app_root=/opt/posledstviya
repo_url=https://github.com/xtwze/VotingBot.git
revision=${SSH_ORIGINAL_COMMAND:-}
[[ "$revision" =~ ^[0-9a-f]{40}$ ]] || exit 2

exec 9>/run/lock/posledstviya-deploy.lock
flock 9
mirror="$app_root/repository.git"
if [[ ! -d "$mirror" ]]; then
    git init --bare "$mirror"
fi
git -C "$mirror" fetch --no-tags "$repo_url" refs/heads/main
if [[ "$(git -C "$mirror" rev-parse FETCH_HEAD)" != "$revision" ]]; then
    echo "Main has advanced. The workflow for its latest commit will deploy."
    exit 0
fi

release=$(mktemp -d "$app_root/releases/$revision.XXXXXX")
chmod 755 "$release"
git -C "$mirror" archive "$revision" -- '*.py' requirements.txt Cover.jpeg | tar -xf - -C "$release"
lock_hash=$(sha256sum "$release/requirements.txt" | cut -d ' ' -f1)
environment="$app_root/environments/$lock_hash"

export UV_PYTHON_INSTALL_DIR="$app_root/python"
uv="$app_root/bin/uv"
if [[ ! -f "$environment/.ready" ]]; then
    "$uv" venv --allow-existing --python 3.12 "$environment"
    "$uv" pip sync --python "$environment/bin/python" "$release/requirements.txt"
    "$uv" pip check --python "$environment/bin/python"
    touch "$environment/.ready"
fi
ln -s "$environment" "$release/.venv"
"$environment/bin/python" -m compileall -q "$release"
printf '%s\n' "$revision" > "$release/REVISION"

previous=$(readlink "$app_root/app")
select_release() {
    ln -sfn "$1" "$app_root/.app-next"
    mv -Tf "$app_root/.app-next" "$app_root/app"
}

select_release "$release"
if systemctl restart posledstviya.service; then
    sleep 2
    if systemctl is-active --quiet posledstviya.service; then
        echo "Deployed $revision"
        exit 0
    fi
fi
select_release "$previous"
systemctl restart posledstviya.service
echo "Startup failed for $revision. Restored the previous release." >&2
exit 1
