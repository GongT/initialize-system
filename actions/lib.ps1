Set-StrictMode -Version Latest

function Start-InstallFile {
	param(
		[string]$ScriptName
	)

	Write-Host -ForegroundColor Green "执行安装脚本: $ScriptName"
	pwsh -File "$self_location/$SYSTEM_TYPE/$ScriptName"
	if ($LASTEXITCODE -ne 0) {
		throw "执行脚本 $ScriptName 失败"
	}
}

function Start-Command {
	param (
		[Parameter(Position = 1, ValueFromRemainingArguments)]
		[string[]]$Command
	)

	$processInfo = New-Object System.Diagnostics.ProcessStartInfo
	$cmd = $Command[0]
	if (-not [System.IO.Path]::IsPathRooted($cmd)) {
		$found = Get-Command $cmd
		if ($found.CommandType -eq 'Application') {
			$cmd = $found.Source
		} else {
			throw "Start-Command: 命令 $cmd 似乎不是一个可执行文件 ($($found.CommandType))"
		}
	}
	$processInfo.FileName = $cmd

	for ($i = 1; $i -lt $Command.Length; $i++) {
		$processInfo.ArgumentList.Add($Command[$i])
	}
	$processInfo.RedirectStandardOutput = $true
	$processInfo.RedirectStandardError = $false
	$processInfo.UseShellExecute = $false

	$process = New-Object System.Diagnostics.Process
	$process.StartInfo = $processInfo
	
	Write-Host "+ $($Command -join ' ')"
	try {
		$process.Start()
		$process.WaitForExit()
	} finally {
		$process.Dispose()
	}

	if ($process.ExitCode -ne 0) {
		$process | Format-Table | Out-Host
		throw "命令执行失败: `"$($Command -join '" "')`""
	}

	return $process.StandardOutput.ReadToEnd()
}

$r = Start-Command echo yes
Write-Host $r
