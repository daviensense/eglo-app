$ErrorActionPreference = 'Stop'

function Assert([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw "FAIL: $Message" }
}

$state = @{
    Remote = 'https://github.com/daviensense/eglo-app.git'
    Operation = ''
    Fail = $false
    Seen = $false
}
function git {
    $arguments = @($args)
    $global:LASTEXITCODE = 0
    if ($arguments -contains 'symbolic-ref') { return 'main' }
    if ($arguments -contains 'get-url') { return $state.Remote }

    $state.Seen = $true
    Assert ($arguments -contains $state.Operation) 'The requested Git operation is used'
    Assert ($arguments -contains 'http.proxy=http://proxy.example.invalid:8080/') 'Windows proxy is used'
    Assert ($arguments -contains 'http.sslBackend=schannel') 'Windows certificate store is used'
    Assert ($arguments -contains 'http.sslVerify=true') 'TLS verification is enabled'
    Assert ([string]::IsNullOrEmpty($env:NO_PROXY)) 'NO_PROXY does not bypass the Windows proxy'
    Assert ($env:GIT_CONFIG_COUNT -eq '2') 'Existing environment-based Git configuration is preserved'
    Assert ($env:GIT_CONFIG_KEY_1 -eq 'http.https://github.com/.extraheader') 'Authorization is restricted to GitHub'
    $expected = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes('x-access-token:test-token'))
    Assert ($env:GIT_CONFIG_VALUE_1 -eq "Authorization: Basic $expected") 'Token is provided through the environment'
    Assert (-not (($arguments -join ' ') -match 'test-token|Authorization')) 'Token is not in Git arguments'
    if ($state.Operation -eq 'pull') {
        Assert ($arguments -contains '--ff-only') 'Pull is fast-forward only'
    }
    else {
        Assert ($arguments -contains 'refs/heads/main:refs/heads/main') 'Push targets the current branch'
    }
    if ($state.Fail) { $global:LASTEXITCODE = 1 }
}

$previousProxy = [System.Net.WebRequest]::DefaultWebProxy
try {
    [System.Net.WebRequest]::DefaultWebProxy = New-Object System.Net.WebProxy('http://proxy.example.invalid:8080')
    $env:GITHUB_TOKEN_HAIR = 'test-token'
    $env:NO_PROXY = 'github.com'
    $env:GIT_CONFIG_COUNT = '1'
    $env:GIT_CONFIG_KEY_0 = 'test.key'
    $env:GIT_CONFIG_VALUE_0 = 'existing'
    $env:GIT_CONFIG_KEY_1 = 'previous-key'
    $env:GIT_CONFIG_VALUE_1 = 'previous-value'
    $env:GIT_TERMINAL_PROMPT = 'previous'
    $env:GIT_TRACE_REDACT = 'previous'

    foreach ($operation in @('push', 'pull')) {
        $state.Operation = $operation
        $state.Seen = $false
        & "$PSScriptRoot\$operation.ps1"
        Assert $state.Seen "$operation invokes Git"
        Assert ($env:NO_PROXY -eq 'github.com') 'NO_PROXY is restored'
        Assert ($env:GIT_CONFIG_COUNT -eq '1') 'Git configuration count is restored'
        Assert ($env:GIT_CONFIG_KEY_1 -eq 'previous-key') 'Previous Git configuration key is restored'
        Assert ($env:GIT_CONFIG_VALUE_1 -eq 'previous-value') 'Previous Git configuration value is restored'
        Assert ($env:GIT_TERMINAL_PROMPT -eq 'previous') 'Prompt setting is restored'
        Assert ($env:GIT_TRACE_REDACT -eq 'previous') 'Trace setting is restored'
    }

    $state.Fail = $true
    $failed = $false
    try { & "$PSScriptRoot\pull.ps1" } catch { $failed = $true }
    Assert $failed 'Git failures are reported'
    Assert ($env:GIT_CONFIG_VALUE_1 -eq 'previous-value') 'Token is removed after failure'
    Assert ($env:NO_PROXY -eq 'github.com') 'Proxy bypass is restored after failure'

    $state.Remote = 'https://example.invalid/other.git'
    $state.Seen = $false
    $failed = $false
    try { & "$PSScriptRoot\push.ps1" } catch { $failed = $true }
    Assert $failed 'Unexpected remote is rejected'
    Assert (-not $state.Seen) 'Unexpected remote is rejected before connecting'

    Write-Host 'Git synchronization tests passed.'
}
finally {
    [System.Net.WebRequest]::DefaultWebProxy = $previousProxy
    Remove-Item function:\git
}
