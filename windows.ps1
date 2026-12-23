# What host.luau asks of awk, ps and /proc on Linux, for Windows PowerShell 5.1 and later.
param([Parameter(Mandatory)][ValidateSet('chats', 'memory', 'processes')][string]$Op)

$ErrorActionPreference = 'Stop'
$utf8 = New-Object System.Text.UTF8Encoding $false
$out = New-Object System.IO.StreamWriter ([Console]::OpenStandardOutput()), $utf8
$out.NewLine = "`n"

switch ($Op) {
	# Paths come in on stdin, one per line. Each file answers with its path and first two lines.
	'chats' {
		$paths = New-Object System.IO.StreamReader ([Console]::OpenStandardInput()), $utf8
		while ($null -ne ($path = $paths.ReadLine())) {
			# A chat that is open is being written to, so writers are let in.
			try {
				$file = [System.IO.File]::Open($path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]'ReadWrite, Delete')
			} catch [System.IO.IOException], [System.UnauthorizedAccessException] {
				continue
			}
			$lines = New-Object System.IO.StreamReader $file, $utf8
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
