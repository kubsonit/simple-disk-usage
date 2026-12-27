$ErrorActionPreference = 'Stop'
Set-Location $PSScriptRoot
$csc = "$env:WINDIR\Microsoft.NET\Framework64\v4.0.30319\csc.exe"
$common = '/nologo', '/target:winexe', '/platform:x64', '/optimize', '/codepage:65001', '/win32icon:app.ico', '/r:System.Windows.Forms.dll', '/r:System.Drawing.dll'

& $csc $common /win32manifest:app.manifest /r:Microsoft.CSharp.dll /r:System.Core.dll /r:System.Web.Extensions.dll /resource:logo.svg,logo /out:SimpleDiskUsage.exe Program.cs Scanner.cs Analysis.cs Smart.cs Cleaner.cs Treemap.cs Report.cs Updates.cs History.cs Advice.cs FreeSpace.cs Mover.cs Monitor.cs SelfTest.cs Version.cs
if ($LASTEXITCODE) { exit $LASTEXITCODE }

$env:__COMPAT_LAYER = 'RunAsInvoker' # no administrator prompt for the test
$test = Start-Process "$PSScriptRoot\SimpleDiskUsage.exe" --selftest -Wait -PassThru -RedirectStandardError "$env:TEMP\sdu-selftest.txt"
$env:__COMPAT_LAYER = $null
if ($test.ExitCode) { Get-Content "$env:TEMP\sdu-selftest.txt"; throw 'Self-test failed.' }

& $csc $common /r:Microsoft.CSharp.dll /win32manifest:setup.manifest /resource:SimpleDiskUsage.exe,app /out:SimpleDiskUsage-Setup.exe Setup.cs Version.cs
exit $LASTEXITCODE
