$ErrorActionPreference = "Stop"

function Convert-AwoxResponse {
    param($Response, [string]$Operation)

    if ($Response -is [string]) {
        try {
            $Response = ConvertFrom-Json -InputObject $Response -ErrorAction Stop
        } catch {
            throw [System.IO.InvalidDataException]::new("$Operation returned text that is not valid JSON; response content omitted.")
        }
    }
    if ($null -eq $Response -or $Response -is [array] -or
        $Response -isnot [PSCustomObject]) {
        throw [System.IO.InvalidDataException]::new("$Operation returned an unexpected JSON structure; response content omitted.")
    }
    if ($Response.PSObject.Properties["error"]) {
        $code = 0
        $codeLabel = if ([int]::TryParse([string]$Response.code, [ref]$code)) {
            "code=$code"
        } else {
            "no numeric code"
        }
        throw [System.IO.InvalidDataException]::new("$Operation returned an API error ($codeLabel); error text omitted.")
    }
    $requiredFields = if ($Operation -eq "login") { @("sessionToken", "objectId") } else { @("results") }
    foreach ($field in $requiredFields) {
        if (-not $Response.PSObject.Properties[$field] -or $null -eq $Response.$field) {
            throw [System.IO.InvalidDataException]::new("$Operation response is missing required field '$field'; response content omitted.")
        }
    }
    if ($Operation -ne "login" -and $Response.results -isnot [array]) {
        throw [System.IO.InvalidDataException]::new("$Operation results is not a JSON array; response content omitted.")
    }
    return $Response
}

function Invoke-AwoxRequest {
    param([string]$Uri, [hashtable]$Headers, [string]$Body, [string]$Operation)

    $response = Invoke-WebRequest -UseBasicParsing -Method Post -Uri $Uri `
        -Headers $Headers -TimeoutSec 30 -MaximumRedirection 0 `
        -ContentType "application/json" -Body $Body
    $mediaType = ([string]$response.Headers["Content-Type"]).Split(";")[0].Trim().ToLowerInvariant()
    $typeLabel = switch ($mediaType) {
        "application/json" { "JSON" }
        "text/html" { "HTML" }
        "text/plain" { "plain text" }
        default { "other or missing" }
    }
    try {
        return Convert-AwoxResponse $response.Content $Operation
    } catch [System.IO.InvalidDataException] {
        throw [System.IO.InvalidDataException]::new(
            "$($_.Exception.Message) HTTP=$([int]$response.StatusCode), content type=$typeLabel, characters=$($response.Content.Length).")
    }
}

$appId = "55O69FLtoxPt67LLwaHGpHmVWndhZGn9Wty8PLrJ"
$clientKey = "PyR3yV65rytEicteNlQHSVNpAGvCByOrsLiEqJtI"
$apiUrls = @(
    "https://l4hparse-prod.awox.cloud/parse/",
    "https://l4hparse-hc-prod.awox.cloud/parse/"
)
$outputPath = Join-Path $PSScriptRoot "mesh-data.dpapi.txt"

if (Test-Path -LiteralPath $outputPath) {
    throw "Output file already exists: $outputPath. Move or remove that specific file before running the import again."
}

Write-Host "This one-time import sends your AwoX account login to AwoX cloud only."
Write-Host "The password and cloud session token will not be written to disk."
Write-Host "The mesh data and device list will be encrypted for this Windows user with DPAPI."
$confirmation = Read-Host "Type CLOUD to continue"
if ($confirmation -cne "CLOUD") {
    Write-Host "Cancelled; no network request was made."
    exit 0
}

$email = Read-Host "AwoX account email"
$securePassword = Read-Host "AwoX account password" -AsSecureString
$passwordPointer = [IntPtr]::Zero
$password = $null
$loginResponse = $null
$selectedApi = $null
$credentialRows = $null
$deviceRows = $null

try {
    $passwordPointer = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($securePassword)
    $password = [Runtime.InteropServices.Marshal]::PtrToStringBSTR($passwordPointer)

    $baseHeaders = @{
        "x-parse-application-id" = $appId
        "x-parse-installation-id" = [Guid]::NewGuid().ToString()
        "x-parse-client-key" = $clientKey
    }

    $loginBody = @{
        username = $email
        password = $password
        _method = "GET"
    } | ConvertTo-Json -Compress

    $endpointDiagnostics = @()
    foreach ($api in $apiUrls) {
        try {
            $candidate = Invoke-AwoxRequest `
                -Operation "login" `
                -Uri ($api + "login") `
                -Headers $baseHeaders `
                -Body $loginBody

            if (-not $candidate.sessionToken -or -not $candidate.objectId) {
                $endpointDiagnostics += "$($api): login response did not contain a session."
                continue
            }

            $candidateHeaders = $baseHeaders.Clone()
            $candidateHeaders["x-parse-session-token"] = [string]$candidate.sessionToken
            $candidateQueryBody = @{
                where = @{
                    owner = @{
                        __type = "Pointer"
                        className = "_User"
                        objectId = [string]$candidate.objectId
                    }
                }
                _method = "GET"
            } | ConvertTo-Json -Compress -Depth 8

            $candidateCredentialResponse = Invoke-AwoxRequest `
                -Operation "Credential" `
                -Uri ($api + "classes/Credential") `
                -Headers $candidateHeaders `
                -Body $candidateQueryBody
            $candidateDeviceResponse = Invoke-AwoxRequest `
                -Operation "Device" `
                -Uri ($api + "classes/Device") `
                -Headers $candidateHeaders `
                -Body $candidateQueryBody

            $candidateCredentials = @($candidateCredentialResponse.results | Where-Object { $null -ne $_ })
            $candidateDevices = @($candidateDeviceResponse.results | Where-Object { $null -ne $_ })
            $candidateMeshCredentials = @(
                $candidateCredentials |
                    Where-Object {
                        $_.service -in @("zigbee", "mesh") -and
                        -not [string]::IsNullOrWhiteSpace([string]$_.client_id) -and
                        -not [string]::IsNullOrWhiteSpace([string]$_.access_token)
                    }
            )

            if ($candidateMeshCredentials.Count -eq 0 -or $candidateDevices.Count -eq 0) {
                $serviceLabels = @(
                    $candidateCredentials |
                        ForEach-Object { [string]$_.service } |
                        Where-Object { $_ } |
                        Select-Object -Unique
                )
                $serviceSummary = if ($serviceLabels.Count) {
                    $serviceLabels -join ", "
                } else {
                    "(none)"
                }
                $endpointDiagnostics += "$($api): credential records=$($candidateCredentials.Count), recognized mesh records=$($candidateMeshCredentials.Count), service labels=$serviceSummary, devices=$($candidateDevices.Count)"
                Write-Warning "AwoX login succeeded, but this endpoint did not return usable mesh data; trying the alternate endpoint."
                $candidate = $null
                $candidateHeaders = $null
                $candidateQueryBody = $null
                $candidateCredentialResponse = $null
                $candidateDeviceResponse = $null
                $candidateCredentials = $null
                $candidateDevices = $null
                $candidateMeshCredentials = $null
                continue
            }

            $loginResponse = $candidate
            $selectedApi = $api
            $headers = $candidateHeaders
            $queryBody = $candidateQueryBody
            $credentialResponse = $candidateCredentialResponse
            $deviceResponse = $candidateDeviceResponse
            $credentialRows = $candidateCredentials
            $deviceRows = $candidateDevices
            $meshCredentials = $candidateMeshCredentials
            break
        } catch [System.IO.InvalidDataException] {
            $endpointDiagnostics += "$($api): $($_.Exception.Message)"
            Write-Warning "AwoX returned an invalid or error response; trying the alternate endpoint."
        } catch {
            $statusCode = $null
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode) {
                $statusCode = [int]$_.Exception.Response.StatusCode
            }
            if ($statusCode) {
                $endpointDiagnostics += "$($api): HTTP $statusCode."
            } else {
                $endpointDiagnostics += "$($api): request failed or timed out."
            }
            Write-Warning "AwoX endpoint request failed; trying the alternate endpoint."
        }
    }

    if (-not $loginResponse -or -not $meshCredentials) {
        $details = $endpointDiagnostics -join [Environment]::NewLine
        throw "No usable mesh credentials and device list were returned by either AwoX endpoint. Diagnostics (no credential values):$([Environment]::NewLine)$details"
    }

    $devices = @(
        foreach ($item in $deviceRows) {
            $meshId = $null
            if ($null -ne $item.address) {
                $meshId = [int]$item.address
                if ($meshId -lt 0) {
                    $meshId += 65536
                }
            }
            [PSCustomObject]@{
                Name = [string]$item.displayName
                Mac = [string]$item.macAddress
                MeshId = $meshId
                Type = [string]$item.type
            }
        }
    )

    $savedCredentials = @(
        foreach ($credential in $meshCredentials) {
            [PSCustomObject]@{
                Service = [string]$credential.service
                MeshName = [string]$credential.client_id
                MeshPassword = [string]$credential.access_token
            }
        }
    )

    $localData = [PSCustomObject]@{
        Credentials = $savedCredentials
        Devices = $devices
    }
    $json = $localData | ConvertTo-Json -Depth 8
    $securePayload = ConvertTo-SecureString -String $json -AsPlainText -Force
    $protectedPayload = ConvertFrom-SecureString -SecureString $securePayload
    [System.IO.File]::WriteAllText(
        $outputPath,
        $protectedPayload,
        [System.Text.Encoding]::ASCII
    )

    Write-Host ""
    Write-Host "AwoX account data retrieved. Protected data saved locally:"
    Write-Host $outputPath
    Write-Host ""
    Write-Host "Devices in the response (identifiers shown only in this local console):"
    $devices | Format-Table Name, Type, Mac, MeshId -AutoSize
    Write-Host "Do not share the encrypted file, this console output, or screenshots of it."

} finally {
    if ($passwordPointer -ne [IntPtr]::Zero) {
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($passwordPointer)
    }
    if ($securePassword) {
        $securePassword.Dispose()
    }
    if ($securePayload) {
        $securePayload.Dispose()
    }
    $password = $null
    $email = $null
    $loginBody = $null
    $queryBody = $null
    $json = $null
    $localData = $null
    $savedCredentials = $null
    $meshCredentials = $null
    $devices = $null
    $candidate = $null
    $candidateHeaders = $null
    $candidateQueryBody = $null
    $candidateCredentialResponse = $null
    $candidateDeviceResponse = $null
    $candidateCredentials = $null
    $candidateDevices = $null
    $candidateMeshCredentials = $null
    $endpointDiagnostics = $null
    $headers = $null
    $baseHeaders = $null
    $loginResponse = $null
    $selectedApi = $null
    $credentialResponse = $null
    $deviceResponse = $null
    $credentialRows = $null
    $deviceRows = $null
    $securePayload = $null
    $protectedPayload = $null
}
