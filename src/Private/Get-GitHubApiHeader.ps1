function Get-GitHubApiHeader {
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string]$Token)

    $resolvedToken = if ($Token) { $Token } else { $env:GITHUB_TOKEN }

    $headers = @{
        'Accept'                = 'application/vnd.github+json'
        'X-GitHub-Api-Version'  = '2026-03-10'
    }
    if ($resolvedToken) { $headers['Authorization'] = "Bearer $resolvedToken" }
    return $headers
}
