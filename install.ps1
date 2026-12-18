#Requires -Version 5.0

# 注意此文件必须有 UTF-8 BOM | 本文件可以远程执行，无法引用任何本地文件

if ($IsLinux) {
	throw "当前系统不是 Windows"
}

$ErrorActionPreference = 'Stop'

function Get-PwshPath() {
	Get-AppxPackage -Name Microsoft.PowerShell | ForEach-Object { 
		$pwshPath = Join-Path $_.InstallLocation 'pwsh.exe'
		if (Test-Path $pwshPath) {
			return $pwshPath
		}
	}
}

function Install-PowerShellCore {
	winget install --id Microsoft.PowerShell --exact --source winget
	if ($LASTEXITCODE -ne 0) {
		throw "安装 PowerShell Core 失败"
	}
}

if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
	throw "当前系统缺少 winget，无法执行"
}

if (Get-Variable IsWindows -ErrorAction SilentlyContinue) {
	# 一定是core
	. "${PSScriptRoot}/actions/lib.ps1"
	. "${PSScriptRoot}/actions/windows.ps1"
} else {
	# 是 Windows PowerShell
	$bin = Get-Command pwsh -ErrorAction SilentlyContinue
	if (-not $bin) {
		$bin = Get-PwshPath
		if (-not $bin) {
			Install-PowerShellCore
			$bin = Get-PwshPath
		}
	}
	if (-not $bin) {
		throw "未找到 PowerShell Core 可执行文件，可能需要重启终端或系统"
	}

	$real = "${PSScriptRoot}/install.core.ps1"
	if ((-not $PSScriptRoot) -or (-not (Test-Path $real))) {
		# 没有$PSScriptRoot说明是从终端远程调用的，不知道有没有办法不要重新下载
		Write-Host "重新下载安装脚本"
		$temp = [System.IO.Path]::GetTempFileName() + ".ps1"
		Invoke-WebRequest -Uri "https://raw.githubusercontent.com/GongT/initialize-system/refs/heads/master/install.core.ps1" -UseBasicParsing -OutFile $temp
		Unblock-File $temp
		$argv = @("-File", $temp, "-ErrorAction", $ErrorActionPreference)
		Start-Process -FilePath $bin -ArgumentList $argv
	} else {
		Write-Host "重新使用 PowerShell Core 执行安装脚本"
		& $bin -File "$real" -ErrorAction $ErrorActionPreference
		if ($LASTEXITCODE -ne 0) {
			throw "重新运行 PowerShell Core 安装脚本失败"
		}
	}
}
