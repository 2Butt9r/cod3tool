$xml = 'C:\Users\User\.nuget\packages\apacheminasshd.net.wrapper\1.0.0.9\lib\net10.0\ApacheMinaSSHD.NET.Wrapper.xml'
Select-String -Path $xml -Pattern '<member name="T:' | ForEach-Object { $_.Line -replace '.*name="T:','' -replace '".*','' } | Sort-Object -Unique
