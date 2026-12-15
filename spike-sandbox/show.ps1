$xml = Get-Content 'C:\Users\User\.nuget\packages\apacheminasshd.net.wrapper\1.0.0.9\lib\net10.0\ApacheMinaSSHD.NET.Wrapper.xml'
$out = New-Object System.Collections.Generic.List[string]
for ($i=0; $i -lt $xml.Count; $i++) {
    if ($xml[$i] -match 'name="F:ApacheMinaSSHD\.NET\.Wrapper\.AMNetSshAuthenticationMethods\.') {
        $out.Add($xml[$i].Trim())
    }
    if ($xml[$i] -match 'name="F:ApacheMinaSSHD\.NET\.Wrapper\.AMNetSshAlgorithms\.HostKeyAlgorithms\.') {
        $out.Add($xml[$i].Trim())
    }
}
$out | Out-File -Encoding utf8 'C:\Users\User\Desktop\cod3tool\spike-sandbox\consts.txt'
Write-Output ("done " + $out.Count)
