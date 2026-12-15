$xml = 'C:\Users\User\.nuget\packages\apacheminasshd.net.wrapper\1.0.0.9\lib\net10.0\ApacheMinaSSHD.NET.Wrapper.xml'
$lines = Get-Content $xml
$wanted = @('AMNetSshServer','AMNetSshServerConfig','AMNetAuthorizedKeysAuthenticator','AMNetSftpSubsystemFactory','AMNetSimpleGeneratorHostKeyProvider','AMNetVirtualFileSystemFactory','AMNetDelegateCommandHandler','AMNetCommandHandler')
$out = New-Object System.Collections.Generic.List[string]
$inBlock = $false
for ($i=0; $i -lt $lines.Count; $i++) {
    $l = $lines[$i]
    if ($l -match '<member name="([^"]+)"') {
        $name = $Matches[1]
        $inBlock = ($wanted | Where-Object { $name -like "*$_*" }) -ne $null
        if ($inBlock) { $out.Add('=== ' + $name); $out.Add($l) }
        continue
    }
    if ($inBlock) { $out.Add($l) }
    if ($l -match '</member>' -and $inBlock) { $inBlock = $false }
}
$out -join "`n" | Out-File -Encoding utf8 'C:\Users\User\Desktop\cod3tool\spike-sandbox\members.txt'
Write-Output ("lines: " + $out.Count)
