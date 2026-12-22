[CmdletBinding()]
param()

Set-StrictMode -Version Latest

$PATH_VAR_NAME = if ($IsWindows) { 'Path' } else { 'PATH' }
$PATH_SEPARATOR = if ($IsWindows) { ';' } else { ':' }
$SYSTEM_TYPE = if ($IsLinux) { 'linux' } elseif ($IsWindows) { 'windows' } else { throw 'Unsupported system type' }
$projectRoot = Split-Path -Parent (Split-Path -Parent $MyInvocation.MyCommand.Path)
if (-not (Test-Path "$projectRoot/.git" -PathType Container)) {
	throw "项目结构异常: $projectRoot 不是一个有效的 Git 仓库"
}
. "$projectRoot/actions/$SYSTEM_TYPE/lib.ps1"

function ExplainMyError {
	param (		$err	)

	if ($err -is [ExecException]) {
		Write-Host "`e[38;5;9m捕获到子命令运行错误:`n`t$($err.Exception.Message) - 返回值 $($err.Exception.Data['exitCode'])`e[0m"
		Write-Host "$($err.Exception.Data['output'])"
		Write-Host "`e[38;5;11m$($err.Exception.Data['error'])`e[0m"
		Write-Host "$($err.Exception.Data['command'])"

	} else {
		Write-Host "`e[38;5;9m捕获到错误:`n`t$($err.Exception.Message)`e[0m"

		Write-Host "附带数据:"
		if ($err.Exception.Data.Count -gt 0) {
			$err.Exception.Data | Format-List | Out-Host
		} else {
			Write-Host "  `e[2m<无>`e[0m"
		}

		Write-Host "栈信息:`n`e[2m$($err.ScriptStackTrace)`e[0m"
	}
}

function Start-InstallFile {
	[CmdletBinding()]
	param(
		[string]$ScriptName
	)

	Write-Debug "执行安装脚本: $ScriptName"

	try {
		. "$projectRoot/actions/$SYSTEM_TYPE/$ScriptName"
	} catch {
		ExplainMyError $_
		throw
	}
}

function ConvertTo-Command {
	param (
		[Parameter(Position = 0, ValueFromRemainingArguments)][string[]]$argv
	)

	if ($argv.Length -eq 0) {
		throw "ConvertTo-Command: 参数不能为空"
	}
	if ($argv.Length -eq 1) {
		return $argv[0], @()
	}

	return $argv[0], $argv[1..($argv.Length - 1)]
}

class ExecException : System.Exception {
	ExecException([string]$Message, [hashtable]$result) : base($Message) {
		$dic = [System.Collections.IDictionary]$this.Data
		foreach ($h in $result.GetEnumerator()) {
			$dic.Add($h.Name, $h.Value)
		}
	}
}

function Start-CommandMuted {
	return (Start-Command @args -ErrorAction SilentlyContinue).exitCode
}

function Start-CommandOutput {
	return (Start-Command @args).output
}
function Start-CommandJson {
	return (Start-Command @args).output | ConvertFrom-Json -AsHashtable
}

function Start-Command {
	[CmdletBinding()]
	param (
		[Parameter(Position = 0, ValueFromRemainingArguments)][string[]]$argv
	)

	($command, $arguments) = ConvertTo-Command @argv

	$processInfo = New-Object System.Diagnostics.ProcessStartInfo
	if (-not [System.IO.Path]::IsPathRooted($command)) {
		try {
			$found = Get-Command $command -CommandType Application -ErrorAction Stop | Select-Object -First 1
		} catch {
			throw "Start-Command: 未找到命令 $command | Path=$env:PATH"
		}
		if ($found.CommandType -eq 'Application') {
			$command = $found.Source
		} else {
			throw "Start-Command: 命令 $command 似乎不是一个可执行文件 ($($found.CommandType))"
		}
	}
	$processInfo.FileName = $command

	for ($i = 0; $i -lt $arguments.Length; $i++) {
		$processInfo.ArgumentList.Add($arguments[$i])
	}
	$processInfo.CreateNoWindow = $true
	$processInfo.RedirectStandardOutput = $true
	$processInfo.RedirectStandardError = $true
	$processInfo.UseShellExecute = $false
	$processInfo.KillOnParentExit = $true
	$processInfo.WorkingDirectory = Get-Location

	$process = New-Object System.Diagnostics.Process
	$process.StartInfo = $processInfo

	Write-Debug "执行外部程序 $($command + ' ' + ($arguments -join ' '))"
	try {
		[void]$process.Start()
		$process.WaitForExit()

		$result = @{
			command  = $argv
			exitCode = $process.ExitCode
			output   = $process.StandardOutput.ReadToEnd()
			error    = $process.StandardError.ReadToEnd()
		}

		if ($process.ExitCode -ne 0) {
			# $process | Format-Table | Out-Host
			Write-Error -Exception ([ExecException]::new("命令执行失败", $result))
		}

		return $result
	} finally {
		$process.Dispose()
	}
}


class StateFile {
	hidden [string]$path
	[string[]]$installed
	hidden [bool]$loaded = $false

	StateFile($path) {
		$this.path = $path
		$this.installed = @()
		$this.Load()
	}

	Load() {
		if ($this.loaded) {
			return
		}

		if (Test-Path -LiteralPath $this.path) {
			$data = Get-Content -LiteralPath $this.path -Raw | ConvertFrom-Json -AsHashtable
			if ($data -isnot [System.Collections.IDictionary]) {
				throw "状态文件必须是 JSON 对象: $this.path"
			}
		} else {
			$data = @{}
		}
		if ($null -eq $data['installed']) {
			$data['installed'] = @()
		} else {
			if ($data['installed'] -isnot [array]) {
				throw "状态文件的 installed 必须是数组: $this.path"
			}
		}

		$legacyFile = '/etc/systemd/custom/last.lst'
		$needsMigration = ($data['installed'].Count -eq 0) -and (Test-Path -LiteralPath $legacyFile -PathType Leaf)
		if ($needsMigration) {
			$data['installed'] = @(Get-Content -LiteralPath $legacyFile)
		}
		$this.installed = @()
		foreach ($path in $data['installed']) {
			if ($path -isnot [string] -or [string]::IsNullOrWhiteSpace($path)) {
				throw "状态文件的 installed 包含无效路径: $path"
			}
			$this.installed += $path
		}

		$this.loaded = $true
	}

	Save() {
		$temporary = "$this.path.$([guid]::NewGuid().ToString('N')).tmp"
		try {
			$json = ConvertTo-Json -InputObject @{ installed = $this.installed } -Depth 100
			[IO.File]::WriteAllText($temporary, "$json`n", [Text.UTF8Encoding]::new($false))
			[IO.File]::Move($temporary, $this.path, $true)

			$legacyFile = '/etc/systemd/custom/last.lst'
			if (Test-Path -LiteralPath $legacyFile -PathType Leaf) {
				Remove-Item -LiteralPath $legacyFile -Force
			}
		} finally {
			if ([IO.File]::Exists($temporary)) {
				[IO.File]::Delete($temporary)
			}
		}
	}
}

class SafeMultipleWriter {
	hidden [string]$rootFs
	hidden [string]$commentChar
	hidden [hashtable]$files = @{}
	hidden [string[]]$deletes = @()

	SafeMultipleWriter([string]$rootFs, $commentChar) {
		$this.rootFs = $rootFs
		$this.commentChar = $commentChar
	}

	PrepareWrite([string]$templateFile, [string]$path, [string]$content) {
		if ($this.files.ContainsKey($path)) {
			throw "路径已被写入: $path"
		}

		# Write-Host "写入路径: $templateFile -> $path"
		$this.files[$path] = [ordered]@{
			path         = $path
			templateFile = $templateFile
			content      = $content
		}
	}

	PrepareDelete([string]$path) {
		$this.deletes += $path
	}
	
	[hashtable] Finish() {
		return $this.Finish($false)
	}

	[hashtable] Finish([bool]$removeMode) {
		$chs = @{}
		Write-Host "开始写入 $($this.files.Count + $this.deletes.Count) 个文件..."
		foreach ($path in $this.files.Values) {
			$write = [SafeFileWriter]::new($this.rootFs, $this.commentChar)
			if ($removeMode) {
				$ch = $write.Delete($path['path'])
			} else {
				$ch = $write.Write($path['templateFile'], $path['path'], $path['content'])
			}
			$chs[$path['path']] = $ch
		}
		foreach ($path in $this.deletes) {
			$write = [SafeFileWriter]::new($this.rootFs, $this.commentChar)
			$ch = $write.Delete($path)
			$chs[$path] = $ch
		}
		Write-Host "写入了 $($chs.Count) 个文件，删除了 $($this.deletes.Count) 个文件"
		return $chs
	}
}

# 安全文件写入器，确保只写入由本脚本生成的文件（或创建新文件）
class SafeFileWriter {
	hidden static [string[]]$forceOverride = @()
	hidden [string]$safeString = '8bef4d24-6d21-4661-9d5a-dfc02eea9b84'
	hidden [string]$rootFs
	hidden [string]$commentChar

	SafeFileWriter([string]$rootFs, [string]$commentChar) {
		$this.rootFs = $rootFs
		$this.commentChar = $commentChar
	}

	static SetForceOverride([string[]]$forceOverride) {
		[SafeFileWriter]::forceOverride += $forceOverride
	}

	[string]pathOf($file) {
		return Join-Path $this.rootFs $file
	}
	
	[string]CheckSafeWrite([string]$filePath) {
		return $this.CheckSafeWrite($filePath, $false)
	}
	[string]CheckSafeWrite([string]$filePath, [bool]$force) {
		$stat = Get-Item -LiteralPath $filePath -Force -ErrorAction SilentlyContinue
		if ($null -eq $stat) {
			return ""
		}
		
		if ($stat.LinkType -eq 'SymbolicLink') {
			Write-Debug "发现非预期的符号链接: $filePath"
			Remove-Item $filePath | Out-Null
		}
		
		$content = Get-Content $filePath -Encoding UTF8 -Raw
		if ($content -notlike "*$($this.safeString)*") {
			if (-not $force) {
				if ([SafeFileWriter]::forceOverride -contains $filePath) {
					Write-Debug "[内置强制覆盖] $filePath"
				} else {
					throw "目标文件已存在且不是由本脚本生成，拒绝写入，必须手动处理: $filePath"
				}
			} else {
				Write-Debug "[强制覆盖] $filePath"
			}
		} else {
			Write-Debug "[写入文件] $filePath"
		}
		return $content
	}

	[bool] Delete([string]$path) {
		return $this.Delete($path, $false)
	}
	[bool] Delete([string]$path, [bool]$force) {
		$resultFile = $this.pathOf($path)
		
		if (-not (Test-Path -LiteralPath $resultFile -PathType Leaf)) {
			return $false
		}
		$this.CheckSafeWrite($resultFile, $force) | Out-Null
		Remove-Item -LiteralPath $resultFile -Force | Out-Null
		return $true
	}
	
	[bool] Copy([string]$src, [string]$path) {
		return $this.Write($src, $path, [IO.File]::ReadAllText($src))
	}

	[bool] Write([string]$templateFile, [string]$path, [string]$content) {
		$resultFile = $this.pathOf($path)
		$existsContent = $this.CheckSafeWrite($resultFile)

		# Ensure the directory exists
		$directory = Split-Path -Parent $resultFile
		New-Item -ItemType Directory -Path $directory -Force | Out-Null
		
		$signature = ""
		$hasher = [Security.Cryptography.SHA256]::Create()
		try {
			$text = Get-Content $templateFile -Encoding UTF8 -Raw
			[byte[]]$bytes = [System.Text.Encoding]::UTF8.GetBytes($text)
			$signature = [BitConverter]::ToString($hasher.ComputeHash($bytes)).Replace('-', '').ToLowerInvariant()
		} finally {
			$hasher.Dispose()
		}
		$finalContent = "$($this.commentChar) GENERATED FILE - DO NOT EDIT.`n"
		$finalContent += "$($this.commentChar) SIGNATURE: $signature | $($this.safeString)`n"
		$finalContent += "$($this.commentChar) SRC: $templateFile`n"
		$finalContent += $content

		if ($existsContent -eq $finalContent) {
			Write-Debug "   - 内容未改变"
			return $false
		}

		[IO.File]::WriteAllText($resultFile, $finalContent, [Text.UTF8Encoding]::new($false))
		return $true
	}
}


class PathListFile {
	static [PathListFile]$system

	static PathListFile() {
		[PathListFile]::system = [PathListFile]::new('/etc/profile.d/path-var.lst')
	}

	[string]$File
	hidden [System.Collections.Generic.List[string]]$Paths

	PathListFile([string]$file) {
		$this.File = $file
		$this.Paths = [System.Collections.Generic.List[string]]::new()
		if (Test-Path $file) {
			(Get-Content -Path $file -Encoding UTF8 -ErrorAction SilentlyContinue) | ForEach-Object {
				$this.Paths.Add($_)
			}
		}
	}

	[void] Save([bool]$updateCurrent) {
		if ($null -ne $this.Paths) {
			Set-Content -Path $this.File -Value $($this.Paths -join "`n") -Encoding UTF8
		}
		if ($updateCurrent) {
			$list = @($this.Paths)
			$list += $env:PATH -split $global:PATH_SEPARATOR
			$env:PATH = ($list -join $global:PATH_SEPARATOR)
		}
	}

	[void] Add([string]$path) {
		if (-not $this.Paths.Contains($path)) {
			$this.Paths.Add($path)
		}
	}
}

class EnvironmentFile {
	[string]$File
	hidden [System.Collections.Generic.Dictionary[string, string]]$Values
	hidden [string[]]$rawLines
	hidden [System.Collections.Generic.List[string]]$PathVar

	hidden [bool]$ExportMode

	static [EnvironmentFile]$system 

	static EnvironmentFile() {
		[EnvironmentFile]::system = [EnvironmentFile]::new("/etc/profile.d/50-environment.sh")
	}

	EnvironmentFile([string]$file) {
		$this.File = $file
		$this.Values = [System.Collections.Generic.Dictionary[string, string]]::new()
		$this.read()
	}

	hidden [void] read() {
		$this.rawLines = @(Get-Content -Path $this.File -Encoding UTF8 -ErrorAction SilentlyContinue)
		foreach ($line in $this.rawLines) {
			$line = $line.Trim()
			if ($line -like "#*") {
				continue
			}
			if ($line -like "export *") {
				$this.ExportMode = $true
				$line = $line.Substring(7).Trim()
			}
			if ($line -match "^([^=]+)=(.*)$") {
				$this.Set($matches[1], $matches[2])
			}
		}
		while ($this.rawLines.Count -gt 0 -and $this.rawLines[-1].Trim() -eq "") {
			$this.rawLines.RemoveAt($this.rawLines.Count - 1)
		}
	}

	[System.Collections.Generic.List[string]] GetPath() {
		if ($null -eq $this.PathVar) {
			$this.PathVar = [System.Collections.Generic.List[string]]::new()
		}
		return $this.PathVar
	}

	[string] Get([string]$key) {
		if ("path" -ieq $key) {
			raise "PATH 变量不可直接获取"
		}
		if ($this.Values.ContainsKey($key)) {
			return $this.Values[$key]
		}
		return $null
	}

	[bool] Has([string]$key) {
		if ("path" -ieq $key) {
			return $null -ne $this.PathVar
		}
		return $this.Values.ContainsKey($key)
	}

	[void] Set([string]$key, [string]$value) {
		if ("path" -ieq $key) {
			$list = $this.GetPath()
			$list.Clear()
			foreach ($p in $value -split $global:PATH_SEPARATOR) {
				$list.Add($p)
			}
		} else {
			$this.Values[$key] = $value
		}
	}

	[void] Save([bool] $apply_current) {
		$vals = @{}
		foreach ($key in $this.Values.Keys) {
			$vals[$key] = $this.Values[$key]
		}
		if ($null -ne $this.PathVar) {
			$vals[$global:PATH_VAR_NAME] = ($this.PathVar -join $global:PATH_SEPARATOR)
		}
		$export = ""
		if ($this.ExportMode) {
			$export = "export "
		}
					
		$keys = $vals.Keys
		for ($i = 0; $i -lt $this.rawLines.Length; $i++) {
			$line = $this.rawLines[$i].Trim()
			if ($line -like "#*") {
				continue
			} elseif ($line -match "^(export )?([^=]+)=(.*)$") {
				$key = $matches[2]
				if ($vals.ContainsKey($key)) {
					$this.rawLines[$i] = "${export}$key=$($vals[$key])"
					$keys = $keys | Where-Object { $_ -ne $key }
				} else {
					$this.rawLines.RemoveAt($i)
					$i--
				}
			} # 异常行，不动
		}
		foreach ($key in $keys) {
			# 添加新的
			$this.rawLines += "${export}$key=$($vals[$key])"
		}
		Write-Debug "写入文件: $($this.File)"
		Write-Debug "最终值: $($vals | Out-String)"
		Set-Content -Path $this.File -Value ($this.rawLines -join "`n") -Encoding UTF8
		if ($apply_current) {
			foreach ($key in $vals.Keys) {
				[Environment]::SetEnvironmentVariable($key, $vals[$key], "Process")
			}
		}
	}
}

class IdentityFolders {
	[string[]]$List

	IdentityFolders() {
		$this.List = @()
		$this.tryMachineId()
		$this.tryHostname() 

		if ($this.List.Count -eq 0) {
			throw '未找到任何服务定义目录'
		}

		if (-not $this.push('shared')) {
			throw '丢失shared目录'
		}
	}

	tryHostname() {
		if ($global:IsLinux) {
			$hostnameJson = Start-CommandJson hostnamectl --json=short
			$hostname = $hostnameJson.Hostname
			if ($hostname -isnot [string] -or [string]::IsNullOrWhiteSpace($hostname)) {
				Write-Host -ForegroundColor Yellow 'hostnamectl 没有返回有效的主机名'
			} else {
				[void]$this.push($hostname)
			}
		} else {
			throw "暂未实现"
		}
 }

	tryMachineId() {
		if (-not $global:IsLinux) {
			return
		}
		$machineIdFile = '/etc/machine-id'
		if (-not (Test-Path -LiteralPath $machineIdFile -PathType Leaf)) {
			throw '系统文件 /etc/machine-id 不存在（运行 systemd-machine-id-setup ）'
		}

		$machineId = Get-Content $machineIdFile -Encoding UTF8 -Raw
		$machineId = $machineId.Trim()
		[void]$this.push($machineId)
	}

	[bool] push($id) {
		$path = Join-Path $global:projectRoot 'services' $id
		if (Test-Path -LiteralPath $path -PathType Container) {
			$this.List += $path
			return $true
		}
		return $false
	}
}
