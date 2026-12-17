#Requires -Version 7.1
$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

# 本文件可以远程执行，无法引用任何本地文件
Write-Host "开始执行安装脚本..."

if (-not $IsWindows) {
	throw "当前系统不是 Windows"
}

if (-not (Get-Command sudo -ErrorAction SilentlyContinue)) {
	throw "当前系统缺少 sudo，无法执行"
}
if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
	throw "当前系统缺少 winget，无法执行"
}

function Get-PwshPath() {
	Get-AppxPackage -Name Microsoft.PowerShell | ForEach-Object { 
		$pwshPath = Join-Path $_.InstallLocation 'pwsh.exe'
		if (Test-Path $pwshPath) {
			return $pwshPath
		}
	}
}

function Test-CommandExists {
	param (
		[string]$CommandName
	)
	if (Get-Command $CommandName -ErrorAction SilentlyContinue) {
		Write-Host -ForegroundColor DarkGray "${CommandName}: $((Get-Command $CommandName).Source)"
		return $true
	} else {
		$global:missing += $CommandName
		return $false
	}
}

function Enable-Sudo {
	if ((Get-ItemProperty "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo" -ErrorAction SilentlyContinue).Enabled -eq 3) {
		# 3 - normal
		return
	}
	$r = Start-Process -Verb RunAs -FilePath "sudo.exe" -ArgumentList "config --enable normal"
	if ($r.ExitCode -ne 0) {
		Start-Process "ms-settings:developers"
		throw "启用 sudo normal 模式失败"
	}
}

$missing = @() 
Test-CommandExists git | Out-Null

if ($missing.Count -gt 0) {
	Write-Host "缺少以下软件，将通过 winget 安装: $($missing -join ', ')"
	winget install @missing --exact --source winget
}

if (Test-Path "C:/Program Files/PowerShell/7/pwsh.exe") {
	Write-Host "已存在全局 PowerShell Core 可执行文件"
} else {
	$currBin = Get-PwshPath
	if (-not $currBin) {
		throw "未找到 PowerShell Core 可执行文件"
	}

	sudo pwsh -Command {
		param($currBin)

		$ErrorActionPreference = 'Stop'
		New-Item -ItemType Directory -Path "C:/Program Files/PowerShell" -Force | Out-Null
		if (Test-Path "C:/Program Files/PowerShell/7") {
			Rename-Item -Path "C:/Program Files/PowerShell/7" -NewName "7_backup" -Force
		}
		$dir = Split-Path $currBin -Parent
		New-Item -ItemType junction -Path "C:/Program Files/PowerShell/7" -Target $dir
		Write-Host "已创建全局连接"
	} -Args $currBin

	if ($LASTEXITCODE -ne 0) {
		throw "创建全局连接失败"
	}
}

$try_root = @(
	"T:\",
	"E:\Development",
	"D:\Development"
)

$dev_root = $try_root | Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $dev_root) {
	throw "未找到可用的开发根目录"
}

function Start-MustSuccess {
	param (
		[Parameter(Position = 1, ValueFromRemainingArguments)]
		[string[]]$Command
	)
	& @Command
	if ($LASTEXITCODE -ne 0) {
		throw "命令执行失败: $($Command -join ' ')"
	}
}

$projectDir = "$dev_root/github.com/gongt/initialize-system"
if (Test-Path $projectDir) {
	Set-Location $projectDir
	Start-MustSuccess git config credential.helper "store --file $(Get-Location)/.git/credentials"
	git pull
} else {
	New-Item -Path ($projectDir | Split-Path -Parent) -ItemType Directory -Force
	Start-MustSuccess git clone "https://github.com/gongt/initialize-system.git" $projectDir
	Set-Location $projectDir
	Start-MustSuccess git config credential.helper "store --file $(Get-Location)/.git/credentials"
}

. actions/windows.ps1
