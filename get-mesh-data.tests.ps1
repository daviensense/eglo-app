$ErrorActionPreference = "Stop"
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile(
    (Join-Path $PSScriptRoot "get-mesh-data.ps1"), [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw "Importer syntax errors." }
$functionAst = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $node.Name -eq "Convert-AwoxResponse"
}, $true)
. ([scriptblock]::Create($functionAst.Extent.Text))

$response = Convert-AwoxResponse '{"results":[{"service":"mesh"}]}' "Credential"
if ($response.results.Count -ne 1) { throw "JSON text response was not parsed." }
$response = Convert-AwoxResponse ([PSCustomObject]@{results=@()}) "Credential"
if (@($response.results).Count -ne 0) { throw "Empty results were not preserved." }

$cases = @(
    @{Value=[PSCustomObject]@{other="private-value"}; Expected="missing required field 'results'"},
    @{Value='not JSON private-value'; Expected="not valid JSON"},
    @{Value='{"error":"private-value","code":101}'; Expected="code=101"},
    @{Value='{"results":null}'; Expected="missing required field 'results'"},
    @{Value='{"results":{"service":"mesh"}}'; Expected="not a JSON array"},
    @{Value='[]'; Expected="unexpected JSON structure"}
)
foreach ($case in $cases) {
    $failure = $null
    try { $null = Convert-AwoxResponse $case.Value "Credential" } catch { $failure = $_ }
    if (-not $failure -or -not $failure.Exception.Message.Contains($case.Expected)) {
        throw "Expected sanitized validation failure: $($case.Expected)"
    }
    if ($failure.Exception.Message.Contains("private-value")) { throw "Private response text leaked." }
}
$response = Convert-AwoxResponse '{"sessionToken":"test","objectId":"test"}' "login"
if ($response.sessionToken -ne "test") { throw "Login JSON text was not parsed." }
$requestFunctionAst = $ast.Find({
    param($node)
    $node -is [System.Management.Automation.Language.FunctionDefinitionAst] -and
    $node.Name -eq "Invoke-AwoxRequest"
}, $true)
. ([scriptblock]::Create($requestFunctionAst.Extent.Text))
function Invoke-WebRequest {
    param([switch]$UseBasicParsing, $Method, $Uri, $Headers, $TimeoutSec,
        $MaximumRedirection, $ContentType, $Body)
    if ($MaximumRedirection -ne 0) { throw "Redirects must be disabled." }
    return [PSCustomObject]@{
        StatusCode=200
        Headers=@{"Content-Type"="text/html; charset=utf-8"}
        Content="<html>private-value</html>"
    }
}
$failure = $null
try { $null = Invoke-AwoxRequest -Uri "https://example.invalid" -Headers @{} -Body "{}" -Operation "Credential" } catch { $failure = $_ }
if (-not $failure -or -not $failure.Exception.Message.Contains("HTTP=200, content type=HTML") -or
    $failure.Exception.Message.Contains("private-value")) {
    throw "Non-JSON HTTP diagnostics failed or leaked content."
}
Write-Host "10 response-validation cases passed; no network requests made."
