# UltraTerm Computer Use installer for Windows:  irm https://github.com/your-org/ultraterm-computer-use/releases/latest/download/install.ps1 | iex
# Downloads the release archive for this CPU, checks its SHA-256, installs it under
# %LOCALAPPDATA%\UltraTermComputerUse, and puts an ultraterm-computer-use.cmd shim on your user Path.
# No runtime or package manager is needed.
# Also runs under PowerShell 7 on Linux for testing, with UTCU_HOME / UTCU_BIN_DIR overrides.
# Environment: UTCU_HOME, UTCU_BIN_DIR, UTCU_VERSION (pin a version, e.g. 0.12.0), UTCU_RELEASE_BASE (test override).
# Everything runs inside one function and ends with a single call: under `irm | iex` nothing is left behind in the
# user's session, errors are thrown (never `exit`, which would close the user's shell), and the user's
# $ErrorActionPreference / $ProgressPreference are restored.
function Install-UltraTermComputerUse {
  $prevEap = $ErrorActionPreference
  $prevProgress = $ProgressPreference
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'   # the 5.1 progress bar makes downloads and Expand-Archive very slow
  if ($PSVersionTable.PSVersion.Major -lt 6) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  }

  function Get-RemoteFile {
    param([string]$Url, [string]$Destination)
    try {
      Invoke-WebRequest -Uri $Url -OutFile $Destination -UseBasicParsing
    } catch {
      throw "download failed: $Url ($($_.Exception.Message))"
    }
  }

  function Test-Checksum {
    param([string]$Path, [string]$Name, [hashtable]$Sums)
    if (-not $Sums.ContainsKey($Name)) { throw "no checksum for $Name in SHA256SUMS" }
    $got = (Get-FileHash -Path $Path -Algorithm SHA256).Hash.ToLower()
    if ($got -ne $Sums[$Name]) { throw "checksum mismatch for $Name; nothing was installed" }
  }

  # Run a native program with its output captured. Windows PowerShell 5.1 turns the first stderr line of a native
  # command into a terminating error under 'Stop', so the preference is relaxed here and the exit code is checked.
  function Invoke-Native {
    param([string]$File, [string[]]$Arguments)
    $prev = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
      $text = (& $File @Arguments 2>&1 | ForEach-Object { "$_" } | Out-String).Trim()
      $code = $LASTEXITCODE
    } catch {
      $text = "$($_.Exception.Message)"
      $code = 1
    } finally {
      $ErrorActionPreference = $prev
    }
    [pscustomobject]@{ Code = $code; Output = $text }
  }

  # How a shim names a file: relative to the shim (%~dp0) when the shim lives in <home>\bin and the file is under
  # <home>, so a non-ASCII profile path never has to be written into the shim; absolute otherwise.
  function Get-ShimRef {
    param([string]$Path, [string]$HomeDir, [string]$BinDir, [string]$Sep)
    $h = $HomeDir.TrimEnd('\', '/')
    if (($BinDir.TrimEnd('\', '/') -ieq ($h + $Sep + 'bin')) -and $Path.StartsWith($h + $Sep, [StringComparison]::OrdinalIgnoreCase)) {
      $rest = $Path.Substring($h.Length + 1).Replace('/', '\')
      return '%~dp0..\' + $rest
    }
    return $Path
  }

  # True when a raw (unexpanded) Path value already lists Entry, literally or after %VAR% expansion;
  # case-insensitive, ignoring a trailing backslash.
  function Test-PathHasEntry {
    param([string]$PathValue, [string]$Entry)
    $want = $Entry.TrimEnd('\')
    foreach ($p in ($PathValue -split ';')) {
      if (-not $p) { continue }
      if ($p.TrimEnd('\') -ieq $want) { return $true }
      if ([Environment]::ExpandEnvironmentVariables($p).TrimEnd('\') -ieq $want) { return $true }
    }
    return $false
  }

  function Get-CmdShimText {
    param([string]$CliRef)
    return "@echo off`r`nrem UTCU_SHIM`r`n`"$CliRef`" %*`r`nexit /b %ERRORLEVEL%`r`n"
  }

  # Refuse to touch a command this installer did not write (it carries the UTCU_SHIM marker, or the older UTCU_NPM_SHIM, when it did).
  function Assert-ShimOurs {
    param([string]$Shim)
    if (-not (Test-Path -LiteralPath $Shim)) { return }
    $existing = Get-Content -LiteralPath $Shim -Raw -ErrorAction SilentlyContinue
    if ($existing -and $existing -match 'UTCU_(NPM_)?SHIM') { return }
    if ($existing -and $existing -match 'ULTRATERM_COMPUTER_USE_MANAGED_SHIM') {
      throw "the signed macOS installer already manages $Shim; remove that shim first or set UTCU_BIN_DIR to another folder"
    }
    throw "refusing to replace existing command at $Shim (not written by this installer); remove it first or set UTCU_BIN_DIR to another folder"
  }

  $tmp = $null
  $stage = $null
  try {
    $repo = 'your-org/ultraterm-computer-use'
    # An unstamped source copy would download from an account anyone can register (the stamp never rewrites this pattern).
    if (-not $env:UTCU_RELEASE_BASE -and $repo -like 'your-org/*') {
      throw 'this install.ps1 is a source template, not a release asset; use the install.ps1 attached to a GitHub release'
    }
    $isWin = if ($PSVersionTable.PSEdition -eq 'Core') { $IsWindows } else { $true }
    if (-not $isWin -and $IsMacOS) {
      throw 'On macOS use install.sh (it points at the signed .pkg); nothing was installed.'
    }
    $sep = if ($isWin) { '\' } else { '/' }

    $homeDir = $env:UTCU_HOME
    if (-not $homeDir) {
      $homeDir = if ($isWin) { Join-Path $env:LOCALAPPDATA 'UltraTermComputerUse' } else { Join-Path $HOME '.ultraterm-computer-use' }
    }
    $binDir = $env:UTCU_BIN_DIR
    if (-not $binDir) {
      $binDir = if ($isWin) { Join-Path $homeDir 'bin' } else { Join-Path $HOME '.local/bin' }
    }
    # Absolute, normalised paths: later comparisons must not depend on how the override was spelled.
    $homeDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($homeDir).TrimEnd('\', '/')
    $binDir = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($binDir).TrimEnd('\', '/')
    $base = if ($env:UTCU_RELEASE_BASE) { $env:UTCU_RELEASE_BASE }
      elseif ($env:UTCU_VERSION) { "https://github.com/$repo/releases/download/v$($env:UTCU_VERSION.TrimStart('v'))" }
      else { "https://github.com/$repo/releases/latest/download" }

    if (-not (Get-Command tar -ErrorAction SilentlyContinue)) {
      throw 'needs tar (bundled with Windows 10 1803+ and most Linux systems); install it, then run this again'
    }

    $shim = if ($isWin) { Join-Path $binDir 'ultraterm-computer-use.cmd' } else { Join-Path $binDir 'ultraterm-computer-use' }
    Assert-ShimOurs -Shim $shim

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('utcu-install-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    Write-Host 'Downloading UltraTerm Computer Use release info...'
    $sumsPath = Join-Path $tmp 'SHA256SUMS'
    Get-RemoteFile -Url "$base/SHA256SUMS" -Destination $sumsPath
    $sums = @{}
    foreach ($line in Get-Content $sumsPath) {
      if ($line -match '^([0-9a-fA-F]{64}) [ *](.+)$') { $sums[$Matches[2]] = $Matches[1].ToLower() }
    }
    $machine = if ($isWin) { $env:PROCESSOR_ARCHITECTURE } else { (Invoke-Native -File 'uname' -Arguments @('-m')).Output }
    $arch = switch ($machine) {
      'AMD64' { 'amd64' }
      'x86_64' { 'amd64' }
      'ARM64' { 'arm64' }
      'aarch64' { 'arm64' }
      default { throw "unsupported CPU $machine" }
    }
    $platform = if ($isWin) { 'windows' } else { 'linux' }
    $ext = if ($isWin) { 'zip' } else { 'tar.gz' }
    $suffix = "-$platform-$arch.$ext"
    if ($env:UTCU_VERSION) {
      $archiveName = "ultraterm-computer-use-$($env:UTCU_VERSION.TrimStart('v'))$suffix"
    } else {
      $pattern = '^ultraterm-computer-use-[0-9]+\.[0-9]+\.[0-9]+' + [regex]::Escape($suffix) + '$'
      $candidates = @($sums.Keys | Where-Object { $_ -match $pattern })
      if ($candidates.Count -ne 1) { throw "SHA256SUMS lists $($candidates.Count) archives for $platform-$arch; set UTCU_VERSION to pick one" }
      $archiveName = $candidates[0]
    }
    $version = $archiveName.Substring('ultraterm-computer-use-'.Length)
    $version = $version.Substring(0, $version.Length - $suffix.Length)
    $archive = Join-Path $tmp $archiveName
    Get-RemoteFile -Url "$base/$archiveName" -Destination $archive
    Test-Checksum -Path $archive -Name $archiveName -Sums $sums

    Write-Host "Installing UltraTerm Computer Use $version..."
    $appDir = Join-Path $homeDir 'app'
    New-Item -ItemType Directory -Force -Path $appDir | Out-Null
    New-Item -ItemType Directory -Force -Path $binDir | Out-Null
    $stage = Join-Path $appDir ('.staging-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $stage | Out-Null
    if ($isWin) {
      Expand-Archive -Path $archive -DestinationPath $stage -Force
    } else {
      $r = Invoke-Native -File 'tar' -Arguments @('-xzf', $archive, '-C', $stage)
      if ($r.Code -ne 0) { throw "cannot unpack the download: $($r.Output)" }
    }
    $inner = Join-Path $stage "ultraterm-computer-use-$version-$platform-$arch"
    $exe = if ($isWin) { 'bin\ultraterm-computer-use.exe' } else { 'bin/ultraterm-computer-use' }
    $cli = Join-Path $inner $exe
    if (-not (Test-Path $cli)) { throw 'the download is not an UltraTerm Computer Use release; nothing was changed' }
    $r = Invoke-Native -File $cli -Arguments @('--version')
    if ($r.Code -ne 0 -or $r.Output -ne $version) { throw "the new copy reports '$($r.Output)', not $version; nothing was changed" }
    [IO.File]::WriteAllText((Join-Path $inner 'INSTALLED_AT'), [string][DateTimeOffset]::UtcNow.ToUnixTimeSeconds())

    # Each install gets its own folder, so re-running the same version never removes the live release.
    $previous = $null
    if (Test-Path -LiteralPath $shim) {
      $old = Get-Content -LiteralPath $shim -Raw
      $previous = Get-ChildItem -Path $appDir -Directory -Filter 'release-*' | Where-Object { $old.Contains($_.Name) } | Select-Object -First 1
    }
    $rel = Join-Path $appDir ("release-$version-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
    Move-Item -Path $inner -Destination $rel
    Remove-Item -Recurse -Force $stage
    $stage = $null
    $cli = Join-Path $rel $exe

    if ($isWin) {
      $cliRef = Get-ShimRef -Path $cli -HomeDir $homeDir -BinDir $binDir -Sep $sep
      $cmd = Get-CmdShimText -CliRef $cliRef
      # OEM code page, not ASCII: -Encoding Ascii turns a non-ASCII profile path into '?'.
      $oem = [Text.Encoding]::GetEncoding([Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage)
      if ($oem.GetString($oem.GetBytes($cmd)) -ne $cmd) {
        throw 'the install path has characters the console code page cannot hold; set UTCU_HOME and UTCU_BIN_DIR to plain ASCII folders'
      }
      [IO.File]::WriteAllText($shim, $cmd, $oem)
    } else {
      $sh = "#!/bin/sh`n# UTCU_SHIM`nexec `"$cli`" `"`$@`"`n"
      [IO.File]::WriteAllText($shim, $sh, (New-Object Text.UTF8Encoding($false)))
      $r = Invoke-Native -File 'chmod' -Arguments @('755', $shim)
      if ($r.Code -ne 0) { throw "cannot mark the shim executable at $shim" }
    }

    # Keep the release the shim points at and the one it replaced (rollback); nothing older.
    foreach ($d in Get-ChildItem -Path $appDir -Directory -Filter 'release-*') {
      if ($d.FullName -ne $rel -and (-not $previous -or $d.FullName -ne $previous.FullName)) { Remove-Item -Recurse -Force $d.FullName -ErrorAction SilentlyContinue }
    }
    Remove-Item -Recurse -Force (Join-Path $homeDir 'runtime') -ErrorAction SilentlyContinue

    if ($isWin) {
      # The raw user Path is read without expanding %VAR% entries and written back with its own registry type.
      $envKey = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey('Environment', $true)
      try {
        $kind = [Microsoft.Win32.RegistryValueKind]::ExpandString
        $userPath = ''
        if ($envKey.GetValueNames() -contains 'Path') {
          $kind = $envKey.GetValueKind('Path')
          $userPath = [string]$envKey.GetValue('Path', '', [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
        }
        if (-not (Test-PathHasEntry -PathValue $userPath -Entry $binDir)) {
          $newPath = if ($userPath) { $userPath.TrimEnd(';') + ';' + $binDir } else { $binDir }
          $envKey.SetValue('Path', $newPath, $kind)
          # Setting and clearing a user variable broadcasts the change so new terminals pick the Path up.
          [Environment]::SetEnvironmentVariable('UTCU_PATH_REFRESH', '1', 'User')
          [Environment]::SetEnvironmentVariable('UTCU_PATH_REFRESH', $null, 'User')
          Write-Host "Added $binDir to your user Path; open a new terminal to pick it up."
        }
      } finally { if ($envKey) { $envKey.Close() } }
    } elseif (($env:PATH -split [IO.Path]::PathSeparator) -notcontains $binDir) {
      Write-Host "Add $binDir to your PATH:  export PATH=`"$binDir`:`$PATH`""
    }
    $r = Invoke-Native -File $shim -Arguments @('--version')
    if ($r.Code -ne 0 -or $r.Output -ne $version) { throw "the installed command reports '$($r.Output)', not $version" }
    Write-Host "UltraTerm Computer Use $($r.Output) installed ($shim)."
    $r = Invoke-Native -File $shim -Arguments @('doctor')
    if ($r.Code -ne 0) { throw "the health check (doctor) failed: $($r.Output)" }
    Write-Host $r.Output
    Write-Host 'Next: ultraterm-computer-use list-apps'
  } finally {
    if ($stage -and (Test-Path $stage)) { Remove-Item -Recurse -Force $stage -ErrorAction SilentlyContinue }
    if ($tmp) { Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue }
    $ProgressPreference = $prevProgress
    $ErrorActionPreference = $prevEap
  }
}

Install-UltraTermComputerUse
