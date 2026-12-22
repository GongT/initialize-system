function Write-EnvironmentFile {
	env
	$lines = @()
	$paths = @("/usr/local/bin", "/usr/bin", "/usr/local/sbin", "/usr/sbin")
	if (Get-Command 'go' -ErrorAction SilentlyContinue) {
		Write-Host "发现 Go 环境，服务内容增加 Go 路径..."
		go env -changed | ForEach-Object { $lines += $_ }
		$paths += ((Get-Command 'go' -ErrorAction SilentlyContinue).Source | Split-Path -Parent)
	}
	if ($null -ne $env:PNPM_HOME) {
		Write-Host "发现 PNPM 环境，服务内容增加 PNPM 路径..."
		$lines += "PNPM_HOME=$($env:PNPM_HOME)"
		$paths += Join-Path $($env:PNPM_HOME) 'bin'
	}

	$lines += "PATH=$(($paths | Sort-Object -Unique) -join ':')"
	Set-Content -Path "$global:projectRoot/.environment" -Value ($lines -join "`n") -Encoding UTF8
}


class SystemdUnitSection {
	[string]$Title
	hidden [System.Collections.Generic.List[string]]$Lines
	hidden [string]$File

	SystemdUnitSection([string]$title, [string]$file) {
		$this.Title = $title
		$this.File = $file
		$this.Lines = [System.Collections.Generic.List[string]]::new()
	}

	[void] AddLine([string]$line) {
		$this.Lines.Add($line.Trim())
	}
	
	[void] AddLines([string[]]$lines) {
		$lines | ForEach-Object {
			$this.Lines.Add($_.Trim())
		}
	}

	[void] AddLine([hashtable]$values) {
		foreach ($key in $values.Keys) {
			$this.Lines.Add("$key=$($values[$key])".Trim())
		}
	}

	[void] SetValue([string]$key, [string]$value) {
		$this.Lines.Add("$key=$value".Trim())
	}

	[void] AssertValue([string]$key, [string]$expected) {
		$this.AssertValue($key, $expected, $false)
	}
	[void] AssertValue([string]$key, [string]$expected, [bool]$missingOk) {
		$value = $this.GetFirst($key)
		if ($value -ne $expected) {
			if (($null -eq $value) -and $missingOk) {
				$this.SetValue($key, $expected)
				return
			}
			throw "单元文件断言失败: $key 的值缺失，期望值为 '$expected'`n`t文件: $($this.File)"
		}
	}
	
	[void] DeleteValue([string]$key) {
		$this.Lines.Where({ $_ -inotmatch "^$key\s*=" }) | ForEach-Object { $this.Lines.Remove($_) }
	}

	[string[]] GetValues([string] $key) {
		return $this.Lines.Where({ $_ -imatch "^$key\s*=" }) | ForEach-Object { ($_ -split '=', 2)[1] }
	}

	[string] GetFirst([string] $key) {
		return $this.GetValues($key) | Select-Object -First 1
	}

	[string] ToString() {
		return "[{0}]`n{1}" -f $this.Title, ($this.Lines -join "`n")
	}
}

class SystemdUnit {
	hidden [string]$File
	[string]$Name
	[string]$Kind
	hidden [System.Collections.Generic.Dictionary[string, SystemdUnitSection]]$Sections
	hidden [string[]]$SECTION_ORDER = @("Unit", "Install")

	SystemdUnit([string]$filePath) {
		$this.File = $filePath
		$this.Name = Split-Path -Path $filePath -Leaf
		$this.Kind = Split-Path -Path $filePath -Extension
		$this.Kind = $this.Kind.ToLower().TrimStart(".")

		$this.Sections = [System.Collections.Generic.Dictionary[string, SystemdUnitSection]]::new()
		$currentSection = ""
		$lines = @(Get-Content -Path $filePath -Encoding UTF8)
		foreach ($line in $lines) {
			if ("" -eq $line.Trim()) {
				continue
			}
			if ($line -imatch "^\[(.*)\]$") {
				$currentSection = $matches[1]
				if (-not $this.Sections.ContainsKey($currentSection)) {
					$this.Sections[$currentSection] = [SystemdUnitSection]::new($currentSection, $filePath)
				}
			} elseif ($currentSection -ne "") {
				$this.Sections[$currentSection].AddLine($line)
			}
		}
	}

	[SystemdUnitSection] GetSection([string]$name) {
		if ($this.Sections.ContainsKey($name)) {
			return $this.Sections[$name]
		}
		return $null
	}

	[SystemdUnitSection] EnsureSection([string]$name) {
		if (-not $this.Sections.ContainsKey($name)) {
			$this.Sections[$name] = [SystemdUnitSection]::new($name, $this.File)
		}
		return $this.Sections[$name]
	}

	[string] ToString() {
		$orderedSections = @()
		foreach ($sectionName in $this.SECTION_ORDER) {
			if ($this.Sections.ContainsKey($sectionName)) {
				$orderedSections += $this.Sections[$sectionName].ToString()
			}
		}
		foreach ($section in $this.Sections.Values) {
			if ($this.SECTION_ORDER -notcontains $section.Title) {
				$orderedSections += $section.ToString()
			}
		}
		return $orderedSections -join "`n`n"
	}
}


class SystemdManager {
	[Collections.Generic.List[string]]$enables = [Collections.Generic.List[string]]::new()
	hidden $writer = [SafeMultipleWriter]::new([SystemdManager]::UnitsFolder(), "###")

	static [string]UnitsFolder() {
		return '/usr/local/lib/systemd/system'
	}

	Finalize() {
		Write-EnvironmentFile
		$chs = $this.writer.Finish()

		$units = @()
		for ($i = 0; $i -lt $this.enables.Count; $i++) {
			$name = $this.enables[$i]
			if ($chs[$name]) {
				$units += $name
			}
		}
		
		Write-Host "正在完成最后步骤，有 $($units.Count) 个单元文件，其中 $($units.Count) 个需要启用……"
		Start-Command systemctl daemon-reload | Out-Null
		if ($units.Count -gt 0) {
			$chk = Start-Command systemd-analyze verify @units -ErrorAction SilentlyContinue
			Write-Host $chk.output
			Write-Host $chk.error
			Start-Command systemctl reenable --no-block @units | Out-Null
			Start-Command systemctl start --no-block @units | Out-Null
			# Start-Command systemctl list-units --no-legend @units | Out-Null
		} else {
			Write-Host "没有任何修改"
		}
		Write-Host "`n全部复制并启动完成 😊`n"
	}

	[string] Create([string]$templateFile) {
		return $this.Create($templateFile, $null)
	}
	[string] Create([string]$templateFile, [Action[SystemdUnit]]$callback) {
		$unit = [SystemdUnit]::new($templateFile)
		if ($null -ne $callback) {
			$callback.Invoke($unit)
		}
		$service = $unit.GetSection("Service")
		if ($null -ne $service) {
			$service.AddLines(@(
					"Environment=HELPERS_DIR=$(Join-Path $global:projectRoot 'helpers')",
					"EnvironmentFile=$global:projectRoot/.environment"
				))
		}

		$this.writer.PrepareWrite($templateFile, $unit.Name, $unit.ToString())
		if ($null -ne $unit.GetSection("Install")) {
			$this.enables.Add($unit.Name)
		}
		return $unit.Name
	}

	[string] Override([string]$templateFile) {
		return $this.Override($templateFile, $null)
	}
	[string] Override([string]$templateFile, [Action[SystemdUnit]]$callback) {
		$unit = [SystemdUnit]::new($templateFile)
		if ($null -ne $callback) {
			$callback.Invoke($unit)
		}
		$service = $unit.GetSection("Service")
		if ($null -ne $service) {
			$service.AddLines(@(
					"Environment=HELPERS_DIR=$(Join-Path $global:projectRoot 'helpers')",
					"EnvironmentFile=$global:projectRoot/.environment"
				))
		}

		$outName = "$($unit.Name).d/my-override.conf"
		$this.writer.PrepareWrite($templateFile, $outName, $unit.ToString())
		if ($null -ne $unit.GetSection("Install")) {
			# TODO: 检查原始单元文件是否有 [Install] 节
			$this.enables.Add($unit.Name)
		}
		return $outName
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
		$hostnameJson = Start-CommandJson hostnamectl --json=short
		$hostname = $hostnameJson.Hostname
		if ($hostname -isnot [string] -or [string]::IsNullOrWhiteSpace($hostname)) {
			Write-Host -ForegroundColor Yellow 'hostnamectl 没有返回有效的主机名'
		} else {
			[void]$this.push($hostname)
		}
 }

	tryMachineId() {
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
