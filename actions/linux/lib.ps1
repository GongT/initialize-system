class SystemdManager {
	[Collections.Generic.List[string]]$enables = [Collections.Generic.List[string]]::new()
	hidden $writer = [SafeMultipleWriter]::new([SystemdManager]::UnitsFolder(), "###")

	static [string]UnitsFolder() {
		return '/usr/local/lib/systemd/system'
	}

	Finalize() {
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

	[object[]] read([string]$path) {
		$lines = @(Get-Content -Path $path -Encoding UTF8)

		# 检查是否存在安装需求
		$index_index = [Array]::FindIndex($lines, [Predicate[string]] {
				param($item) $item -eq "[install]"
			})

		# 处理 [Service] 节，确保它是最后一个节，并添加环境变量
		$service_index = [Array]::FindIndex($lines, [Predicate[string]] {
				param($item) $item -eq "[service]"
			})
		if ($service_index -ge 0) {
			$last_section = [Array]::FindLastIndex($lines, [Predicate[string]] {
					param($item) $item -match "^\[.*\]$"
				})
				
			# 检查最后一个节是否是 [Service]，如果不是则抛出异常
			if ($last_section -ne $service_index) {
				throw "服务单元文件的 [Service] 部分必须在最后: $path"
			}

			$lines += @("Environment=HELPERS_DIR=$(Join-Path $global:projectRoot 'helpers')")
		}

		return @($lines, ($index_index -ge 0))
	}

	[string] Create([string]$templateFile) {
		$name = Split-Path -Path $templateFile -Leaf
		$data, $needsEnable = $this.read($templateFile)
		$this.writer.PrepareWrite($templateFile, $name, $data -join "`n")
		if ($needsEnable) {
			$this.enables.Add($name)
		}
		return $name
	}

	[string] Override([string]$templateFile) {
		$name = Split-Path -Path $templateFile -Leaf
		$data, $needsEnable = $this.read($templateFile)
		$outName = "$name.d/my-override.conf"
		$this.writer.PrepareWrite($templateFile, $outName, $data -join "`n")
		if ($needsEnable) {
			$this.enables.Add($name)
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
