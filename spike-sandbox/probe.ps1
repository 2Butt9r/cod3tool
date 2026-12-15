$lib = 'C:\Users\User\.nuget\packages\apacheminasshd.net.wrapper\1.0.0.9\lib\net10.0'
$ikvm = 'C:\Users\User\.nuget\packages\ikvm\8.16.0\lib\net472\IKVM.Java.dll'
Get-ChildItem $lib -Filter *.dll | ForEach-Object { try { [System.Reflection.Assembly]::LoadFrom($_.FullName) } catch {} }
[void][System.Reflection.Assembly]::LoadFrom($ikvm)
function Params($m) { ($m.GetParameters() | ForEach-Object { $_.ParameterType.Name }) -join ',' }
function GetTypesSafe($asm) { try { $asm.GetTypes() } catch [System.Reflection.ReflectionTypeLoadException] { $_.Exception.Types | Where-Object { $_ -ne $null } } }
$asm = [System.Reflection.Assembly]::LoadFrom((Join-Path $lib 'org.apache.sshd.sftp.dll'))
foreach ($t in (GetTypesSafe $asm)) {
    if ($t.FullName -eq 'org.apache.sshd.sftp.server.SftpSubsystemFactory') {
        foreach ($f in $t.GetFields([System.Reflection.BindingFlags]'Public,Instance')) { Write-Output ("  F: " + $f.Name + " : " + $f.FieldType.FullName) }
        foreach ($p in $t.GetProperties()) { Write-Output ("  P: " + $p.Name + " : " + $p.PropertyType.FullName) }
        foreach ($m in $t.GetMethods([System.Reflection.BindingFlags]'Public,Instance')) { if ($m.DeclaringType -eq $t) { Write-Output ("  M: " + $m.Name + ' (' + (Params $m) + ')') } }
    }
    if ($t.FullName -match 'FileSystemFactoryFactory|AbstractVirtualFileSystemFactory|FileSystemFactory$') {
        Write-Output ("TYPE: " + $t.FullName)
        foreach ($m in $t.GetMethods([System.Reflection.BindingFlags]'Public,Static')) { if ($m.DeclaringType -eq $t) { Write-Output ("  STAT: " + $m.Name + ' (' + (Params $m) + ')') } }
    }
}
$asm2 = [System.Reflection.Assembly]::LoadFrom((Join-Path $lib 'org.apache.sshd.core.dll'))
foreach ($t in (GetTypesSafe $asm2)) {
    if ($t.FullName -eq 'org.apache.sshd.server.SshServer') {
        foreach ($m in $t.GetMethods([System.Reflection.BindingFlags]'Public,Instance')) { if ($m.DeclaringType -eq $t -and $m.Name -match 'setShellFactory|setSubsystemFactories|setFileSystemFactory|setKeyPairProvider|setPublickeyAuthenticator') { Write-Output ("  M: " + $m.Name + ' (' + (Params $m) + ')') } }
    }
}
