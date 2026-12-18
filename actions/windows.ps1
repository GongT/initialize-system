#Requires -Version 7.1

[CmdletBinding()]
param()
Set-StrictMode -Version Latest

. "$(Split-Path -Parent $MyInvocation.MyCommand.Path)/lib.ps1"


function Main {


	# Invoke-PlatformSpecificAction "systemd"
}

try {
	Main
} catch {
	ExplainMyError -err $_
}
