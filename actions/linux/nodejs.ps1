[EnvironmentFile]::system.Set("PNPM_HOME", "/opt/pnpm")
[EnvironmentFile]::system.Save($true)

[PathListFile]::system.Add("/opt/pnpm/bin")
[PathListFile]::system.Save( $true)

if (-not (Test-Path "/opt/pnpm/bin/pnpm")) {
	Write-Host "PNPM 未安装，开始安装 (安装到 $($env:PNPM_HOME))..."
	$r = Start-CommandOutput curl -fsSL https://get.pnpm.io/install.sh | Start-Command bash -
	if ($r.ExitCode -ne 0) {
		throw "PNPM 安装失败"
	}
}

Start-CommandMuted pnpm config --global set 'registry' "https://registry.npmmirror.com"
Start-CommandMuted pnpm config --global set 'globalPackagesConfig.dangerouslyAllowAllBuilds' 'true'
Start-CommandMuted pnpm config --global set 'globalPackagesConfig.minimumReleaseAge' '0'
Start-CommandMuted pnpm config --global set 'globalPackagesConfig.strictDepBuilds' 'true'
