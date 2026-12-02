param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('push', 'pull')]
    [string] $Operation
)

$ErrorActionPreference = 'Stop'
$repository = $PSScriptRoot
$expectedRemote = 'https://github.com/daviensense/eglo-app.git'

function Get-GitOutput([string[]] $Arguments) {
    $output = & git -C $repository @Arguments
    if ($LASTEXITCODE -ne 0) {
        throw "Git failed while checking the repository (exit code $LASTEXITCODE)."
    }
    return $output
}

$branch = Get-GitOutput @('symbolic-ref', '--quiet', '--short', 'HEAD')
if (-not $branch) {
    throw 'Check out a branch before synchronizing.'
}
$remoteArguments = @('remote', 'get-url', '--all')
if ($Operation -eq 'push') {
    $remoteArguments += '--push'
}
$remoteArguments += 'origin'
$remotes = @(Get-GitOutput $remoteArguments)
if ($remotes.Count -ne 1 -or $remotes[0] -ine $expectedRemote) {
    throw "Origin must have exactly one $Operation URL: $expectedRemote"
}

$token = $env:GITHUB_TOKEN_HAIR
if (-not $token) {
    if (-not (Get-Command Get-StoredCredential -ErrorAction SilentlyContinue)) {
        throw 'CredentialManager is unavailable. Set GITHUB_TOKEN_HAIR or install the CredentialManager PowerShell module.'
    }
    $credential = Get-StoredCredential -Target 'github_token_hair'
    if ($credential) {
        $token = $credential.Password
        if ($token -is [System.Security.SecureString]) {
            $pointer = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($token)
            try {
                $token = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($pointer)
            }
            finally {
                [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($pointer)
            }
        }
    }
}
if (-not $token) {
    throw 'No GitHub token found in GITHUB_TOKEN_HAIR or Windows Credential Manager (github_token_hair).'
}

$configCount = 0
if ($env:GIT_CONFIG_COUNT -and
    (-not [int]::TryParse($env:GIT_CONFIG_COUNT, [ref] $configCount) -or $configCount -lt 0)) {
    throw 'GIT_CONFIG_COUNT is invalid.'
}
$keyName = "GIT_CONFIG_KEY_$configCount"
$valueName = "GIT_CONFIG_VALUE_$configCount"
$environmentNames = @('GIT_CONFIG_COUNT', $keyName, $valueName, 'NO_PROXY', 'no_proxy', 'GIT_TERMINAL_PROMPT', 'GIT_TRACE_REDACT')
$previousEnvironment = @{}
foreach ($name in $environmentNames) {
    $previousEnvironment[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
}

try {
    $encoded = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("x-access-token:$token"))
    [Environment]::SetEnvironmentVariable($keyName, 'http.https://github.com/.extraheader', 'Process')
    [Environment]::SetEnvironmentVariable($valueName, "Authorization: Basic $encoded", 'Process')
    [Environment]::SetEnvironmentVariable('GIT_CONFIG_COUNT', [string]($configCount + 1), 'Process')
    $env:GIT_TERMINAL_PROMPT = '0'
    $env:GIT_TRACE_REDACT = '1'

    $gitArguments = @('-c', 'http.sslBackend=schannel', '-c', 'http.sslVerify=true')
    $destination = [Uri]$expectedRemote
    $windowsProxy = [System.Net.WebRequest]::DefaultWebProxy
    if ($windowsProxy -and -not $windowsProxy.IsBypassed($destination)) {
        $proxy = $windowsProxy.GetProxy($destination)
        if ($proxy -and $proxy.Authority -ne $destination.Authority) {
            if ($proxy.UserInfo) {
                throw 'The Windows proxy URL contains credentials; configure the proxy without credentials in its URL.'
            }
            Write-Host 'Using the Windows proxy.'
            $gitArguments += @('-c', "http.proxy=$($proxy.AbsoluteUri)")
            $env:NO_PROXY = ''
            $env:no_proxy = ''
        }
    }

    if ($Operation -eq 'push') {
        $gitArguments += @('push', 'origin', "refs/heads/$branch`:refs/heads/$branch")
    }
    else {
        $gitArguments += @('pull', '--ff-only', 'origin', $branch)
    }
    & git -C $repository @gitArguments
    if ($LASTEXITCODE -ne 0) {
        throw "Git $Operation failed (exit code $LASTEXITCODE)."
    }
}
finally {
    foreach ($name in $environmentNames) {
        [Environment]::SetEnvironmentVariable($name, $previousEnvironment[$name], 'Process')
    }
    $token = $null
    $encoded = $null
}
