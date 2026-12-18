#!/usr/bin/env bash
# 直接使用远程路径安装，不可使用本项目中的其他任何文件

# 开启 (E)errtrace、(e)errexit、(u)nounset 和 pipefail | inherit_errexit - subshell 继承 errexit | extglob nullglob globstar dotglob: 启用扩展模式、空匹配、递归和隐藏文件 | lastpipe: 在管道中最后一个命令在当前shell中执行 | shift_verbose: 参数shift越界报错
set -Eeuo pipefail
shopt -s inherit_errexit extglob nullglob globstar dotglob lastpipe shift_verbose

function command_exists() {
	command -v "$1" >/dev/null 2>&1
}

function die() {
	echo "$*" >&2
	exit 1
}

SYSTEM_ID=$( grep -E '^ID=' /etc/os-release | cut -d '=' -f 2)
FEDORA_VERSION=$( grep -E '^VERSION_ID=' /etc/os-release | cut -d '=' -f 2)
if  ! [[ $SYSTEM_ID == "fedora" ]]; then
	die "不支持的系统: $SYSTEM_ID | 必须是 Fedora"
fi
if  ! [[ $FEDORA_VERSION -gt 0 ]]; then
	die "无法获取系统版本号"
fi

if ! command_exists pwsh; then
	echo "安装 PowerShell..."

	dnf install -y "https://packages.microsoft.com/config/fedora/${FEDORA_VERSION}/packages-microsoft-prod.rpm"
	dnf install -y powershell
fi

MISSING_PACKAGES=()
if ! command_exists jq; then
	MISSING_PACKAGES+=("jq")
fi
if ! command_exists yq; then
	MISSING_PACKAGES+=("yq")
fi
if ! command_exists git; then
	MISSING_PACKAGES+=("git")
fi

if [ ${#MISSING_PACKAGES[@]} -ne 0 ]; then
	echo "安装缺失的软件包: ${MISSING_PACKAGES[*]}"
	dnf install -y "${MISSING_PACKAGES[@]}"
fi

if ! [[ -e /data/DevelopmentRoot ]]; then
	die "缺失 /data/DevelopmentRoot 目录"
fi

if [[ -e /data/DevelopmentRoot/github.com/gongt/initialize-system ]]; then
	cd /data/DevelopmentRoot/github.com/gongt/initialize-system
	git config credential.helper "store --file $(pwd)/.git/credentials"
	git pull --ff-only || true
else
	mkdir -p /data/DevelopmentRoot/github.com/gongt
	git clone https://github.com/gongt/initialize-system.git /data/DevelopmentRoot/github.com/gongt/initialize-system
	cd /data/DevelopmentRoot/github.com/gongt/initialize-system
	git config credential.helper "store --file $(pwd)/.git/credentials"
fi

DEFAULT_PATH="/usr/local/bin:/usr/bin:/usr/local/sbin:/usr/sbin"
pwshBin=$(command -v pwsh)
set -x
exec env -i "PATH=$DEFAULT_PATH" "PROXY=${PROXY:-}" "$pwshBin" -File actions/linux.ps1 -ErrorAction Stop "$@"
