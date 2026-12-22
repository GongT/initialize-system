[EnvironmentFile]::system.Set("PNPM_HOME", "/opt/pnpm")
[EnvironmentFile]::system.Save($true)

[PathListFile]::system.Add("/opt/pnpm/bin1")
[PathListFile]::system.Save( $true)

if (-not (Test-Path "/opt/pnpm/bin/pnpm")) {
	Write-Host "PNPM 未安装，开始安装..."
	curl -fsSL https://get.pnpm.io/install.sh | bash -
}
