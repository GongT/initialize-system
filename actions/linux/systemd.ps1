$forceOverride = @('var-lib-machines.mount', 'containers.target') | ForEach-Object {
	Join-Path ([SystemdManager]::UnitsFolder()) $_
}
[SafeFileWriter]::SetForceOverride($forceOverride)

$unitExtensions = @('.mount', '.automount', '.service', '.timer', '.target', '.socket')

$stateFile = [StateFile]::new('/etc/systemd/custom-data.json')

$identityFolders = [IdentityFolders]::new()
$systemdWriter = [SystemdManager]::new()

function check_daily_unit([SystemdUnit]$body) {
	if ($body.Kind -ne 'service') {
		throw "日常任务必须是service类型, 当前类型为 $($body.Kind)`n`t文件: $($body.File)"
	}
	$unit = $body.EnsureSection('Unit')
	$unit.AssertValue('CollectMode', 'inactive-or-failed', $true)
	$unit.AssertValue('PartOf', 'daily-update.target', $true)
	$service = $body.EnsureSection('Service')
	$service.AssertValue('Type', 'oneshot', $true)
	$service.AssertValue('RemainAfterExit', 'no', $true)
}

$dirCount = 0
$fileCount = 0
$installedFiles = @()
foreach ($typeDir in $identityFolders.List) {
	foreach ($unitType in @('mounts', 'machines', 'containers', 'others', 'daily', 'overrides')) {
		$directory = Join-Path $typeDir $unitType
		if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
			continue
		}
		foreach ($file in Get-ChildItem -LiteralPath $directory -Recurse -File) {
			if (-not ($file.Extension -cin $unitExtensions)) {
				throw "发现不支持的单元文件扩展名: $($file.FullName)"
			}

			if ($unitType -eq 'overrides') {
				$installed = $systemdWriter.Override($file.FullName)
			} elseif ($unitType -eq 'daily') {
				$installed = $systemdWriter.Create($file.FullName, ${function:check_daily_unit})
			} else {
				$installed = $systemdWriter.Create($file.FullName)
			}
			$fileCount++
			$installedFiles += Join-Path ([SystemdManager]::UnitsFolder()) $installed
		}
		$dirCount++
	}
}
Write-Host "发现 $dirCount 个目录，$fileCount 个单元文件。"

# 以前有($stateFile.installed)，现在没了的需要删除
$toDisable = @()
foreach ($item in $stateFile.installed) {
	if ($installedFiles -notcontains $item) {
		$leaf = Split-Path -Path $item -Leaf
		$leaf2 = Split-Path -Path (Split-Path -Path $item -Parent) -Leaf
		$serviceName = $leaf
		if ($leaf2 -match '\.d$') {
			$serviceName = $leaf2 -replace '\.d$', ''
		}
		$toDisable += $serviceName
		if (Test-Path -LiteralPath $item) {
			Remove-Item -LiteralPath $item -Force
		}
	}
}

if ($toDisable.Count -gt 0) {
	Write-Host "停止并禁用服务: $($toDisable -join ', ')"
	Start-Command systemctl stop --no-block @toDisable -ErrorAction SilentlyContinue | Out-Null
	foreach ($service in $toDisable) {
		Start-Command systemctl disable --no-block $service -ErrorAction SilentlyContinue | Out-Null
	}
}

$systemdWriter.Finalize()
$stateFile.installed = $installedFiles
$stateFile.Save()
