#Requires -Version 7.0

$ErrorActionPreference = 'Stop'
$testPrefix = if ($env:LINUX_SYSTEMD_TEST_SPECIAL_PATH -eq '1') { 'linux-systemd test%' } else { 'linux-systemd-test' }
$testRoot = Join-Path ([IO.Path]::GetTempPath()) "$testPrefix-$([guid]::NewGuid().ToString('N'))"
$root = Join-Path $testRoot 'custom'
$store = Join-Path $testRoot 'store'
$dataFile = Join-Path $testRoot 'custom-data.json'
$machineFile = Join-Path $testRoot 'machine-id'
$logFile = Join-Path $testRoot 'systemctl.log'
$scriptFile = Join-Path $root 'actions/linux-systemd.ps1'
$originalScript = Join-Path $PSScriptRoot '../actions/linux-systemd.ps1'
$safeString = '8bef4d24-6d21-4661-9d5a-dfc02eea9b84'

function Assert($condition, [string]$message) {
	if (-not $condition) { throw $message }
}

function Invoke-Installer([string[]]$arguments = @()) {
	$previousPreference = $ErrorActionPreference
	$ErrorActionPreference = 'Continue'
	try {
		$output = & (Join-Path $PSHOME 'pwsh') -NoLogo -NoProfile -File $scriptFile @arguments 2>&1
		$exitCode = $LASTEXITCODE
	} finally {
		$ErrorActionPreference = $previousPreference
	}
	return @{ ExitCode = $exitCode; Output = ($output | Out-String) }
}

try {
	[IO.Directory]::CreateDirectory((Join-Path $root 'actions')) | Out-Null
	[IO.Directory]::CreateDirectory((Join-Path $root 'services/test-id/others')) | Out-Null
	[IO.Directory]::CreateDirectory((Join-Path $root 'services/test-id/overrides')) | Out-Null
	[IO.Directory]::CreateDirectory((Join-Path $root 'services/shared/others')) | Out-Null
	[IO.Directory]::CreateDirectory($store) | Out-Null
	[IO.File]::WriteAllText($machineFile, "test-id`n")
	$sourceUnit = Join-Path $root 'services/test-id/others/example.service'
	[IO.File]::WriteAllText($sourceUnit, "[Service]`nType=oneshot`nExecStart=/bin/true`n[Install]`nWantedBy=multi-user.target")
	[IO.File]::WriteAllText((Join-Path $root 'services/test-id/overrides/example.service'), "[Service]`nEnvironment=TEST=1`n")
	[IO.File]::WriteAllText((Join-Path $root 'services/test-id/overrides/example.socket'), "[Socket]`nListenStream=1234`n")
	[IO.File]::WriteAllText((Join-Path $root 'services/shared/others/shared.target'), "[Unit]`nDescription=Shared`n")

	$script = [IO.File]::ReadAllText($originalScript)
	$script = $script.Replace('/usr/local/lib/systemd/system', $store)
	$script = $script.Replace('/etc/systemd/custom-data.json', $dataFile)
	$script = $script.Replace('/etc/machine-id', $machineFile)
	$script = $script.Replace('/etc/systemd/system/', "$testRoot/etc-system/")
	$script = $script.Replace('/usr/lib/systemd/system/', "$testRoot/usr-system/")
	$mockCommands = @'
function hostnamectl {
	$global:LASTEXITCODE = 0
	'{"Hostname":"fallback"}'
}
function systemctl {
	[IO.File]::AppendAllText($env:LINUX_SYSTEMD_TEST_LOG, (($args -join ' ') + "`n"))
	$global:LASTEXITCODE = 0
}
'@
	$script = $script.Replace("`$ErrorActionPreference = 'Stop'", "$mockCommands`n`$ErrorActionPreference = 'Stop'")
	[IO.File]::WriteAllText($scriptFile, $script)
	$oldLog = $env:LINUX_SYSTEMD_TEST_LOG
	$env:LINUX_SYSTEMD_TEST_LOG = $logFile

	$legacy = Join-Path $store 'old.service'
	[IO.File]::WriteAllText($legacy, "$safeString`n")
	[IO.File]::WriteAllText((Join-Path $root 'last.lst'), "$legacy`n")
	$unit = Join-Path $store 'example.service'
	$oldSignature = (Get-FileHash -LiteralPath $sourceUnit -Algorithm SHA256).Hash.ToLowerInvariant()
	[IO.File]::WriteAllText($unit, "$safeString $oldSignature`n$([IO.File]::ReadAllText($sourceUnit))")
	$result = Invoke-Installer
	Assert ($result.ExitCode -eq 0) "首次安装失败: $($result.Output)"
	Assert (-not [IO.File]::Exists($legacy)) '未删除旧记录中的文件'
	$data = Get-Content -LiteralPath $dataFile -Raw | ConvertFrom-Json
	Assert ($data.installed.Count -eq 4) '安装记录数量不正确'
	$override = Join-Path $store 'example.service.d/my-override.conf'
	$assignment = "HELPERS_DIR=$($root.Replace('%', '%%'))"
	if ($env:LINUX_SYSTEMD_TEST_SPECIAL_PATH -eq '1') {
		$assignment = "`"$assignment`""
	}
	$expectedSuffix = "`n`n[Service]`nEnvironment=$assignment`n"
	Assert ([IO.File]::ReadAllText($unit).EndsWith($expectedSuffix)) 'service 未追加正确的 HELPERS_DIR'
	Assert ([IO.File]::Exists($override)) '未安装 override'
	Assert ([IO.File]::ReadAllText($override).EndsWith($expectedSuffix)) 'service override 未追加正确的 HELPERS_DIR'
	Assert (-not [IO.File]::ReadAllText((Join-Path $store 'shared.target')).Contains('HELPERS_DIR=')) '非 service 单元不应追加 HELPERS_DIR'
	Assert (-not [IO.File]::ReadAllText((Join-Path $store 'example.socket.d/my-override.conf')).Contains('HELPERS_DIR=')) '非 service override 不应追加 HELPERS_DIR'
	$log = [IO.File]::ReadAllText($logFile)
	Assert ($log.Contains('enable --now --no-block example.service')) '未启用带 Install 段的单元'
	Assert (-not $log.Contains('enable --now --no-block example.service shared.target')) '启用了没有 Install 段的单元'

	$data | Add-Member -NotePropertyName extra -NotePropertyValue 'keep'
	$data | ConvertTo-Json | Set-Content -LiteralPath $dataFile
	$result = Invoke-Installer
	Assert ($result.ExitCode -eq 0) "重复安装失败: $($result.Output)"
	$data = Get-Content -LiteralPath $dataFile -Raw | ConvertFrom-Json
	Assert ($data.extra -eq 'keep' -and $data.installed.Count -eq 4) '重复安装丢失状态'
	Assert ([IO.File]::ReadAllText($unit).EndsWith($expectedSuffix)) '重复安装丢失 HELPERS_DIR'

	[IO.File]::Delete($logFile)
	$result = Invoke-Installer @('--rm')
	Assert ($result.ExitCode -eq 0) "--rm 失败: $($result.Output)"
	Assert (-not [IO.File]::Exists($unit) -and -not [IO.File]::Exists($override)) '--rm 未删除生成文件'
	Assert (-not [IO.File]::Exists($logFile)) '--rm 不应运行 systemctl'
	$data = Get-Content -LiteralPath $dataFile -Raw | ConvertFrom-Json
	Assert ($data.extra -eq 'keep' -and $data.installed.Count -eq 0) '--rm 未清空安装记录'

	[IO.File]::WriteAllText($legacy, "$safeString`n")
	[IO.File]::WriteAllText($dataFile, '{"extra":"keep"}')
	$result = Invoke-Installer @('--rm')
	Assert ($result.ExitCode -eq 0 -and -not [IO.File]::Exists($legacy)) '已有状态文件时未迁移旧记录'
	$data = Get-Content -LiteralPath $dataFile -Raw | ConvertFrom-Json
	Assert ($data.extra -eq 'keep' -and $data.installed.Count -eq 0) '迁移时丢失已有状态'

	[IO.File]::WriteAllText($dataFile, '{"installed":"invalid"}')
	$result = Invoke-Installer @('--rm')
	Assert ($result.ExitCode -ne 0) '未拒绝无效的 installed 状态'
	Assert ([IO.File]::ReadAllText($dataFile) -eq '{"installed":"invalid"}') '无效状态被修改'
	[IO.File]::WriteAllText($dataFile, '{"installed":[],"extra":"keep"}')

	[IO.File]::WriteAllText($unit, 'user file')
	$result = Invoke-Installer
	Assert ($result.ExitCode -ne 0) '未拒绝覆盖非生成文件'
	Assert ([IO.File]::ReadAllText($unit) -eq 'user file') '非生成文件被修改'
	[IO.File]::Delete($unit)

	$containerUnit = Join-Path $store 'containers.target'
	$machinesUnit = Join-Path $store 'var-lib-machines.mount'
	[IO.File]::WriteAllText((Join-Path $root 'services/shared/others/containers.target'), "[Unit]`nDescription=Containers`n")
	[IO.File]::WriteAllText((Join-Path $root 'services/shared/others/var-lib-machines.mount'), "[Mount]`nWhat=/tmp`nWhere=/var/lib/machines`n")
	[IO.File]::WriteAllText($containerUnit, 'existing containers target')
	[IO.File]::WriteAllText($machinesUnit, 'existing machines mount')
	@{ installed = @($containerUnit); extra = 'keep' } | ConvertTo-Json | Set-Content -LiteralPath $dataFile
	$result = Invoke-Installer @('--rm')
	Assert ($result.ExitCode -ne 0 -and [IO.File]::ReadAllText($containerUnit) -eq 'existing containers target') '--rm 删除了非生成的白名单文件'
	$result = Invoke-Installer
	Assert ($result.ExitCode -eq 0) "白名单覆盖失败: $($result.Output)"
	Assert ([IO.File]::ReadAllText($containerUnit).Contains($safeString)) '未覆盖已记录的白名单文件'
	Assert ([IO.File]::ReadAllText($machinesUnit).Contains($safeString)) '未覆盖未记录的白名单文件'
	$data = Get-Content -LiteralPath $dataFile -Raw | ConvertFrom-Json
	Assert ($data.installed.Count -eq 6 -and $data.extra -eq 'keep') '白名单覆盖后状态不正确'

	[IO.Directory]::Move((Join-Path $root 'services/test-id'), (Join-Path $root 'services/fallback'))
	$result = Invoke-Installer
	Assert ($result.ExitCode -eq 0) "机器名回退失败: $($result.Output)"
	$result = Invoke-Installer @('-rm')
	Assert ($result.ExitCode -eq 0 -and -not [IO.File]::Exists($unit)) '-rm 卸载失败'
	Write-Host 'linux-systemd tests passed'
} finally {
	$env:LINUX_SYSTEMD_TEST_LOG = $oldLog
	if ([IO.Directory]::Exists($testRoot)) {
		[IO.Directory]::Delete($testRoot, $true)
	}
}
