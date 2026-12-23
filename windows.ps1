# What host.luau asks of awk, ps and /proc on Linux, for Windows PowerShell 5.1 and later.
param([Parameter(Mandatory)][ValidateSet('chats', 'last', 'memory', 'processes', 'tails')][string]$Op)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding $false
$out = New-Object System.IO.StreamWriter ([Console]::OpenStandardOutput()), $utf8
$out.NewLine = "`n"

# A chat that is open is being written to, so writers are let in. Nothing when it can't be read.
function Open-Chat([string]$Path) {
	try {
		$file = [System.IO.File]::Open($Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
	} catch [System.IO.IOException], [System.UnauthorizedAccessException] {
		return $null
	}
	return New-Object System.IO.StreamReader $file, $utf8
}

switch ($Op) {
	# Paths come in on stdin, one per line. Each file answers with its path and first two lines.
	'chats' {
		$paths = New-Object System.IO.StreamReader ([Console]::OpenStandardInput()), $utf8
		while ($null -ne ($path = $paths.ReadLine())) {
			$lines = Open-Chat $path
			if ($null -eq $lines) { continue }
			$first = $lines.ReadLine()
			$second = $lines.ReadLine()
			$lines.Dispose()
			if ($null -ne $second) {
				$out.WriteLine($path)
				$out.WriteLine($first)
				$out.WriteLine($second)
			}
		}
	}
	# Paths come in the same way. Each file answers with its path and the time of its last message.
	'last' {
		$paths = New-Object System.IO.StreamReader ([Console]::OpenStandardInput()), $utf8
		while ($null -ne ($path = $paths.ReadLine())) {
			$lines = Open-Chat $path
			if ($null -eq $lines) { continue }
			$last = $null
			while ($null -ne ($line = $lines.ReadLine())) {
				if ($line.StartsWith('{"type":"message"', [System.StringComparison]::Ordinal)) { $last = $line }
			}
			$lines.Dispose()
			if ($last -match '"timestamp":"([^"]+)"') {
				$out.WriteLine($path)
				$out.WriteLine($Matches[1])
			}
		}
	}
	# As 'last', from only the end of each file.
	'tails' {
		$paths = New-Object System.IO.StreamReader ([Console]::OpenStandardInput()), $utf8
		while ($null -ne ($path = $paths.ReadLine())) {
			$lines = Open-Chat $path
			if ($null -eq $lines) { continue }
			$file = $lines.BaseStream
			[void]$file.Seek(-[Math]::Min(65536, $file.Length), [System.IO.SeekOrigin]::End)
			$last = $null
			while ($null -ne ($line = $lines.ReadLine())) {
				if ($line.StartsWith('{"type":"message"', [System.StringComparison]::Ordinal)) { $last = $line }
			}
			$lines.Dispose()
			if ($last -match '"timestamp":"([^"]+)"') {
				$out.WriteLine($path)
				$out.WriteLine($Matches[1])
			}
		}
	}
	# Named as in /proc/meminfo; what can still be committed stands in for free swap.
	'memory' {
		$os = Get-CimInstance Win32_OperatingSystem
		$out.WriteLine("MemTotal: $($os.TotalVisibleMemorySize)")
		$out.WriteLine("MemAvailable: $($os.FreePhysicalMemory)")
		$out.WriteLine("SwapTotal: $($os.TotalVirtualMemorySize)")
		$out.WriteLine("SwapFree: $($os.FreeVirtualMemory)")
	}
	# Windows reuses the ids of ended processes, so a parent younger than its child isn't its parent.
	'processes' {
		$all = @(Get-CimInstance Win32_Process)
		$started = @{}
		foreach ($process in $all) { $started[$process.ProcessId] = $process.CreationDate }
		foreach ($process in $all) {
			$parent = $process.ParentProcessId
			if ($parent -ne $process.ProcessId -and $started[$parent] -le $process.CreationDate) {
				$line = if ($process.CommandLine) { $process.CommandLine -replace '\s+', ' ' } else { $process.Name }
				$out.WriteLine("$($process.ProcessId) $parent $line")
			}
		}
	}
}
$out.Flush()
