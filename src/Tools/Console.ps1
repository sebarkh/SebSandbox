# SebSandbox - działa w piaskownicy w trybie konsoli: przycisk myszy jak na hoście, konsola PowerShell w podłączonym folderze.
$in   = 'C:\Test\In'
$dir  = ([IO.File]::ReadAllText("$in\console.txt")).Trim()
$swap = ''
try { $swap = ([IO.File]::ReadAllText("$in\mouse.txt")).Trim() } catch {}
if ($swap -eq '1') {
    Add-Type -Namespace SebSbCon -Name Native -MemberDefinition '[DllImport("user32.dll")] public static extern bool SwapMouseButton(bool fSwap);'
    [void][SebSbCon.Native]::SwapMouseButton($true)
    Set-ItemProperty -Path 'HKCU:\Control Panel\Mouse' -Name SwapMouseButtons -Value '1'
}
$q = $dir.Replace("'", "''")
Start-Process powershell.exe -WorkingDirectory $dir -ArgumentList '-NoExit', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', "`$Host.UI.RawUI.WindowTitle = 'SebSandbox - $q'; Set-Location -LiteralPath '$q'"
