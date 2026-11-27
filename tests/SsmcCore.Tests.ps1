BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '..\lib\SsmcCore.psm1') -Force
}

Describe 'Common: New-SsmcException / Get-SsmcExitCode' {
    It '終了コード付きの例外から終了コードを取り出せる' {
        try { throw (New-SsmcException -Message 'x' -ExitCode 3) } catch { Get-SsmcExitCode -ErrorRecord $_ | Should -Be 3 }
    }
    It '終了コードのない例外は 1 とみなす' {
        try { throw 'plain error' } catch { Get-SsmcExitCode -ErrorRecord $_ | Should -Be 1 }
    }
}

Describe 'AwsCli: ConvertTo-SsmcArgumentString' {
    It 'スペースや引用符を含まない引数はそのまま連結する' {
        ConvertTo-SsmcArgumentString @('sts', 'get-caller-identity') | Should -Be 'sts get-caller-identity'
    }
    It 'スペースを含む引数は引用符で囲む' {
        ConvertTo-SsmcArgumentString @('a b', 'c') | Should -Be '"a b" c'
    }
    It '引用符はバックスラッシュでエスケープする' {
        ConvertTo-SsmcArgumentString @('say "hi"') | Should -Be '"say \"hi\""'
    }
    It '空文字は "" にする' {
        ConvertTo-SsmcArgumentString @('') | Should -Be '""'
    }
}

Describe 'AwsCli: Format-SsmcAwsCommandLine' {
    It '引数をそのまま並べる（MFA コードも伏せない）' {
        Format-SsmcAwsCommandLine @('sts', 'assume-role', '--token-code', '123456', '--output', 'json') |
            Should -Be 'aws sts assume-role --token-code 123456 --output json'
    }
}

Describe 'AwsCli: Get-SsmcAwsErrorKind' {
    It 'MFA コードの誤りを InvalidMfa と判定する' {
        Get-SsmcAwsErrorKind 'An error occurred (AccessDenied) when calling the AssumeRole operation: MultiFactorAuthentication failed with invalid MFA one time pass code.' |
            Should -Be 'InvalidMfa'
    }
    It 'プロファイルがない場合を LoginRequired と判定する' {
        Get-SsmcAwsErrorKind 'The config profile (my-login) could not be found' | Should -Be 'LoginRequired'
    }
    It 'トークン期限切れを LoginRequired と判定する' {
        Get-SsmcAwsErrorKind 'An error occurred (ExpiredToken) when calling the GetCallerIdentity operation: The security token included in the request is expired' |
            Should -Be 'LoginRequired'
    }
    It '権限不足を AccessDenied と判定する' {
        Get-SsmcAwsErrorKind 'An error occurred (AccessDenied) when calling the AssumeRole operation: User: arn:aws:iam::111111111111:user/taro is not authorized to perform: sts:TagSession' |
            Should -Be 'AccessDenied'
    }
    It 'EC2 の権限不足を AccessDenied と判定する' {
        Get-SsmcAwsErrorKind 'An error occurred (UnauthorizedOperation) when calling the DescribeInstances operation' |
            Should -Be 'AccessDenied'
    }
    It 'それ以外は Other' {
        Get-SsmcAwsErrorKind 'Could not connect to the endpoint URL' | Should -Be 'Other'
    }
}

Describe 'AwsCli: ConvertTo-SsmcDateTimeOffset' {
    It 'ISO 8601 文字列を変換する' {
        (ConvertTo-SsmcDateTimeOffset '2026-10-21T03:00:00+00:00').UtcDateTime |
            Should -Be ([datetime]::new(2026, 10, 21, 3, 0, 0, [DateTimeKind]::Utc))
    }
    It 'DateTime を変換する' {
        $value = [datetime]::new(2026, 10, 21, 3, 0, 0, [DateTimeKind]::Utc)
        (ConvertTo-SsmcDateTimeOffset $value).UtcDateTime | Should -Be $value
    }
}

Describe 'AwsCli: ConvertFrom-SsmcAwsJson' {
    It '空文字は $null を返す' {
        ConvertFrom-SsmcAwsJson '' | Should -BeNullOrEmpty
    }
    It 'JSON をオブジェクトに変換する' {
        (ConvertFrom-SsmcAwsJson '{"Account":"111111111111"}').Account | Should -Be '111111111111'
    }
}

Describe 'AwsCli: Invoke-Aws（実際の aws.exe を使用）' {
    It '標準出力と終了コードを回収する' {
        $result = Invoke-Aws -Arguments @('--version')
        $result.ExitCode | Should -Be 0
        $result.StdOut | Should -Match 'aws-cli/2\.'
    }
    It '標準エラーを日本語を壊さずに回収する' {
        $result = Invoke-Aws -Arguments @('sts', 'get-caller-identity', '--profile', 'ssmc存在しないプロファイル')
        $result.ExitCode | Should -Not -Be 0
        $result.StdErr | Should -Match 'ssmc存在しないプロファイル'
    }
}

Describe 'Prereq: Get-SsmcAwsCliVersion' {
    It 'aws --version の出力からバージョンを取り出す' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = 'aws-cli/2.33.12 Python/3.13.11 Windows/11 exe/AMD64'; StdErr = '' } }
        Get-SsmcAwsCliVersion | Should -Be ([version]'2.33.12')
    }
    It '実行に失敗したら $null' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 1; StdOut = ''; StdErr = 'error' } }
        Get-SsmcAwsCliVersion | Should -BeNullOrEmpty
    }
}

Describe 'Prereq: Test-SsmcPrerequisite' {
    BeforeAll {
        $sharedPath = Join-Path $TestDrive 'ssmc.shared.json'
        Set-Content -LiteralPath $sharedPath -Value '{}'
    }
    BeforeEach {
        Mock -ModuleName SsmcCore Get-SsmcAwsPath { 'C:\Program Files\Amazon\AWSCLIV2\aws.exe' }
        Mock -ModuleName SsmcCore Get-SsmcAwsCliVersion { [version]'2.33.12' }
        Mock -ModuleName SsmcCore Find-SsmcSessionManagerPlugin { 'C:\Program Files\Amazon\SessionManagerPlugin\bin\session-manager-plugin.exe' }
    }
    It 'すべてそろっていれば問題なし' {
        @(Test-SsmcPrerequisite -SharedConfigPath $sharedPath).Count | Should -Be 0
    }
    It 'AWS CLI がなければ案内を返す' {
        Mock -ModuleName SsmcCore Get-SsmcAwsPath { $null }
        (@(Test-SsmcPrerequisite -SharedConfigPath $sharedPath) -join "`n") | Should -Match 'AWS CLI v2 が見つかりません'
    }
    It 'AWS CLI が古ければ案内を返す' {
        Mock -ModuleName SsmcCore Get-SsmcAwsCliVersion { [version]'2.31.0' }
        (@(Test-SsmcPrerequisite -SharedConfigPath $sharedPath) -join "`n") | Should -Match '2\.32\.0 以上が必要'
    }
    It 'Session Manager Plugin がなければ案内を返す' {
        Mock -ModuleName SsmcCore Find-SsmcSessionManagerPlugin { $null }
        (@(Test-SsmcPrerequisite -SharedConfigPath $sharedPath) -join "`n") | Should -Match 'Session Manager Plugin が見つかりません'
    }
    It '共通設定ファイルがなければ案内を返す' {
        (@(Test-SsmcPrerequisite -SharedConfigPath (Join-Path $TestDrive 'none.json')) -join "`n") | Should -Match '共通設定ファイルが見つかりません'
    }
}

Describe 'Prereq: Add-SsmcPluginToPath' {
    BeforeEach { $script:originalPath = $env:PATH }
    AfterEach { $env:PATH = $script:originalPath }
    It 'Plugin のフォルダーが PATH になければ追加する' {
        Mock -ModuleName SsmcCore Find-SsmcSessionManagerPlugin { 'C:\ssmc-test-plugin\bin\session-manager-plugin.exe' }
        Add-SsmcPluginToPath
        ($env:PATH -split ';') | Should -Contain 'C:\ssmc-test-plugin\bin'
    }
    It 'すでに PATH にあれば重複して追加しない' {
        $env:PATH = "$env:PATH;C:\ssmc-test-plugin\bin"
        Mock -ModuleName SsmcCore Find-SsmcSessionManagerPlugin { 'C:\ssmc-test-plugin\bin\session-manager-plugin.exe' }
        Add-SsmcPluginToPath
        @($env:PATH -split ';' | Where-Object { $_ -eq 'C:\ssmc-test-plugin\bin' }).Count | Should -Be 1
    }
}

Describe 'Config: Merge-SsmcConfig' {
    BeforeAll {
        function New-TestShared {
            [ordered]@{
                version      = 1
                defaults     = [ordered]@{ region = 'ap-northeast-1'; credentialTtlMinutes = 60 }
                environments = [ordered]@{
                    dev  = [ordered]@{ displayName = '開発'; roleArn = 'arn:aws:iam::111111111111:role/Operator' }
                    prod = [ordered]@{ displayName = '本番'; roleArn = 'arn:aws:iam::333333333333:role/Operator'; region = 'us-east-1' }
                }
                presets      = [ordered]@{
                    'shared-web' = [ordered]@{ env = 'dev'; target = [ordered]@{ name = 'web01' } }
                }
            }
        }
    }
    It '環境ごとの region を省略すると defaults.region を使う' {
        $config = Merge-SsmcConfig -Shared (New-TestShared) -User ([ordered]@{})
        $config.Environments['dev'].Region | Should -Be 'ap-northeast-1'
        $config.Environments['prod'].Region | Should -Be 'us-east-1'
    }
    It '個人設定の credentialTtlMinutes が共通設定を上書きする' {
        $config = Merge-SsmcConfig -Shared (New-TestShared) -User ([ordered]@{ credentialTtlMinutes = 30 })
        $config.CredentialTtlMinutes | Should -Be 30
    }
    It '個人設定の environments は同じキーを上書きし、新しいキーを追加する' {
        $user = [ordered]@{ environments = [ordered]@{
            dev = [ordered]@{ displayName = '開発(個人)'; roleArn = 'arn:aws:iam::111111111111:role/Other' }
            sbx = [ordered]@{ displayName = '砂場'; roleArn = 'arn:aws:iam::444444444444:role/Operator' }
        } }
        $config = Merge-SsmcConfig -Shared (New-TestShared) -User $user
        $config.Environments['dev'].DisplayName | Should -Be '開発(個人)'
        $config.Environments.Keys | Should -Contain 'sbx'
    }
    It '個人設定の presets は同名の共通プリセットを上書きする' {
        $user = [ordered]@{ presets = [ordered]@{ 'shared-web' = [ordered]@{ env = 'prod'; target = [ordered]@{ instanceId = 'i-0123456789abcdef0' } } } }
        $config = Merge-SsmcConfig -Shared (New-TestShared) -User $user
        $config.Presets['shared-web'].EnvKey | Should -Be 'prod'
        $config.Presets['shared-web'].TargetInstanceId | Should -Be 'i-0123456789abcdef0'
        $config.Presets['shared-web'].Type | Should -Be 'shell'
    }
    It 'version が 1 でなければ終了コード 1 で失敗する' {
        $shared = New-TestShared; $shared['version'] = 2
        $err = { Merge-SsmcConfig -Shared $shared -User ([ordered]@{}) } | Should -Throw -ExpectedMessage '*version*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
    }
    It 'credentialTtlMinutes が 15 未満なら失敗する' {
        { Merge-SsmcConfig -Shared (New-TestShared) -User ([ordered]@{ credentialTtlMinutes = 14 }) } | Should -Throw -ExpectedMessage '*15 以上*'
    }
    It 'roleArn の形式が不正なら失敗する' {
        $shared = New-TestShared; $shared['environments']['dev']['roleArn'] = 'Operator'
        { Merge-SsmcConfig -Shared $shared -User ([ordered]@{}) } | Should -Throw -ExpectedMessage "*'dev'*roleArn*"
    }
    It 'プリセットの env が存在しなければ失敗する' {
        $user = [ordered]@{ presets = [ordered]@{ p = [ordered]@{ env = 'none'; target = [ordered]@{ name = 'web01' } } } }
        { Merge-SsmcConfig -Shared (New-TestShared) -User $user } | Should -Throw -ExpectedMessage "*'p'*env*"
    }
    It 'プリセットに target.name と target.instanceId の両方があれば失敗する' {
        $user = [ordered]@{ presets = [ordered]@{ p = [ordered]@{ env = 'dev'; target = [ordered]@{ name = 'web01'; instanceId = 'i-0123456789abcdef0' } } } }
        { Merge-SsmcConfig -Shared (New-TestShared) -User $user } | Should -Throw -ExpectedMessage '*どちらか一方*'
    }
    It 'portForward のプリセットに localPort がなければ失敗する' {
        $user = [ordered]@{ presets = [ordered]@{ p = [ordered]@{ env = 'dev'; target = [ordered]@{ name = 'web01' }; type = 'portForward'; remotePort = 5432 } } }
        { Merge-SsmcConfig -Shared (New-TestShared) -User $user } | Should -Throw -ExpectedMessage '*localPort*'
    }
    It 'portForward のプリセットを読み込める' {
        $user = [ordered]@{ presets = [ordered]@{ db = [ordered]@{ env = 'prod'; target = [ordered]@{ name = 'bastion01' }; type = 'portForward'; remoteHost = 'mydb'; remotePort = 5432; localPort = 15432 } } }
        $preset = (Merge-SsmcConfig -Shared (New-TestShared) -User $user).Presets['db']
        $preset.Type | Should -Be 'portForward'
        $preset.RemoteHost | Should -Be 'mydb'
        $preset.RemotePort | Should -Be 5432
        $preset.LocalPort | Should -Be 15432
    }
}

Describe 'Log: ConvertTo-SsmcLogSetting' {
    BeforeAll {
        function Get-ExitCodeOf {
            param([scriptblock]$Script)
            try { & $Script } catch { return $_.Exception.Data['SsmcExitCode'] }
            return $null
        }
    }
    AfterEach {
        Remove-Item Env:\SSMC_TEST_DIR -ErrorAction SilentlyContinue
    }
    It '何も指定しなければ既定値になる' {
        $setting = ConvertTo-SsmcLogSetting
        $setting.Enabled | Should -BeFalse
        $setting.Directory | Should -Be (Join-Path $env:USERPROFILE 'Documents\ssmc-logs')
        $setting.FileNamePattern | Should -Be '{date}_{time}_{env}_{name}.log'
    }
    It '空の log オブジェクトでも既定値になる' {
        $setting = ConvertTo-SsmcLogSetting -DefaultsLog ([ordered]@{}) -UserLog ([ordered]@{})
        $setting.Enabled | Should -BeFalse
        $setting.FileNamePattern | Should -Be '{date}_{time}_{env}_{name}.log'
    }
    It '項目ごとに 個人設定 → 共通設定 → 既定値 の順で決める' {
        $shared = [ordered]@{ enabled = $true; directory = 'D:\shared'; fileNamePattern = '{id}.log' }
        $user = [ordered]@{ directory = 'E:\mine' }
        $setting = ConvertTo-SsmcLogSetting -DefaultsLog $shared -UserLog $user
        $setting.Enabled | Should -BeTrue
        $setting.Directory | Should -Be 'E:\mine'
        $setting.FileNamePattern | Should -Be '{id}.log'
    }
    It '個人設定の enabled=false が共通設定の true を上書きする' {
        $setting = ConvertTo-SsmcLogSetting -DefaultsLog ([ordered]@{ enabled = $true }) -UserLog ([ordered]@{ enabled = $false })
        $setting.Enabled | Should -BeFalse
    }
    It 'directory の環境変数を展開する' {
        $env:SSMC_TEST_DIR = 'C:\base'
        $setting = ConvertTo-SsmcLogSetting -UserLog ([ordered]@{ directory = '%SSMC_TEST_DIR%\logs' })
        $setting.Directory | Should -Be 'C:\base\logs'
    }
    It 'UNC パスとスラッシュ区切りのドライブパスを受け付ける' {
        (ConvertTo-SsmcLogSetting -UserLog ([ordered]@{ directory = '\\server\share\logs' })).Directory | Should -Be '\\server\share\logs'
        (ConvertTo-SsmcLogSetting -UserLog ([ordered]@{ directory = 'C:/logs' })).Directory | Should -Be 'C:/logs'
    }
    It '<name> は終了コード 1 で失敗する' -ForEach @(
        @{ name = 'enabled が文字列 "true"'; log = [ordered]@{ enabled = 'true' } }
        @{ name = 'enabled が数値 1'; log = [ordered]@{ enabled = 1 } }
        @{ name = 'directory が空文字'; log = [ordered]@{ directory = '' } }
        @{ name = 'directory が数値'; log = [ordered]@{ directory = 123 } }
        @{ name = 'directory が相対パス logs'; log = [ordered]@{ directory = 'logs' } }
        @{ name = 'directory が相対パス .\logs'; log = [ordered]@{ directory = '.\logs' } }
        @{ name = '未定義の環境変数を含む directory'; log = [ordered]@{ directory = '%SSMC_TEST_UNDEFINED_VAR%\logs' } }
        @{ name = 'fileNamePattern が空文字'; log = [ordered]@{ fileNamePattern = '' } }
        @{ name = 'fileNamePattern が数値'; log = [ordered]@{ fileNamePattern = 5 } }
        @{ name = 'fileNamePattern に未知の変数'; log = [ordered]@{ fileNamePattern = '{foo}.log' } }
    ) {
        Get-ExitCodeOf { ConvertTo-SsmcLogSetting -UserLog $log } | Should -Be 1
        Get-ExitCodeOf { ConvertTo-SsmcLogSetting -DefaultsLog $log } | Should -Be 1
    }
}

Describe 'Log: Assert-SsmcLogPattern' {
    BeforeAll {
        function Get-ExitCodeOf {
            param([scriptblock]$Script)
            try { & $Script } catch { return $_.Exception.Data['SsmcExitCode'] }
            return $null
        }
    }
    It '使える変数を含むパターンは通る' {
        { Assert-SsmcLogPattern -Pattern '{date}-{id}.txt' } | Should -Not -Throw
        { Assert-SsmcLogPattern -Pattern '{date}_{time}_{env}_{name}.log' } | Should -Not -Throw
    }
    It '<pattern> は終了コード 1 で失敗する' -ForEach @(
        @{ pattern = '{foo}' }
        @{ pattern = '{Date}.log' }
        @{ pattern = 'a\b.log' }
        @{ pattern = 'a/b.log' }
        @{ pattern = '' }
        @{ pattern = '{env}:x.log' }
        @{ pattern = 'a*b.log' }
        @{ pattern = 'a?b.log' }
        @{ pattern = 'a|b.log' }
        @{ pattern = 'a<b>.log' }
        @{ pattern = 'a"b.log' }
    ) {
        Get-ExitCodeOf { Assert-SsmcLogPattern -Pattern $pattern } | Should -Be 1
    }
    It 'ファイル名に使えない文字を含むパターンは、その文字を示して失敗する' {
        $err = { Assert-SsmcLogPattern -Pattern '{env}:a*b.log' } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
        $err.Exception.Message.Contains(':') | Should -BeTrue
        $err.Exception.Message.Contains('*') | Should -BeTrue
    }
    It '日本語や空白を含むパターンは通る' {
        { Assert-SsmcLogPattern -Pattern '日本語 {name}.log' } | Should -Not -Throw
    }
}

Describe 'Log: Resolve-SsmcLogOption' {
    BeforeAll {
        function Get-ExitCodeOf {
            param([scriptblock]$Script)
            try { & $Script } catch { return $_.Exception.Data['SsmcExitCode'] }
            return $null
        }
        function New-TestLogSetting {
            param([bool]$Enabled = $false)
            [pscustomobject]@{ Enabled = $Enabled; Directory = 'D:\logs'; FileNamePattern = '{id}.log' }
        }
    }
    It '引数なしは設定のとおり' {
        $option = Resolve-SsmcLogOption -Setting (New-TestLogSetting -Enabled $true)
        $option.Enabled | Should -BeTrue
        $option.Directory | Should -Be 'D:\logs'
        $option.FileNamePattern | Should -Be '{id}.log'
        $option.Explicit | Should -BeFalse
        (Resolve-SsmcLogOption -Setting (New-TestLogSetting)).Enabled | Should -BeFalse
    }
    It '-Log で有効になり、明示指定として扱う' {
        $option = Resolve-SsmcLogOption -Setting (New-TestLogSetting) -Log
        $option.Enabled | Should -BeTrue
        $option.Explicit | Should -BeTrue
        $option.Directory | Should -Be 'D:\logs'
    }
    It '-LogDir で有効になり、出力先が置き換わる' {
        $option = Resolve-SsmcLogOption -Setting (New-TestLogSetting) -LogDir 'C:\x'
        $option.Enabled | Should -BeTrue
        $option.Directory | Should -Be 'C:\x'
        $option.Explicit | Should -BeTrue
    }
    It '-LogDir の環境変数を展開する' {
        $env:SSMC_TEST_DIR = 'C:\base'
        try {
            (Resolve-SsmcLogOption -Setting (New-TestLogSetting) -LogDir '%SSMC_TEST_DIR%\l').Directory | Should -Be 'C:\base\l'
        } finally {
            Remove-Item Env:\SSMC_TEST_DIR -ErrorAction SilentlyContinue
        }
    }
    It '-NoLog で設定が有効でも無効になる' {
        $option = Resolve-SsmcLogOption -Setting (New-TestLogSetting -Enabled $true) -NoLog
        $option.Enabled | Should -BeFalse
        $option.Explicit | Should -BeFalse
    }
    It '-NoLog と -Log／-LogDir の同時指定は終了コード 1' {
        Get-ExitCodeOf { Resolve-SsmcLogOption -Setting (New-TestLogSetting) -Log -NoLog } | Should -Be 1
        Get-ExitCodeOf { Resolve-SsmcLogOption -Setting (New-TestLogSetting) -LogDir 'C:\x' -NoLog } | Should -Be 1
    }
    It '-LogDir が相対パスなら終了コード 1' {
        Get-ExitCodeOf { Resolve-SsmcLogOption -Setting (New-TestLogSetting) -LogDir 'logs' } | Should -Be 1
    }
}

Describe 'Log: Get-SsmcLogFileName' {
    BeforeAll {
        $script:Time = [datetime]::new(2026, 11, 27, 9, 5, 7)
    }
    It '5 種類の変数を展開する' {
        $name = Get-SsmcLogFileName -Pattern '{date}_{time}_{env}_{name}_{id}.log' -Time $script:Time -EnvKey 'prod' -Name 'web01' -InstanceId 'i-0abc'
        $name | Should -Be '20261127_090507_prod_web01_i-0abc.log'
    }
    It '拡張子は書いたとおりで、自動では付けない' {
        Get-SsmcLogFileName -Pattern '{env}' -Time $script:Time -EnvKey 'prod' | Should -Be 'prod'
        Get-SsmcLogFileName -Pattern '{env}.txt' -Time $script:Time -EnvKey 'prod' | Should -Be 'prod.txt'
    }
    It '同じ変数が複数回あっても展開する' {
        Get-SsmcLogFileName -Pattern '{env}-{env}.log' -Time $script:Time -EnvKey 'dev' | Should -Be 'dev-dev.log'
    }
    It '値に含まれるファイル名に使えない文字を _ に置き換える' {
        Get-SsmcLogFileName -Pattern '{name}.log' -Time $script:Time -Name 'a/b:c' | Should -Be 'a_b_c.log'
        Get-SsmcLogFileName -Pattern '{name}.log' -Time $script:Time -Name 'a\b*c?d"e<f>g|h' | Should -Be 'a_b_c_d_e_f_g_h.log'
        Get-SsmcLogFileName -Pattern '{name}.log' -Time $script:Time -Name ("a`tb`r`nc" + [char]0 + 'd') | Should -Be 'a_b__c_d.log'
    }
    It 'パターン自体の文字は置き換えない' {
        Get-SsmcLogFileName -Pattern '{env}-x y.log' -Time $script:Time -EnvKey 'p' | Should -Be 'p-x y.log'
    }
    It '日本語と空白はそのまま残す' {
        Get-SsmcLogFileName -Pattern '{name}.log' -Time $script:Time -Name '本番 web01' | Should -Be '本番 web01.log'
    }
    It '空の値は空のまま展開する' {
        Get-SsmcLogFileName -Pattern '{env}_{name}.log' -Time $script:Time -EnvKey 'prod' -Name '' | Should -Be 'prod_.log'
    }
    It 'カルチャに依存しない (日時の区切りやカレンダー)' {
        $original = [System.Threading.Thread]::CurrentThread.CurrentCulture
        try {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = [System.Globalization.CultureInfo]::GetCultureInfo('th-TH')
            Get-SsmcLogFileName -Pattern '{date}_{time}' -Time $script:Time | Should -Be '20261127_090507'
        } finally {
            [System.Threading.Thread]::CurrentThread.CurrentCulture = $original
        }
    }
}

Describe 'Log: New-SsmcLogFile' {
    BeforeAll {
        function Get-ExitCodeOf {
            param([scriptblock]$Script)
            try { & $Script } catch { return $_.Exception.Data['SsmcExitCode'] }
            return $null
        }
        function Get-ErrorMessageOf {
            param([scriptblock]$Script)
            try { & $Script } catch { return $_.Exception.Message }
            return $null
        }
    }
    BeforeEach {
        $script:Opened = @()
        $script:Dir = Join-Path $TestDrive ('log-' + [guid]::NewGuid().ToString('N'))
    }
    AfterEach {
        foreach ($file in $script:Opened) { $file.Stream.Dispose() }
    }
    It '新規に作成して書き込める' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        $file = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $file
        $file.Path | Should -Be (Join-Path $script:Dir 'x.log')
        $bytes = [System.Text.Encoding]::ASCII.GetBytes('hello')
        $file.Stream.Write($bytes, 0, $bytes.Length)
        $file.Stream.Flush()
        # 開いている間も別のプロセスから読める (FileShare.Read)
        $reader = [System.IO.File]::Open($file.Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::ReadWrite)
        try { $reader.Length | Should -Be 5 } finally { $reader.Dispose() }
    }
    It '出力先のフォルダがなければ作る' {
        $nested = Join-Path $script:Dir 'a\b'
        $file = New-SsmcLogFile -Directory $nested -FileName 'x.log'
        $script:Opened += $file
        Test-Path -LiteralPath (Join-Path $nested 'x.log') | Should -BeTrue
    }
    It 'スラッシュ区切りの出力先は正規化したパスを返す' {
        $slashed = $script:Dir.Replace('\', '/')
        $file = New-SsmcLogFile -Directory $slashed -FileName 'x.log'
        $script:Opened += $file
        $file.Path | Should -Be (Join-Path $script:Dir 'x.log')
    }
    It '同名があれば拡張子の前に _2、_3 を付ける' {
        $first = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $first
        $second = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $second
        $third = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $third
        Split-Path -Leaf $first.Path | Should -Be 'x.log'
        Split-Path -Leaf $second.Path | Should -Be 'x_2.log'
        Split-Path -Leaf $third.Path | Should -Be 'x_3.log'
    }
    It '拡張子がないファイル名にも連番を付けられる' {
        $first = New-SsmcLogFile -Directory $script:Dir -FileName 'x'
        $script:Opened += $first
        $second = New-SsmcLogFile -Directory $script:Dir -FileName 'x'
        $script:Opened += $second
        Split-Path -Leaf $second.Path | Should -Be 'x_2'
    }
    It '既存のファイルの内容は変わらない' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        $existing = Join-Path $script:Dir 'x.log'
        $original = [byte[]](0, 1, 2, 250, 251, 65, 66)
        [System.IO.File]::WriteAllBytes($existing, $original)
        $file = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $file
        $file.Stream.WriteByte(90)
        $file.Stream.Flush()
        Split-Path -Leaf $file.Path | Should -Be 'x_2.log'
        $after = [System.IO.File]::ReadAllBytes($existing)
        ($after -join ',') | Should -Be ($original -join ',')
    }
    It '連番が上限 (1000) を超えたら終了コード 3 で、出力先を含むメッセージにする' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $script:Dir 'x.log'), [byte[]]@())
        foreach ($n in 2..1000) {
            [System.IO.File]::WriteAllBytes((Join-Path $script:Dir "x_$n.log"), [byte[]]@())
        }
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'x.log' } | Should -Be 3
        Get-ErrorMessageOf { New-SsmcLogFile -Directory $script:Dir -FileName 'x.log' } | Should -BeLike "*$($script:Dir)*"
        (Get-ChildItem -LiteralPath $script:Dir).Count | Should -Be 1000
    }
    It '連番が 1000 番ならまだ作れる' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        [System.IO.File]::WriteAllBytes((Join-Path $script:Dir 'x.log'), [byte[]]@())
        foreach ($n in 2..999) {
            [System.IO.File]::WriteAllBytes((Join-Path $script:Dir "x_$n.log"), [byte[]]@())
        }
        $file = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $file
        Split-Path -Leaf $file.Path | Should -Be 'x_1000.log'
    }
    It '出力先と同名のファイルがあってフォルダを作れなければ終了コード 3 で、出力先を含むメッセージにする' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        $blocker = Join-Path $script:Dir 'blocker'
        [System.IO.File]::WriteAllBytes($blocker, [byte[]]@())
        Get-ExitCodeOf { New-SsmcLogFile -Directory $blocker -FileName 'x.log' } | Should -Be 3
        Get-ErrorMessageOf { New-SsmcLogFile -Directory $blocker -FileName 'x.log' } | Should -BeLike "*$blocker*"
        # 親がファイルのパスも同様
        $child = Join-Path $blocker 'sub'
        Get-ExitCodeOf { New-SsmcLogFile -Directory $child -FileName 'x.log' } | Should -Be 3
    }
    It '予約名 (CON) のファイル名は終了コード 3 で、出力先を含むメッセージにする' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'CON' } | Should -Be 3
        Get-ErrorMessageOf { New-SsmcLogFile -Directory $script:Dir -FileName 'CON' } | Should -BeLike "*$($script:Dir)*"
    }
    It '使えない文字を含むファイル名は終了コード 3' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'a*b.log' } | Should -Be 3
    }
    It 'コロンを含むファイル名は終了コード 3 で、何も作らない (代替データストリームにしない)' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'p:x.log' } | Should -Be 3
        Get-ErrorMessageOf { New-SsmcLogFile -Directory $script:Dir -FileName 'p:x.log' } | Should -BeLike "*$($script:Dir)*"
        @(Get-ChildItem -LiteralPath $script:Dir -Force).Count | Should -Be 0
        @(Get-Item -LiteralPath $script:Dir -Stream * -ErrorAction SilentlyContinue | Where-Object { $_.Stream -ne ':$DATA' }).Count | Should -Be 0
    }
    It '使えない文字を含むファイル名では出力先のフォルダも作らない' {
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'p:x.log' } | Should -Be 3
        Test-Path -LiteralPath $script:Dir | Should -BeFalse
    }
    It 'パス区切りを含むファイル名は終了コード 3' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'a\b.log' } | Should -Be 3
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'a/b.log' } | Should -Be 3
        @(Get-ChildItem -LiteralPath $script:Dir -Force).Count | Should -Be 0
    }
    It '予約名で始まるだけの名前は作れる (CONSOLE.log)' {
        $file = New-SsmcLogFile -Directory $script:Dir -FileName 'CONSOLE.log'
        $script:Opened += $file
        Split-Path -Leaf $file.Path | Should -Be 'CONSOLE.log'
    }
    It '予約名は大文字小文字・拡張子にかかわらず終了コード 3 (con.LOG / COM1 / NUL.txt)' {
        New-Item -ItemType Directory -Path $script:Dir | Out-Null
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'con.LOG' } | Should -Be 3
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'COM1' } | Should -Be 3
        Get-ExitCodeOf { New-SsmcLogFile -Directory $script:Dir -FileName 'NUL.txt' } | Should -Be 3
    }
    It '開いている間は同じ名前を作れず、別名になる (排他的に開く)' {
        $first = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $first
        $second = New-SsmcLogFile -Directory $script:Dir -FileName 'x.log'
        $script:Opened += $second
        $second.Path | Should -Not -Be $first.Path
        # 書き込み用に開いているファイルは、別の書き込みでは開けない
        { [System.IO.File]::Open($first.Path, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::Read) } | Should -Throw
    }
}

Describe 'Config: Merge-SsmcConfig の log' {
    BeforeAll {
        function New-LogTestShared {
            [ordered]@{
                version      = 1
                defaults     = [ordered]@{ region = 'ap-northeast-1'; credentialTtlMinutes = 60 }
                environments = [ordered]@{
                    dev = [ordered]@{ displayName = '開発'; roleArn = 'arn:aws:iam::111111111111:role/Operator' }
                }
            }
        }
    }
    It 'log の設定がなければ既定値になる' {
        $log = (Merge-SsmcConfig -Shared (New-LogTestShared) -User ([ordered]@{})).Log
        $log.Enabled | Should -BeFalse
        $log.FileNamePattern | Should -Be '{date}_{time}_{env}_{name}.log'
    }
    It '共通設定 defaults.log と個人設定 log を項目ごとに合成する' {
        $shared = New-LogTestShared
        $shared['defaults']['log'] = [ordered]@{ enabled = $true; directory = 'D:\shared' }
        $user = [ordered]@{ log = [ordered]@{ directory = 'E:\mine' } }
        $log = (Merge-SsmcConfig -Shared $shared -User $user).Log
        $log.Enabled | Should -BeTrue
        $log.Directory | Should -Be 'E:\mine'
    }
    It 'log が連想配列でなければ終了コード 1 で失敗する' {
        $shared = New-LogTestShared
        $shared['defaults']['log'] = 'on'
        $err = { Merge-SsmcConfig -Shared $shared -User ([ordered]@{}) } | Should -Throw -ExpectedMessage '*log*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
        $err = { Merge-SsmcConfig -Shared (New-LogTestShared) -User ([ordered]@{ log = 1 }) } | Should -Throw -ExpectedMessage '*log*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
    }
    It 'log の項目が不正なら終了コード 1 で失敗する' {
        $user = [ordered]@{ log = [ordered]@{ enabled = 'yes' } }
        $err = { Merge-SsmcConfig -Shared (New-LogTestShared) -User $user } | Should -Throw -ExpectedMessage '*enabled*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
    }
}

Describe 'Config: Get-SsmcSharedConfigPath' {
    It 'テスト用の共通設定がなければ ssmc.shared.json を返す' {
        $dir = Join-Path $TestDrive 'normal'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'ssmc.shared.json') -Value '{}'
        Get-SsmcSharedConfigPath -Directory $dir | Should -Be (Join-Path $dir 'ssmc.shared.json')
    }
    It 'ssmc.shared.test.json があればそちらを返す' {
        $dir = Join-Path $TestDrive 'withtest'
        New-Item -ItemType Directory -Path $dir | Out-Null
        Set-Content -LiteralPath (Join-Path $dir 'ssmc.shared.json') -Value '{}'
        Set-Content -LiteralPath (Join-Path $dir 'ssmc.shared.test.json') -Value '{}'
        Get-SsmcSharedConfigPath -Directory $dir | Should -Be (Join-Path $dir 'ssmc.shared.test.json')
    }
}

Describe 'Config: Get-SsmcConfig' {
    BeforeAll {
        $sharedPath = Join-Path $TestDrive 'ssmc.shared.json'
        $sharedJson = @'
{
  "version": 1,
  "defaults": { "region": "ap-northeast-1", "credentialTtlMinutes": 60 },
  "environments": { "dev": { "displayName": "開発", "roleArn": "arn:aws:iam::111111111111:role/Operator" } },
  "presets": {}
}
'@
        [System.IO.File]::WriteAllText($sharedPath, $sharedJson, [System.Text.UTF8Encoding]::new($false))
    }
    It '個人設定ファイルがなくても読み込める' {
        $config = Get-SsmcConfig -SharedConfigPath $sharedPath -UserConfigPath (Join-Path $TestDrive 'none\ssmc.user.json')
        $config.Environments['dev'].DisplayName | Should -Be '開発'
    }
    It 'JSON が壊れていれば終了コード 1 で失敗する' {
        $broken = Join-Path $TestDrive 'broken.json'
        Set-Content -LiteralPath $broken -Value '{ "version": '
        $err = { Get-SsmcConfig -SharedConfigPath $broken -UserConfigPath (Join-Path $TestDrive 'none.json') } | Should -Throw -ExpectedMessage '*broken.json*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
    }
    It '個人設定の値で上書きする' {
        $userPath = Join-Path $TestDrive 'user\ssmc.user.json'
        New-Item -ItemType Directory -Path (Split-Path -Parent $userPath) -Force | Out-Null
        Set-Content -LiteralPath $userPath -Value '{ "credentialTtlMinutes": 30 }'
        (Get-SsmcConfig -SharedConfigPath $sharedPath -UserConfigPath $userPath).CredentialTtlMinutes | Should -Be 30
    }
}

Describe 'Config: Resolve-SsmcRequest' {
    BeforeAll {
        $shared = [ordered]@{
            version      = 1
            defaults     = [ordered]@{ region = 'ap-northeast-1'; credentialTtlMinutes = 60 }
            environments = [ordered]@{
                dev  = [ordered]@{ displayName = '開発'; roleArn = 'arn:aws:iam::111111111111:role/Operator' }
                prod = [ordered]@{ displayName = '本番'; roleArn = 'arn:aws:iam::333333333333:role/Operator' }
            }
        }
        $user = [ordered]@{ presets = [ordered]@{ 'prod-web01' = [ordered]@{ env = 'prod'; target = [ordered]@{ name = 'web01' } } } }
        $config = Merge-SsmcConfig -Shared $shared -User $user
    }
    It '引数なしなら空のリクエストを返す' {
        $request = Resolve-SsmcRequest -Config $config
        $request.EnvKey | Should -BeNullOrEmpty
        $request.Type | Should -Be 'shell'
    }
    It 'プリセットを解決する' {
        $request = Resolve-SsmcRequest -Config $config -Preset 'prod-web01'
        $request.EnvKey | Should -Be 'prod'
        $request.TargetName | Should -Be 'web01'
    }
    It 'プリセットを解決しても元のプリセットは変更されない' {
        $null = Resolve-SsmcRequest -Config $config -Preset 'prod-web01' -Target 'web02'
        $config.Presets['prod-web01'].TargetName | Should -Be 'web01'
    }
    It '存在しないプリセットは終了コード 1 で失敗する' {
        $err = { Resolve-SsmcRequest -Config $config -Preset 'none' } | Should -Throw -ExpectedMessage "*'none'*" -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
    }
    It '存在しない環境は失敗する' {
        { Resolve-SsmcRequest -Config $config -Environment 'none' } | Should -Throw -ExpectedMessage "*環境 'none'*"
    }
    It 'インスタンス ID 形式の -Target は TargetInstanceId になる' {
        $request = Resolve-SsmcRequest -Config $config -Environment 'dev' -Target 'i-0123456789abcdef0'
        $request.TargetInstanceId | Should -Be 'i-0123456789abcdef0'
        $request.TargetName | Should -BeNullOrEmpty
    }
    It 'それ以外の -Target は TargetName になる' {
        (Resolve-SsmcRequest -Config $config -Environment 'dev' -Target 'web01').TargetName | Should -Be 'web01'
    }
    It '-Target はプリセットの接続先を上書きする' {
        $request = Resolve-SsmcRequest -Config $config -Preset 'prod-web01' -Target 'i-0123456789abcdef0'
        $request.TargetInstanceId | Should -Be 'i-0123456789abcdef0'
        $request.TargetName | Should -BeNullOrEmpty
    }
    It '-LocalPort と -RemotePort でポートフォワードになる' {
        $request = Resolve-SsmcRequest -Config $config -Environment 'prod' -LocalPort 15432 -RemotePort 5432 -RemoteHost 'mydb'
        $request.Type | Should -Be 'portForward'
        $request.LocalPort | Should -Be 15432
        $request.RemotePort | Should -Be 5432
        $request.RemoteHost | Should -Be 'mydb'
    }
    It '-LocalPort だけでは失敗する' {
        { Resolve-SsmcRequest -Config $config -Environment 'prod' -LocalPort 15432 } | Should -Throw -ExpectedMessage '*-LocalPort と -RemotePort*'
    }
    It '-RemoteHost だけでは失敗する' {
        { Resolve-SsmcRequest -Config $config -Environment 'prod' -RemoteHost 'mydb' } | Should -Throw -ExpectedMessage '*-RemoteHost*'
    }
}

Describe 'CredCache' {
    BeforeAll {
        $roleArn = 'arn:aws:iam::111111111111:role/Operator'
        function New-TestCredential {
            param([DateTimeOffset]$Expiration, [string]$RoleArn = 'arn:aws:iam::111111111111:role/Operator')
            [pscustomobject]@{
                AccessKeyId     = 'ASIAEXAMPLE'
                SecretAccessKey = 'secret'
                SessionToken    = 'token'
                Expiration      = $Expiration
                RoleArn         = $RoleArn
                UserName        = 'taro'
            }
        }
    }
    BeforeEach {
        $cacheDirectory = Join-Path $TestDrive ([guid]::NewGuid().ToString())
    }
    It '同じロール ARN からは同じパス、違う ARN からは違うパスを作る' {
        $a = Get-SsmcCachePath -RoleArn $roleArn -CacheDirectory $cacheDirectory
        $b = Get-SsmcCachePath -RoleArn $roleArn -CacheDirectory $cacheDirectory
        $c = Get-SsmcCachePath -RoleArn 'arn:aws:iam::333333333333:role/Operator' -CacheDirectory $cacheDirectory
        $a | Should -Be $b
        $a | Should -Not -Be $c
        (Split-Path -Leaf $a) | Should -Match '^[0-9a-f]{16}\.dat$'
    }
    It '保存した認証情報を読み出せる' {
        $now = [DateTimeOffset]::UtcNow
        Save-SsmcCredential -Credential (New-TestCredential -Expiration $now.AddMinutes(60)) -CacheDirectory $cacheDirectory
        $loaded = Read-SsmcCredential -RoleArn $roleArn -CacheDirectory $cacheDirectory -Now $now
        $loaded.SessionToken | Should -Be 'token'
        $loaded.UserName | Should -Be 'taro'
        [int]($loaded.Expiration - $now).TotalMinutes | Should -Be 60
    }
    It 'キャッシュファイルに平文の秘密情報が含まれない' {
        Save-SsmcCredential -Credential (New-TestCredential -Expiration ([DateTimeOffset]::UtcNow.AddMinutes(60))) -CacheDirectory $cacheDirectory
        $text = [System.IO.File]::ReadAllText((Get-SsmcCachePath -RoleArn $roleArn -CacheDirectory $cacheDirectory))
        $text | Should -Not -Match 'secret'
        $text | Should -Not -Match 'ASIAEXAMPLE'
    }
    It '残り 5 分未満なら $null を返し、ファイルを削除する' {
        $now = [DateTimeOffset]::UtcNow
        Save-SsmcCredential -Credential (New-TestCredential -Expiration $now.AddMinutes(4)) -CacheDirectory $cacheDirectory
        Read-SsmcCredential -RoleArn $roleArn -CacheDirectory $cacheDirectory -Now $now | Should -BeNullOrEmpty
        Test-Path -LiteralPath (Get-SsmcCachePath -RoleArn $roleArn -CacheDirectory $cacheDirectory) | Should -BeFalse
    }
    It '壊れたファイルは $null を返し、削除する' {
        New-Item -ItemType Directory -Path $cacheDirectory -Force | Out-Null
        $path = Get-SsmcCachePath -RoleArn $roleArn -CacheDirectory $cacheDirectory
        Set-Content -LiteralPath $path -Value 'broken'
        Read-SsmcCredential -RoleArn $roleArn -CacheDirectory $cacheDirectory | Should -BeNullOrEmpty
        Test-Path -LiteralPath $path | Should -BeFalse
    }
    It 'ファイルがなければ $null を返す' {
        Read-SsmcCredential -RoleArn $roleArn -CacheDirectory $cacheDirectory | Should -BeNullOrEmpty
    }
    It 'RoleArn が一致しなければ使えないと判定する' {
        $now = [DateTimeOffset]::UtcNow
        $credential = New-TestCredential -Expiration $now.AddMinutes(60) -RoleArn 'arn:aws:iam::333333333333:role/Operator'
        Test-SsmcCredentialUsable -Credential $credential -RoleArn $roleArn -Now $now | Should -BeFalse
    }
    It 'Clear-SsmcCredentialCache はキャッシュファイルをすべて削除する' {
        Save-SsmcCredential -Credential (New-TestCredential -Expiration ([DateTimeOffset]::UtcNow.AddMinutes(60))) -CacheDirectory $cacheDirectory
        Clear-SsmcCredentialCache -CacheDirectory $cacheDirectory
        @(Get-ChildItem -LiteralPath $cacheDirectory -Filter '*.dat').Count | Should -Be 0
    }
    It 'キャッシュフォルダーがなくても Clear-SsmcCredentialCache は失敗しない' {
        { Clear-SsmcCredentialCache -CacheDirectory $cacheDirectory } | Should -Not -Throw
    }
}

Describe 'Auth: Get-SsmcMfaSerial / Get-SsmcCallerIdentity' {
    It 'MFA シリアルをアカウント ID とユーザー名から組み立てる' {
        Get-SsmcMfaSerial -Account '111111111111' -UserName 'taro' | Should -Be 'arn:aws:iam::111111111111:mfa/taro'
    }
    It 'get-caller-identity の結果からユーザー名を取り出す' {
        Mock -ModuleName SsmcCore Invoke-Aws {
            [pscustomobject]@{ ExitCode = 0; StdOut = '{"UserId":"AIDA","Account":"111111111111","Arn":"arn:aws:iam::111111111111:user/taro"}'; StdErr = '' }
        }
        $identity = Get-SsmcCallerIdentity -LoginProfile 'my-login' -Region 'ap-northeast-1'
        $identity.Account | Should -Be '111111111111'
        $identity.UserName | Should -Be 'taro'
        Should -Invoke -ModuleName SsmcCore Invoke-Aws -Times 1 -ParameterFilter { ($Arguments -join ' ') -eq 'sts get-caller-identity --profile my-login --region ap-northeast-1 --output json' }
    }
    It '失敗したら $null を返す' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 255; StdOut = ''; StdErr = 'The config profile (my-login) could not be found' } }
        Get-SsmcCallerIdentity -LoginProfile 'my-login' -Region 'ap-northeast-1' | Should -BeNullOrEmpty
    }
}

Describe 'Auth: Connect-SsmcLoginProfile' {
    BeforeEach {
        Mock -ModuleName SsmcCore Write-Host { }
        Mock -ModuleName SsmcCore Invoke-AwsInteractive { 0 }
    }
    It 'ログイン済みなら aws login を実行しない' {
        Mock -ModuleName SsmcCore Get-SsmcCallerIdentity { [pscustomobject]@{ Account = '111111111111'; Arn = 'arn'; UserName = 'taro' } }
        (Connect-SsmcLoginProfile -LoginProfile 'my-login' -Region 'ap-northeast-1').UserName | Should -Be 'taro'
        Should -Invoke -ModuleName SsmcCore Invoke-AwsInteractive -Times 0
    }
    It '未ログインなら aws login を実行して再確認する' {
        $identities = [System.Collections.Queue]::new()
        $identities.Enqueue($null)
        $identities.Enqueue([pscustomobject]@{ Account = '111111111111'; Arn = 'arn'; UserName = 'taro' })
        Mock -ModuleName SsmcCore Get-SsmcCallerIdentity { $identities.Dequeue() }
        (Connect-SsmcLoginProfile -LoginProfile 'my-login' -Region 'ap-northeast-1').UserName | Should -Be 'taro'
        Should -Invoke -ModuleName SsmcCore Invoke-AwsInteractive -Times 1 -ParameterFilter { ($Arguments -join ' ') -eq 'login --profile my-login --region ap-northeast-1' }
    }
    It 'aws login 後も確認できなければ終了コード 2 で失敗する' {
        Mock -ModuleName SsmcCore Get-SsmcCallerIdentity { $null }
        $err = { Connect-SsmcLoginProfile -LoginProfile 'my-login' -Region 'ap-northeast-1' } | Should -Throw -ExpectedMessage '*ログインに失敗*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 2
    }
}

Describe 'Auth: Get-SsmcRoleCredential' {
    BeforeAll {
        $roleArn = 'arn:aws:iam::333333333333:role/Operator'
        $successJson = '{"Credentials":{"AccessKeyId":"ASIAEXAMPLE","SecretAccessKey":"secret","SessionToken":"token","Expiration":"2026-10-21T04:00:00+00:00"},"AssumedRoleUser":{}}'
    }
    BeforeEach {
        Mock -ModuleName SsmcCore Write-Host { }
        Mock -ModuleName SsmcCore Read-SsmcCredential { $null }
        Mock -ModuleName SsmcCore Save-SsmcCredential { }
        Mock -ModuleName SsmcCore Connect-SsmcLoginProfile { [pscustomobject]@{ Account = '111111111111'; Arn = 'arn:aws:iam::111111111111:user/taro'; UserName = 'taro' } }
        Mock -ModuleName SsmcCore Read-SsmcMfaCode { '123456' }
    }
    It '有効なキャッシュがあれば AssumeRole しない' {
        Mock -ModuleName SsmcCore Read-SsmcCredential { [pscustomobject]@{ SessionToken = 'cached'; Expiration = [DateTimeOffset]::UtcNow.AddMinutes(30) } }
        Mock -ModuleName SsmcCore Invoke-Aws { throw 'should not be called' }
        (Get-SsmcRoleCredential -Region 'ap-northeast-1' -RoleArn $roleArn -TtlMinutes 60 -CacheDirectory $TestDrive).SessionToken | Should -Be 'cached'
        Should -Invoke -ModuleName SsmcCore Connect-SsmcLoginProfile -Times 0
    }
    It '-NoCache ならキャッシュを読まない' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = $successJson; StdErr = '' } }
        $null = Get-SsmcRoleCredential -Region 'ap-northeast-1' -RoleArn $roleArn -TtlMinutes 60 -CacheDirectory $TestDrive -NoCache
        Should -Invoke -ModuleName SsmcCore Read-SsmcCredential -Times 0
    }
    It 'セッションタグ・MFA・有効時間を指定して AssumeRole し、結果を保存する' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = $successJson; StdErr = '' } }
        $credential = Get-SsmcRoleCredential -Region 'ap-northeast-1' -RoleArn $roleArn -TtlMinutes 30 -CacheDirectory $TestDrive
        $credential.AccessKeyId | Should -Be 'ASIAEXAMPLE'
        $credential.RoleArn | Should -Be $roleArn
        $credential.UserName | Should -Be 'taro'
        $credential.Expiration | Should -BeOfType [DateTimeOffset]
        Should -Invoke -ModuleName SsmcCore Invoke-Aws -Times 1 -ParameterFilter {
            $line = $Arguments -join ' '
            $line -like 'sts assume-role --profile ssmc --region ap-northeast-1 --role-arn arn:aws:iam::333333333333:role/Operator*' -and
            $line -like '*--role-session-name taro *' -and
            $line -like '*--serial-number arn:aws:iam::111111111111:mfa/taro --token-code 123456*' -and
            $line -like '*--duration-seconds 1800*' -and
            $line -like '*--tags Key=SSMSessionRunAs,Value=taro*'
        }
        Should -Invoke -ModuleName SsmcCore Save-SsmcCredential -Times 1
        Should -Invoke -ModuleName SsmcCore Connect-SsmcLoginProfile -Times 1 -ParameterFilter { $LoginProfile -eq 'ssmc' -and $Region -eq 'ap-northeast-1' }
    }
    It 'MFA コードを誤ったら再入力させる' {
        $codes = [System.Collections.Queue]::new(@('111111', '222222', '333333'))
        Mock -ModuleName SsmcCore Read-SsmcMfaCode { $codes.Dequeue() }
        Mock -ModuleName SsmcCore Invoke-SsmcAssumeRole { [pscustomobject]@{ ExitCode = 254; StdOut = ''; StdErr = 'MultiFactorAuthentication failed with invalid MFA one time pass code.' } }
        Mock -ModuleName SsmcCore Invoke-SsmcAssumeRole { [pscustomobject]@{ ExitCode = 0; StdOut = $successJson; StdErr = '' } } -ParameterFilter { $MfaCode -eq '333333' }
        (Get-SsmcRoleCredential -Region 'ap-northeast-1' -RoleArn $roleArn -TtlMinutes 60 -CacheDirectory $TestDrive).AccessKeyId | Should -Be 'ASIAEXAMPLE'
        Should -Invoke -ModuleName SsmcCore Read-SsmcMfaCode -Times 3 -Exactly
    }
    It 'MFA コードを 3 回誤ったら終了コード 2 で失敗する' {
        Mock -ModuleName SsmcCore Invoke-SsmcAssumeRole { [pscustomobject]@{ ExitCode = 254; StdOut = ''; StdErr = 'MultiFactorAuthentication failed with invalid MFA one time pass code.' } }
        $err = { Get-SsmcRoleCredential -Region 'ap-northeast-1' -RoleArn $roleArn -TtlMinutes 60 -CacheDirectory $TestDrive } | Should -Throw -ExpectedMessage '*3 回*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 2
        Should -Invoke -ModuleName SsmcCore Read-SsmcMfaCode -Times 3 -Exactly
    }
    It '権限不足はすぐに終了コード 2 で失敗する' {
        Mock -ModuleName SsmcCore Invoke-SsmcAssumeRole { [pscustomobject]@{ ExitCode = 254; StdOut = ''; StdErr = 'An error occurred (AccessDenied) when calling the AssumeRole operation: User is not authorized to perform: sts:TagSession' } }
        $err = { Get-SsmcRoleCredential -Region 'ap-northeast-1' -RoleArn $roleArn -TtlMinutes 60 -CacheDirectory $TestDrive } | Should -Throw -ExpectedMessage '*sts:TagSession*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 2
        Should -Invoke -ModuleName SsmcCore Read-SsmcMfaCode -Times 1 -Exactly
    }
    It '有効時間がロールの上限を超えたら設定の見直しを案内する' {
        Mock -ModuleName SsmcCore Invoke-SsmcAssumeRole { [pscustomobject]@{ ExitCode = 254; StdOut = ''; StdErr = 'An error occurred (ValidationError) when calling the AssumeRole operation: The requested DurationSeconds exceeds the MaxSessionDuration set for this role.' } }
        { Get-SsmcRoleCredential -Region 'ap-northeast-1' -RoleArn $roleArn -TtlMinutes 120 -CacheDirectory $TestDrive } | Should -Throw -ExpectedMessage '*credentialTtlMinutes*'
    }
}

Describe 'Auth: Invoke-SsmcWithCredential' {
    BeforeAll {
        $names = @('AWS_ACCESS_KEY_ID', 'AWS_SECRET_ACCESS_KEY', 'AWS_SESSION_TOKEN', 'AWS_REGION', 'AWS_PROFILE', 'AWS_DEFAULT_PROFILE')
        $credential = [pscustomobject]@{ AccessKeyId = 'ASIAEXAMPLE'; SecretAccessKey = 'secret'; SessionToken = 'token' }
    }
    BeforeEach {
        $script:savedEnvironment = @{}
        foreach ($name in $names) { $script:savedEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process') }
        # [Environment]::SetEnvironmentVariable に $null を渡すと PowerShell 7 では空文字の変数が残るため、Remove-Item で消す
        foreach ($name in $names) { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
        $env:AWS_PROFILE = 'original-profile'
    }
    AfterEach {
        foreach ($name in $names) {
            if ($null -eq $script:savedEnvironment[$name]) { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
            else { Set-Item -LiteralPath "Env:$name" -Value $script:savedEnvironment[$name] }
        }
    }
    It '実行中は認証情報を環境変数に設定し、AWS_PROFILE を外す' {
        $inside = Invoke-SsmcWithCredential -Credential $credential -Region 'ap-northeast-1' -ScriptBlock {
            [pscustomobject]@{
                Key = $env:AWS_ACCESS_KEY_ID; Token = $env:AWS_SESSION_TOKEN; Region = $env:AWS_REGION
                HasProfile = (Test-Path Env:AWS_PROFILE); HasDefaultProfile = (Test-Path Env:AWS_DEFAULT_PROFILE)
            }
        }
        $inside.Key | Should -Be 'ASIAEXAMPLE'
        $inside.Token | Should -Be 'token'
        $inside.Region | Should -Be 'ap-northeast-1'
        # 空文字で残っていても aws CLI は「プロファイル '' が見つからない」で失敗するため、変数自体がないこと
        $inside.HasProfile | Should -BeFalse
        $inside.HasDefaultProfile | Should -BeFalse
    }
    It '終了後は元の値に戻し、元々なかった変数は残さない' {
        Invoke-SsmcWithCredential -Credential $credential -Region 'ap-northeast-1' -ScriptBlock { }
        Test-Path Env:AWS_ACCESS_KEY_ID | Should -BeFalse
        Test-Path Env:AWS_REGION | Should -BeFalse
        Test-Path Env:AWS_DEFAULT_PROFILE | Should -BeFalse
        $env:AWS_PROFILE | Should -Be 'original-profile'
    }
    It '例外が起きても元の値に戻す' {
        { Invoke-SsmcWithCredential -Credential $credential -Region 'ap-northeast-1' -ScriptBlock { throw 'boom' } } | Should -Throw
        Test-Path Env:AWS_SECRET_ACCESS_KEY | Should -BeFalse
        $env:AWS_PROFILE | Should -Be 'original-profile'
    }
}

Describe 'Inventory: Merge-SsmcInstanceStatus' {
    BeforeAll {
        $instances = @(
            [pscustomobject]@{ Name = 'web01'; InstanceId = 'i-0000000000000000b'; PrivateIp = '10.0.1.20'; PingStatus = $null }
            [pscustomobject]@{ Name = $null; InstanceId = 'i-0000000000000000c'; PrivateIp = '10.0.1.30'; PingStatus = $null }
            [pscustomobject]@{ Name = 'app01'; InstanceId = 'i-0000000000000000a'; PrivateIp = '10.0.1.10'; PingStatus = $null }
        )
    }
    It 'Name の昇順に並べ、Name のないものは末尾に置く' {
        $result = @(Merge-SsmcInstanceStatus -Instances $instances -StatusMap @{})
        ($result | ForEach-Object { $_.InstanceId }) -join ',' | Should -Be 'i-0000000000000000a,i-0000000000000000b,i-0000000000000000c'
    }
    It 'SSM の状態を付け、含まれないものは未登録にする' {
        $result = @(Merge-SsmcInstanceStatus -Instances $instances -StatusMap @{ 'i-0000000000000000a' = 'Online'; 'i-0000000000000000b' = 'ConnectionLost' })
        $result[0].PingStatus | Should -Be 'Online'
        $result[1].PingStatus | Should -Be 'ConnectionLost'
        $result[2].PingStatus | Should -Be '未登録'
    }
    It 'StatusMap が $null なら状態は $null のまま' {
        $result = @(Merge-SsmcInstanceStatus -Instances $instances -StatusMap $null)
        $result[0].PingStatus | Should -BeNullOrEmpty
    }
    It '0 件なら何も返さない' {
        @(Merge-SsmcInstanceStatus -Instances @() -StatusMap @{}).Count | Should -Be 0
    }
}

Describe 'Inventory: Get-SsmcInstance' {
    BeforeAll {
        $ec2Json = @'
{"Reservations":[
  {"Instances":[{"InstanceId":"i-0000000000000000b","PrivateIpAddress":"10.0.1.20","Tags":[{"Key":"Name","Value":"web01"},{"Key":"Env","Value":"prod"}]}]},
  {"Instances":[{"InstanceId":"i-0000000000000000c","PrivateIpAddress":"10.0.1.30"}]}
]}
'@
        $ssmJson = '{"InstanceInformationList":[{"InstanceId":"i-0000000000000000b","PingStatus":"Online"}]}'
    }
    It 'EC2 と SSM の情報を結合する' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = $ec2Json; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ec2' }
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = $ssmJson; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ssm' }
        $result = @(Get-SsmcInstance -Region 'ap-northeast-1')
        $result.Count | Should -Be 2
        $result[0].Name | Should -Be 'web01'
        $result[0].PingStatus | Should -Be 'Online'
        $result[1].Name | Should -BeNullOrEmpty
        $result[1].PingStatus | Should -Be '未登録'
        Should -Invoke -ModuleName SsmcCore Invoke-Aws -ParameterFilter { ($Arguments -join ' ') -eq 'ec2 describe-instances --region ap-northeast-1 --filters Name=instance-state-name,Values=running --output json' }
    }
    It '1 件だけでも配列として扱える' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = '{"Reservations":[{"Instances":[{"InstanceId":"i-0000000000000000b","PrivateIpAddress":"10.0.1.20"}]}]}'; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ec2' }
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = $ssmJson; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ssm' }
        @(Get-SsmcInstance -Region 'ap-northeast-1').Count | Should -Be 1
    }
    It '稼働中のインスタンスがなければ何も返さない' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = '{"Reservations":[]}'; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ec2' }
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = '{"InstanceInformationList":[]}'; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ssm' }
        @(Get-SsmcInstance -Region 'ap-northeast-1').Count | Should -Be 0
    }
    It 'SSM の権限がなければ状態なしで続行する' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = $ec2Json; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ec2' }
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 254; StdOut = ''; StdErr = 'An error occurred (AccessDeniedException) when calling the DescribeInstanceInformation operation' } } -ParameterFilter { $Arguments[0] -eq 'ssm' }
        $result = @(Get-SsmcInstance -Region 'ap-northeast-1')
        $result.Count | Should -Be 2
        $result[0].PingStatus | Should -BeNullOrEmpty
    }
    It 'SSM がそれ以外の理由で失敗したら終了コード 3 で失敗する' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 0; StdOut = $ec2Json; StdErr = '' } } -ParameterFilter { $Arguments[0] -eq 'ec2' }
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 255; StdOut = ''; StdErr = 'Could not connect to the endpoint URL' } } -ParameterFilter { $Arguments[0] -eq 'ssm' }
        $err = { Get-SsmcInstance -Region 'ap-northeast-1' } | Should -Throw -ExpectedMessage '*SSM*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 3
    }
    It 'EC2 の取得に失敗したら終了コード 3 で失敗する' {
        Mock -ModuleName SsmcCore Invoke-Aws { [pscustomobject]@{ ExitCode = 254; StdOut = ''; StdErr = 'An error occurred (UnauthorizedOperation)' } } -ParameterFilter { $Arguments[0] -eq 'ec2' }
        $err = { Get-SsmcInstance -Region 'ap-northeast-1' } | Should -Throw -ExpectedMessage '*EC2*UnauthorizedOperation*' -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 3
    }
}

Describe 'Inventory: Select-SsmcInstanceByTarget / ConvertTo-SsmcInstanceMenuItem' {
    BeforeAll {
        $instances = @(
            [pscustomobject]@{ Name = 'web01'; InstanceId = 'i-0000000000000000a'; PrivateIp = '10.0.1.10'; PingStatus = 'Online' }
            [pscustomobject]@{ Name = 'web01'; InstanceId = 'i-0000000000000000b'; PrivateIp = '10.0.1.11'; PingStatus = 'ConnectionLost' }
            [pscustomobject]@{ Name = $null; InstanceId = 'i-0000000000000000c'; PrivateIp = '10.0.1.12'; PingStatus = $null }
        )
    }
    It 'Name で絞り込む（大文字小文字を区別しない）' {
        @(Select-SsmcInstanceByTarget -Instances $instances -TargetName 'WEB01').Count | Should -Be 2
    }
    It 'インスタンス ID で絞り込む' {
        @(Select-SsmcInstanceByTarget -Instances $instances -TargetInstanceId 'i-0000000000000000c').Count | Should -Be 1
    }
    It '指定がなければすべて返す' {
        @(Select-SsmcInstanceByTarget -Instances $instances).Count | Should -Be 3
    }
    It 'メニュー項目に変換する' {
        $items = @(ConvertTo-SsmcInstanceMenuItem -Instances $instances)
        $items[0].Label | Should -Match 'web01\s+i-0000000000000000a\s+10\.0\.1\.10\s+Online'
        $items[0].Dim | Should -BeFalse
        $items[1].Dim | Should -BeTrue
        $items[2].Label | Should -Match '<Nameタグなし>'
        $items[2].Label | Should -Not -Match 'Online|ConnectionLost'
        $items[2].Dim | Should -BeFalse
        $items[0].SearchText | Should -Match '10\.0\.1\.10'
        $items[0].Value.InstanceId | Should -Be 'i-0000000000000000a'
    }
}

Describe 'Session: Get-SsmcSessionArgument' {
    BeforeAll {
        function New-TestRequest {
            param([string]$Type = 'shell', $RemoteHost = $null, $RemotePort = $null, $LocalPort = $null)
            [pscustomobject]@{ EnvKey = 'prod'; TargetName = $null; TargetInstanceId = $null; Type = $Type; RemoteHost = $RemoteHost; RemotePort = $RemotePort; LocalPort = $LocalPort }
        }
    }
    It 'シェル接続の引数を作る' {
        (Get-SsmcSessionArgument -InstanceId 'i-0000000000000000a' -Region 'ap-northeast-1' -Request (New-TestRequest)) -join ' ' |
            Should -Be 'ssm start-session --target i-0000000000000000a --region ap-northeast-1'
    }
    It 'インスタンス自身へのポートフォワードの引数を作る' {
        (Get-SsmcSessionArgument -InstanceId 'i-0000000000000000a' -Region 'ap-northeast-1' -Request (New-TestRequest -Type 'portForward' -RemotePort 3389 -LocalPort 13389)) -join ' ' |
            Should -Be 'ssm start-session --target i-0000000000000000a --region ap-northeast-1 --document-name AWS-StartPortForwardingSession --parameters portNumber=3389,localPortNumber=13389'
    }
    It '別ホストへのポートフォワードの引数を作る' {
        (Get-SsmcSessionArgument -InstanceId 'i-0000000000000000a' -Region 'ap-northeast-1' -Request (New-TestRequest -Type 'portForward' -RemoteHost 'mydb' -RemotePort 5432 -LocalPort 15432)) -join ' ' |
            Should -Be 'ssm start-session --target i-0000000000000000a --region ap-northeast-1 --document-name AWS-StartPortForwardingSessionToRemoteHost --parameters host=mydb,portNumber=5432,localPortNumber=15432'
    }
}

Describe 'Session: Test-SsmcLocalPortAvailable' {
    It '使用中のポートは false、解放後は true' {
        $listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $listener.Start()
        $port = $listener.LocalEndpoint.Port
        try {
            Test-SsmcLocalPortAvailable -Port $port | Should -BeFalse
        } finally {
            $listener.Stop()
        }
        Test-SsmcLocalPortAvailable -Port $port | Should -BeTrue
    }
}

Describe 'Session: Start-SsmcSession' {
    BeforeAll {
        $instance = [pscustomobject]@{ Name = 'web01'; InstanceId = 'i-0000000000000000a'; PrivateIp = '10.0.1.10'; PingStatus = 'Online' }
        $request = [pscustomobject]@{ EnvKey = 'prod'; TargetName = $null; TargetInstanceId = $null; Type = 'shell'; RemoteHost = $null; RemotePort = $null; LocalPort = $null }
    }
    BeforeEach { Mock -ModuleName SsmcCore Write-Host { } }
    It 'start-session を対話モードで実行する' {
        Mock -ModuleName SsmcCore Invoke-AwsInteractive { 0 }
        { Start-SsmcSession -Instance $instance -Region 'ap-northeast-1' -Request $request } | Should -Not -Throw
        Should -Invoke -ModuleName SsmcCore Invoke-AwsInteractive -Times 1 -ParameterFilter { $Arguments[1] -eq 'start-session' }
    }
    It '失敗したら終了コード 3 で失敗する' {
        Mock -ModuleName SsmcCore Invoke-AwsInteractive { 255 }
        $err = { Start-SsmcSession -Instance $instance -Region 'ap-northeast-1' -Request $request } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 3
    }
}

Describe 'Session: Start-SsmcSession（ログ記録）' {
    BeforeAll {
        $script:instance = [pscustomobject]@{ Name = 'web01'; InstanceId = 'i-0000000000000000a'; PrivateIp = '10.0.1.10'; PingStatus = 'Online' }
        $script:shellRequest = [pscustomobject]@{ EnvKey = 'prod'; TargetName = $null; TargetInstanceId = $null; Type = 'shell'; RemoteHost = $null; RemotePort = $null; LocalPort = $null }
        $script:forwardRequest = [pscustomobject]@{ EnvKey = 'prod'; TargetName = $null; TargetInstanceId = $null; Type = 'portForward'; RemoteHost = $null; RemotePort = 5432; LocalPort = 15432 }
        $script:utf8 = New-Object System.Text.UTF8Encoding($false)
        function New-TestLogOption {
            param([string]$Directory)
            [pscustomobject]@{ Enabled = $true; Directory = $Directory; FileNamePattern = '{date}_{time}_{env}_{name}.log'; Explicit = $true }
        }
    }
    BeforeEach {
        Mock -ModuleName SsmcCore Write-Host { }
        Mock -ModuleName SsmcCore Get-SsmcAwsPath { 'C:\aws\aws.exe' }
        Mock -ModuleName SsmcCore Invoke-AwsInteractive { 0 }
        Mock -ModuleName SsmcCore Invoke-SsmcRecordedSession { [pscustomobject]@{ ExitCode = 0; LogWriteFailed = $false } }
        $script:logDir = Join-Path $TestDrive ('logs-' + [guid]::NewGuid().ToString('N'))
        $script:log = New-TestLogOption -Directory $script:logDir
    }
    It '-Log なしなら、今までどおり Invoke-AwsInteractive を使い、記録用の処理は呼ばない' {
        Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest
        Should -Invoke -ModuleName SsmcCore Invoke-AwsInteractive -Times 1 -Exactly
        Should -Invoke -ModuleName SsmcCore Invoke-SsmcRecordedSession -Times 0 -Exactly
        Test-Path -LiteralPath $script:logDir | Should -BeFalse
    }
    It '-Log ありのシェル接続は、記録用の処理にセッションの引数を渡し、Invoke-AwsInteractive は呼ばない' {
        Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log
        Should -Invoke -ModuleName SsmcCore Invoke-AwsInteractive -Times 0 -Exactly
        Should -Invoke -ModuleName SsmcCore Invoke-SsmcRecordedSession -Times 1 -Exactly -ParameterFilter {
            $Arguments[1] -eq 'start-session' -and $Arguments[3] -eq 'i-0000000000000000a' -and $LogStream -is [System.IO.FileStream]
        }
    }
    It 'ログファイルは BOM なし UTF-8 / CRLF で、見出しと末尾の行が書かれる' {
        Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log
        $files = @(Get-ChildItem -LiteralPath $script:logDir)
        $files.Count | Should -Be 1
        $files[0].Name | Should -Match '^\d{8}_\d{6}_prod_web01\.log$'
        $bytes = [System.IO.File]::ReadAllBytes($files[0].FullName)
        $bytes.Length | Should -BeGreaterThan 3
        ($bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) | Should -BeFalse
        $text = $script:utf8.GetString($bytes)
        # CRLF だけで、単独の LF はない
        ($text -replace "`r`n", '') | Should -Not -Match "`n"
        $lines = $text -split "`r`n"
        $lines[0] | Should -BeExactly '# ssmc セッションログ'
        $lines[1] | Should -Match '^# 開始: \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}  環境: prod  サーバー: web01 \(i-0000000000000000a\)$'
        $lines[2] | Should -Match '^# 終了: \d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$'
        $lines[3] | Should -BeExactly ''
        $lines.Count | Should -Be 4
    }
    It '接続メッセージとあとに、ログのパスを表示する' {
        Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log
        $script:savedPath = (Get-ChildItem -LiteralPath $script:logDir)[0].FullName
        Should -Invoke -ModuleName SsmcCore Write-Host -ParameterFilter { $Object -eq "   ログ: $($script:savedPath)" }
        Should -Invoke -ModuleName SsmcCore Write-Host -ParameterFilter { $Object -eq "ログを保存しました: $($script:savedPath)" }
    }
    It 'Name が $null のインスタンスは、ファイル名と見出しにインスタンス ID を使う' {
        $noName = [pscustomobject]@{ Name = $null; InstanceId = 'i-0000000000000000b'; PrivateIp = '10.0.1.11'; PingStatus = 'Online' }
        Start-SsmcSession -Instance $noName -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log
        $file = @(Get-ChildItem -LiteralPath $script:logDir)[0]
        $file.Name | Should -Match '^\d{8}_\d{6}_prod_i-0000000000000000b\.log$'
        $script:utf8.GetString([System.IO.File]::ReadAllBytes($file.FullName)) | Should -Match 'サーバー: i-0000000000000000b \(i-0000000000000000b\)'
    }
    It 'Name が空文字のインスタンスも、インスタンス ID を使う' {
        $empty = [pscustomobject]@{ Name = ''; InstanceId = 'i-0000000000000000c'; PrivateIp = '10.0.1.12'; PingStatus = 'Online' }
        Start-SsmcSession -Instance $empty -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log
        @(Get-ChildItem -LiteralPath $script:logDir)[0].Name | Should -Match '_prod_i-0000000000000000c\.log$'
    }
    It 'ポートフォワードでは -Log を無視し、ファイルも作らない' {
        Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:forwardRequest -Log $script:log
        Should -Invoke -ModuleName SsmcCore Invoke-SsmcRecordedSession -Times 0 -Exactly
        Should -Invoke -ModuleName SsmcCore Invoke-AwsInteractive -Times 1 -Exactly
        Test-Path -LiteralPath $script:logDir | Should -BeFalse
    }
    It '同名のファイルがあれば連番のファイルを作り、既存のファイルは変えない' {
        # 開始時刻はこの呼び出しの中で決まるため、取り得る名前を先に置いておく
        New-Item -ItemType Directory -Path $script:logDir | Out-Null
        $existing = @{}
        $now = Get-Date
        foreach ($offset in 0..2) {
            $name = Get-SsmcLogFileName -Pattern $script:log.FileNamePattern -Time $now.AddSeconds($offset) -EnvKey 'prod' -Name 'web01' -InstanceId 'i-0000000000000000a'
            $path = Join-Path $script:logDir $name
            [System.IO.File]::WriteAllBytes($path, [byte[]](1, 2, 3))
            $existing[$path] = $true
        }
        Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log
        $files = @(Get-ChildItem -LiteralPath $script:logDir)
        $files.Count | Should -Be 4
        $created = @($files | Where-Object { -not $existing.ContainsKey($_.FullName) })
        $created.Count | Should -Be 1
        $created[0].Name | Should -Match '_prod_web01(_2)?\.log$'
        foreach ($path in $existing.Keys) {
            [System.IO.File]::ReadAllBytes($path).Length | Should -Be 3
        }
    }
    It 'ExitCode が 0 でなければ終了コード 3 で失敗するが、末尾の行は書かれ、ストリームは閉じられる' {
        Mock -ModuleName SsmcCore Invoke-SsmcRecordedSession { [pscustomobject]@{ ExitCode = 1; LogWriteFailed = $false } }
        $err = { Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 3
        $err.Exception.Message | Should -BeLike '*終了コード: 1*'
        $file = @(Get-ChildItem -LiteralPath $script:logDir)[0]
        $script:utf8.GetString([System.IO.File]::ReadAllBytes($file.FullName)) | Should -Match "# 終了: "
        # 開き直して書き込める (= 閉じられている)
        $stream = [System.IO.File]::Open($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $stream.Dispose()
    }
    It 'LogWriteFailed なら警告を表示し、例外は出さない' {
        Mock -ModuleName SsmcCore Invoke-SsmcRecordedSession { [pscustomobject]@{ ExitCode = 0; LogWriteFailed = $true } }
        { Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log } | Should -Not -Throw
        Should -Invoke -ModuleName SsmcCore Write-Host -Times 1 -Exactly -ParameterFilter { $Object -like '*完全ではない*' -and $ForegroundColor -eq 'Yellow' }
    }
    It 'LogWriteFailed でなければ警告は出さない' {
        Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log
        Should -Invoke -ModuleName SsmcCore Write-Host -Times 0 -Exactly -ParameterFilter { $Object -like '*完全ではない*' }
    }
    It '記録用の処理が例外を投げたら終了コード 3 で失敗し、末尾の行を試み、ストリームを閉じる' {
        Mock -ModuleName SsmcCore Invoke-SsmcRecordedSession { throw 'CreateProcess に失敗しました' }
        $err = { Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 3
        $err.Exception.Message | Should -BeLike '*CreateProcess に失敗しました*'
        $file = @(Get-ChildItem -LiteralPath $script:logDir)[0]
        $script:utf8.GetString([System.IO.File]::ReadAllBytes($file.FullName)) | Should -Match "# 終了: "
        $stream = [System.IO.File]::Open($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $stream.Dispose()
    }
    It '記録用の処理が終了コードつきの例外を投げたら、その終了コードのまま失敗し、ストリームを閉じる' {
        Mock -ModuleName SsmcCore Invoke-SsmcRecordedSession { throw (New-SsmcException -Message 'x' -ExitCode 1) }
        $err = { Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $script:log } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
        $err.Exception.Message | Should -BeExactly 'x'
        $file = @(Get-ChildItem -LiteralPath $script:logDir)[0]
        $stream = [System.IO.File]::Open($file.FullName, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        $stream.Dispose()
    }
    It 'ログファイルを開けなければ終了コード 3 で失敗し、記録用の処理は呼ばない' {
        New-Item -ItemType Directory -Path $TestDrive -Force | Out-Null
        $blocker = Join-Path $TestDrive ('blocker-' + [guid]::NewGuid().ToString('N'))
        Set-Content -LiteralPath $blocker -Value 'x'
        $bad = New-TestLogOption -Directory (Join-Path $blocker 'sub')
        $err = { Start-SsmcSession -Instance $script:instance -Region 'ap-northeast-1' -Request $script:shellRequest -Log $bad } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 3
        Should -Invoke -ModuleName SsmcCore Invoke-SsmcRecordedSession -Times 0 -Exactly
        Should -Invoke -ModuleName SsmcCore Invoke-AwsInteractive -Times 0 -Exactly
    }
}

Describe 'Log: Get-SsmcLogInstanceName / Get-SsmcLogToggleText / New-SsmcLogToggle' {
    BeforeAll {
        $script:option = [pscustomobject]@{ Enabled = $true; Directory = 'C:\logs'; FileNamePattern = '{date}_{time}_{env}_{name}.log'; Explicit = $false }
        $script:web = [pscustomobject]@{ Name = 'web01'; InstanceId = 'i-0abc' }
        $script:noName = [pscustomobject]@{ Name = $null; InstanceId = 'i-0def' }
    }
    It 'Name があれば Name、なければ（$null でも空でも）InstanceId を返す' {
        Get-SsmcLogInstanceName -Instance $script:web | Should -Be 'web01'
        Get-SsmcLogInstanceName -Instance $script:noName | Should -Be 'i-0def'
        Get-SsmcLogInstanceName -Instance ([pscustomobject]@{ Name = ''; InstanceId = 'i-0ghi' }) | Should -Be 'i-0ghi'
    }
    It 'OFF なら「ログ: OFF」' {
        Get-SsmcLogToggleText -LogOption $script:option -EnvKey 'prod' -Instance $script:web -Enabled $false | Should -Be 'ログ: OFF'
    }
    It 'ON で接続先がまだなければ「(接続先を選択)」' {
        Get-SsmcLogToggleText -LogOption $script:option -EnvKey 'prod' -Instance $null -Enabled $true | Should -Be 'ログ: ON → (接続先を選択)'
    }
    It 'ON なら、強調行のサーバーで解決したパスを示す' {
        $text = Get-SsmcLogToggleText -LogOption $script:option -EnvKey 'prod' -Instance $script:web -Enabled $true
        $text | Should -Match '^ログ: ON → C:\\logs\\\d{8}_\d{6}_prod_web01\.log$'
        $text = Get-SsmcLogToggleText -LogOption $script:option -EnvKey 'prod' -Instance $script:noName -Enabled $true
        $text | Should -Match '_prod_i-0def\.log$'
    }
    It 'New-SsmcLogToggle は Enabled / Describe / Validate / Message を持つ' {
        $toggle = New-SsmcLogToggle -LogOption $script:option -EnvKey 'prod' -Enabled $true
        $toggle.Enabled | Should -BeTrue
        $toggle.Message | Should -Be ''
        & $toggle.Describe $script:web $true | Should -Match '^ログ: ON → C:\\logs\\.*_prod_web01\.log$'
        & $toggle.Describe $null $true | Should -Be 'ログ: ON → (接続先を選択)'
        & $toggle.Describe $script:web $false | Should -Be 'ログ: OFF'
    }
    It 'Validate は、記録を使えれば $null、使えなければ理由の文字列を返し、例外は投げない' {
        $toggle = New-SsmcLogToggle -LogOption $script:option -EnvKey 'prod' -Enabled $false
        Mock -ModuleName SsmcCore Initialize-SsmcRecorder { }
        & $toggle.Validate | Should -BeNullOrEmpty
        Mock -ModuleName SsmcCore Initialize-SsmcRecorder { throw '記録を使えません' }
        { & $toggle.Validate } | Should -Not -Throw
        & $toggle.Validate | Should -Be '記録を使えません'
    }
}

Describe 'Config: ssmc.shared.json のサンプル' {
    It 'log が定義され、既定では無効である' {
        $path = Join-Path $PSScriptRoot '..\ssmc.shared.json'
        $config = Get-SsmcConfig -SharedConfigPath $path -UserConfigPath (Join-Path $TestDrive 'no-such-user.json')
        $config.Log.Enabled | Should -BeFalse
        $config.Log.Directory | Should -Be (Join-Path $env:USERPROFILE 'Documents\ssmc-logs')
        $config.Log.FileNamePattern | Should -Be '{date}_{time}_{env}_{name}.log'
        $json = [System.IO.File]::ReadAllText($path) | ConvertFrom-Json
        $json.defaults.log.enabled | Should -BeFalse
    }
}

Describe 'Session: Initialize-SsmcRecorder' {
    BeforeEach {
        Mock -ModuleName SsmcCore Import-SsmcRecorderType { }
        Mock -ModuleName SsmcCore Test-SsmcConPtySupported { $true }
        Mock -ModuleName SsmcCore Test-SsmcConsoleRedirected { $false }
    }
    It '条件が揃っていれば何も返さず、例外も出さない' {
        $result = Initialize-SsmcRecorder
        $result | Should -BeNullOrEmpty
        Should -Invoke -ModuleName SsmcCore Import-SsmcRecorderType -Times 1 -Exactly
    }
    It '続けて 2 回呼んでもエラーにならない' {
        { Initialize-SsmcRecorder; Initialize-SsmcRecorder } | Should -Not -Throw
    }
    It 'C# の読み込みに失敗したら、理由と -NoLog の案内つきで終了コード 1 で失敗する' {
        Mock -ModuleName SsmcCore Import-SsmcRecorderType { throw 'コンパイルエラーです' }
        $err = { Initialize-SsmcRecorder } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
        $err.Exception.Message | Should -BeLike '*コンパイルエラーです*'
        $err.Exception.Message | Should -BeLike '*-NoLog*'
    }
    It 'ConPTY が使えない Windows では、1809 以降が必要な旨と -NoLog の案内つきで終了コード 1 で失敗する' {
        Mock -ModuleName SsmcCore Test-SsmcConPtySupported { $false }
        $err = { Initialize-SsmcRecorder } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
        $err.Exception.Message | Should -BeLike '*1809*'
        $err.Exception.Message | Should -BeLike '*-NoLog*'
    }
    It '標準入出力がリダイレクトされていたら、対話的なコンソールが必要な旨と -NoLog の案内つきで終了コード 1 で失敗する' {
        Mock -ModuleName SsmcCore Test-SsmcConsoleRedirected { $true }
        $err = { Initialize-SsmcRecorder } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
        $err.Exception.Message | Should -BeLike '*対話的なコンソール*'
        $err.Exception.Message | Should -BeLike '*-NoLog*'
    }
}

Describe 'Session: Import-SsmcRecorderType' {
    It 'SsmcRecorder.cs を読み込み、2 回呼んでもエラーにならない' {
        InModuleScope SsmcCore {
            { Import-SsmcRecorderType; Import-SsmcRecorderType } | Should -Not -Throw
            'Ssmc.SessionRecorder' -as [type] | Should -Not -BeNullOrEmpty
        }
    }
}

Describe 'Session: Invoke-SsmcRecordedSession' {
    BeforeEach {
        Mock -ModuleName SsmcCore Invoke-SsmcRecorderRun { [pscustomobject]@{ ExitCode = 0; LogWriteFailed = $false } }
        $script:stream = [System.IO.MemoryStream]::new()
    }
    AfterEach { $script:stream.Dispose() }
    It 'aws のパスを引用符で囲んだコマンドラインを Run へ渡す' {
        Mock -ModuleName SsmcCore Get-SsmcAwsPath { 'C:\path with space\aws.exe' }
        $arguments = @('ssm', 'start-session', '--target', 'i-0abc', '--region', 'ap-northeast-1')
        Invoke-SsmcRecordedSession -Arguments $arguments -LogStream $script:stream | Out-Null
        Should -Invoke -ModuleName SsmcCore Invoke-SsmcRecorderRun -Times 1 -Exactly -ParameterFilter {
            $CommandLine -ceq '"C:\path with space\aws.exe" ssm start-session --target i-0abc --region ap-northeast-1' -and
            [object]::ReferenceEquals($LogStream, $script:stream)
        }
    }
    It '引数に空白があれば引用符で囲む' {
        Mock -ModuleName SsmcCore Get-SsmcAwsPath { 'C:\aws\aws.exe' }
        Invoke-SsmcRecordedSession -Arguments @('ssm', '--parameters', 'a b') -LogStream $script:stream | Out-Null
        Should -Invoke -ModuleName SsmcCore Invoke-SsmcRecorderRun -Times 1 -Exactly -ParameterFilter {
            $CommandLine -ceq '"C:\aws\aws.exe" ssm --parameters "a b"'
        }
    }
    It '終了コードとログ書き込み失敗の有無を返す' {
        Mock -ModuleName SsmcCore Get-SsmcAwsPath { 'C:\aws\aws.exe' }
        Mock -ModuleName SsmcCore Invoke-SsmcRecorderRun { [pscustomobject]@{ ExitCode = 7; LogWriteFailed = $true } }
        $result = Invoke-SsmcRecordedSession -Arguments @('ssm', 'start-session') -LogStream $script:stream
        $result.ExitCode | Should -Be 7
        $result.ExitCode | Should -BeOfType [int]
        $result.LogWriteFailed | Should -BeTrue
    }
    It 'aws が見つからなければ終了コード 1 で失敗し、Run は呼ばない' {
        Mock -ModuleName SsmcCore Get-SsmcAwsPath { $null }
        $err = { Invoke-SsmcRecordedSession -Arguments @('ssm') -LogStream $script:stream } | Should -Throw -PassThru
        $err.Exception.Data['SsmcExitCode'] | Should -Be 1
        Should -Invoke -ModuleName SsmcCore Invoke-SsmcRecorderRun -Times 0 -Exactly
    }
}

Describe 'Help: Get-SsmcHelpText' {
    It '設定がなければ使い方だけを返す' {
        $text = Get-SsmcHelpText -Config $null
        $text | Should -Match '使い方: ssmc'
        $text | Should -Not -Match '環境:'
    }
    It 'ログ記録の引数と例を含める' {
        $text = Get-SsmcHelpText -Config $null
        $text | Should -Match '\[-Log\] \[-LogDir <フォルダ>\] \[-NoLog\]'
        $text | Should -Match 'ssmc -Log\s'
        $text | Should -Match 'ssmc -LogDir D:\\logs'
    }
    It '環境とプリセットの一覧を含める' {
        $shared = [ordered]@{
            version      = 1
            defaults     = [ordered]@{ region = 'ap-northeast-1'; credentialTtlMinutes = 60 }
            environments = [ordered]@{ prod = [ordered]@{ displayName = '本番'; roleArn = 'arn:aws:iam::333333333333:role/Operator' } }
        }
        $user = [ordered]@{ presets = [ordered]@{
            'prod-web01' = [ordered]@{ env = 'prod'; target = [ordered]@{ name = 'web01' } }
            'prod-db'    = [ordered]@{ env = 'prod'; target = [ordered]@{ name = 'bastion01' }; type = 'portForward'; remoteHost = 'mydb'; remotePort = 5432; localPort = 15432 }
        } }
        $text = Get-SsmcHelpText -Config (Merge-SsmcConfig -Shared $shared -User $user)
        $text | Should -Match 'prod\s+本番'
        $text | Should -Match 'prod-web01\s+本番 / web01 / shell'
        $text | Should -Match 'prod-db\s+本番 / bastion01 / portForward 15432 -> mydb:5432'
    }
}
