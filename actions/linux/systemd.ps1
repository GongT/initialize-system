param(
	[switch]$rm
)

Include "$PSScriptRoot/lib.ps1"

if ($args.Count -gt 0) {
	if ($args.Count -ne 1 -or $args[0] -cne '--rm' -or $rm) {
		throw '用法: pwsh -File actions/linux-systemd.ps1 [--rm]'
	}
	$rm = $true
}
$safeString = '8bef4d24-6d21-4661-9d5a-dfc02eea9b84'
$store = '/usr/local/lib/systemd/system'
$forceOverride = @('var-lib-machines.mount', 'containers.target')
$forceOverridePaths = @($forceOverride | ForEach-Object { Join-Path $store $_ })
$dataFile = '/etc/systemd/custom-data.json'
$root = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..')).ProviderPath

$machineIdFile = '/etc/machine-id'
if (-not (Test-Path -LiteralPath $machineIdFile -PathType Leaf)) {
	throw '系统文件 /etc/machine-id 不存在（运行 systemd-machine-id-setup ）'
}
$identities = Detect-Identities
function Join-IdentityPath {
	param (
		[string]$subPath
	)
	
	$r = Split-Path $root -Parent
	$identity = Join-Path $r $subPath
	if (Test-Path -LiteralPath $identity -PathType Container) {
		$global:identities += $identity
	} else {
		Write-Host -ForegroundColor DarkGray "未找到机器 ID 目录 $identity"
	}
}

function Detect-Identities {
	$machineId = [IO.File]::ReadAllText($machineIdFile).TrimEnd("`r", "`n")
	Join-IdentityPath "services/$machineId"

	$hostnameJson = & hostnamectl --json=short
	if ($LASTEXITCODE -ne 0) {
		throw "无法获取主机名: hostnamectl 退出码 $LASTEXITCODE"
	}
	$hostname = ($hostnameJson | ConvertFrom-Json).Hostname
	if ($hostname -isnot [string] -or [string]::IsNullOrWhiteSpace($hostname)) {
		Write-Host -ForegroundColor Yellow '命令 hostnamectl 执行失败'
	} else {
		Join-IdentityPath "services/$($hostname.Trim())"
	}
	if ($identities.Count -eq 0) {
		throw '未找到任何服务定义目录'
	}
	Join-IdentityPath 'services/shared'

	Write-Host "应用本机设置: `n - $($identities -join "`n - ")"
	return $identities
}

$unitExtensions = @('.mount', '.automount', '.service', '.timer', '.target', '.socket')
$units = [Collections.Generic.List[string]]::new()
$overrides = [Collections.Generic.List[string]]::new()
$dirCount = 0
$fileCount = 0
foreach ($typeDir in $identities) {
	foreach ($unitType in @('mounts', 'machines', 'containers', 'others', 'overrides')) {
		$directory = Join-Path $typeDir $unitType
		if (-not (Test-Path -LiteralPath $directory -PathType Container)) {
			continue
		}
		$files = @(Get-ChildItem -LiteralPath $directory -Recurse -File |
				Where-Object { $_.Extension -cin $unitExtensions } |
				Sort-Object -Property FullName)
		foreach ($file in $files) {
			if ($unitType -eq 'overrides') {
				$overrides.Add($file.FullName)
			} else {
				$units.Add($file.FullName)
			}
		}
		$dirCount++
		$fileCount += $files.Count
	}
}
Write-Host "发现 $dirCount 个目录，$fileCount 个单元文件。"

$data = Read-StateFile

function Read-StateFile {
	if (Test-Path -LiteralPath $dataFile) {
		$data = Get-Content -LiteralPath $dataFile -Raw | ConvertFrom-Json -AsHashtable
		if ($data -isnot [System.Collections.IDictionary]) {
			throw "状态文件必须是 JSON 对象: $dataFile"
		}
	}
	if ($needsMigration) {
		$data['installed'] = @()
		$legacyFile = Join-Path $root 'last.lst'
		if (Test-Path -LiteralPath $legacyFile -PathType Leaf) {
			$data['installed'] = @(Get-Content -LiteralPath $legacyFile)
		}
	}
	if ($data['installed'] -isnot [array]) {
		throw "状态文件的 installed 必须是数组: $dataFile"
	}
	$installed = [Collections.Generic.List[string]]::new()
	foreach ($path in $data['installed']) {
		if ($path -isnot [string] -or [string]::IsNullOrWhiteSpace($path)) {
			throw "状态文件的 installed 包含无效路径: $dataFile"
		}
		$installed.Add($path)
	}

	return $data
}

function Save-StateFile {
	$data['installed'] = @($installed.ToArray())
	$temporary = "$dataFile.$([guid]::NewGuid().ToString('N')).tmp"
	try {
		$json = ConvertTo-Json -InputObject $data -Depth 100
		[IO.File]::WriteAllText($temporary, "$json`n", [Text.UTF8Encoding]::new($false))
		[IO.File]::Move($temporary, $dataFile, $true)
	} finally {
		if ([IO.File]::Exists($temporary)) {
			[IO.File]::Delete($temporary)
		}
	}
}


function Get-ServiceContent([byte[]]$content) {
	$escapedRoot = $root.Replace('\', '\\').Replace('"', '\"').Replace('%', '%%').
	Replace("`n", '\n').Replace("`r", '\r').Replace("`t", '\t')
	$assignment = "HELPERS_DIR=$escapedRoot"
	if ($root -match '[\s\\"'']') {
		$assignment = "`"$assignment`""
	}
	$suffix = [Text.Encoding]::UTF8.GetBytes("`nEnvironment=$assignment`n")
	$result = [byte[]]::new($content.Length + $suffix.Length)
	[Buffer]::BlockCopy($content, 0, $result, 0, $content.Length)
	[Buffer]::BlockCopy($suffix, 0, $result, $content.Length, $suffix.Length)
	return , $result
}

function Install-Unit([string]$source, [string]$outputFile) {
	$target = & realpath -- $source
	if ($LASTEXITCODE -ne 0) {
		throw "无法解析源文件路径: $source"
	}
	$bytes = [IO.File]::ReadAllBytes($target)
	if ([IO.Path]::GetExtension($source) -ceq '.service') {
		$bytes = Get-ServiceContent $bytes
	}
	$hasher = [Security.Cryptography.SHA256]::Create()
	try {
		$signature = [BitConverter]::ToString($hasher.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
	} finally {
		$hasher.Dispose()
	}
	$signatureLine = "### GENERATED FILE - DO NOT EDIT ### SIGNATURE: $signature ### SRC: $target ### $safeString`n"
	if (Test-Path -LiteralPath $outputFile) {
		$content = [IO.File]::ReadAllText($outputFile)
		if (-not $content.Contains($safeString) -and $outputFile -cnotin $forceOverridePaths) {
			throw "目标文件已存在且不是由本脚本生成，必须手动处理: $outputFile"
		}
		if ($content.Contains($safeString) -and $content.Contains($signature)) {
			if (-not $installed.Contains($outputFile)) {
				$installed.Add($outputFile)
				Save-StateFile
			}
			Write-Host "[Skip] $outputFile (unchanged)"
			return
		}
		if (-not $content.Contains($safeString)) {
			Write-Host "[内嵌强制覆盖] $outputFile"
			[IO.File]::Delete($outputFile)
		}
	}

	[IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($outputFile)) | Out-Null
	if (-not $installed.Contains($outputFile)) {
		$installed.Add($outputFile)
		Save-StateFile
	}
	Write-Host "[Install] $outputFile"
	$header = [Text.Encoding]::UTF8.GetBytes($signatureLine)
	$stream = [IO.File]::Open($outputFile, [IO.FileMode]::Create, [IO.FileAccess]::Write)
	try {
		$stream.Write($header, 0, $header.Length)
		$stream.Write($bytes, 0, $bytes.Length)
	} finally {
		$stream.Dispose()
	}

	$basename = [IO.Path]::GetFileName($outputFile)
	foreach ($conflict in @("/etc/systemd/system/$basename", "/usr/lib/systemd/system/$basename")) {
		$item = Get-Item -LiteralPath $conflict -Force -ErrorAction SilentlyContinue
		if ($null -eq $item) {
			continue
		}
		if ($item.LinkType -eq 'SymbolicLink') {
			[IO.File]::Delete($conflict)
		} elseif ($basename -cin $forceOverride) {
			Write-Host "[内嵌强制覆盖] $conflict"
			[IO.File]::Delete($conflict)
		} else {
			throw "冲突文件已存在且不是符号链接，需要删除: $conflict"
		}
	}
}

# Persist the legacy list before removing any files.
Save-StateFile
foreach ($path in $installed.ToArray()) {
	if (Test-Path -LiteralPath $path) {
		if (-not [IO.File]::ReadAllText($path).Contains($safeString)) {
			if ($rm -or $path -cnotin $forceOverridePaths) {
				throw "目标文件已存在且不是由本脚本生成，必须手动处理: $path"
			}
		} else {
			Write-Host "[Delete] $path"
			[IO.File]::Delete($path)
		}
	}
	$installed.Remove($path) | Out-Null
	Save-StateFile
}

if ($rm) {
	return
}

$enables = [Collections.Generic.List[string]]::new()
foreach ($unit in $units) {
	$basename = [IO.Path]::GetFileName($unit)
	if ([IO.File]::ReadAllText($unit).Contains('[Install]')) {
		$enables.Add($basename)
	}
	Install-Unit $unit (Join-Path $store $basename)
}
foreach ($override in $overrides) {
	$basename = [IO.Path]::GetFileName($override)
	Install-Unit $override (Join-Path $store "$basename.d/my-override.conf")
}
foreach ($typeDir in $identities) {
	$post_script1 = Join-Path $typeDir "post-script.ps1"
	$post_script2 = Join-Path $typeDir "post-script.sh"
	if (Test-Path -LiteralPath $post_script1) {
		& pwsh -File $post_script1
		if ($LASTEXITCODE -ne 0) {
			throw "执行 $post_script1 失败: $LASTEXITCODE"
		}
	}
	if (Test-Path -LiteralPath $post_script2) {
		& bash $post_script2
		if ($LASTEXITCODE -ne 0) {
			throw "执行 $post_script2 失败: $LASTEXITCODE"
		}
	}
}

Write-Host '+ systemctl daemon-reload'
& systemctl daemon-reload
if ($LASTEXITCODE -ne 0) {
	throw "systemctl daemon-reload 失败: $LASTEXITCODE"
}
Write-Host "+ systemctl enable --now --no-block ..."
& systemctl enable --now --no-block @enables
if ($LASTEXITCODE -ne 0) {
	Write-Warning "systemctl enable 失败: $LASTEXITCODE"
}
Write-Host "+ systemctl list-units ..."
& systemctl list-units --no-legend @enables
Write-Host "+ systemctl list-units ...`n"
if ($LASTEXITCODE -ne 0) {
	Write-Warning "systemctl list-units 失败: $LASTEXITCODE"
}

Write-Host "+ systemd-analyze verify ..."
& systemd-analyze verify @enables
Write-Host "+ systemd-analyze verify ...`n"

Write-Host "`n全部复制并启动完成 😊`n"
