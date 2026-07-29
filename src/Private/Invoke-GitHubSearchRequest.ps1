function Invoke-GitHubSearchRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [ValidateSet('repositories','issues','code','commits','users','labels','topics')]
        [string]$SearchType,

        [Parameter(Mandatory)]
        [string]$Query,

        [string]$Token,
        [string]$Sort,
        [ValidateSet('asc','desc')]
        [string]$Order,
        [ValidateRange(1,100)]
        [int]$PerPage = 30,
        [ValidateRange(1,[int]::MaxValue)]
        [int]$Page = 1,
        [long]$RepositoryId,
        [ValidateRange(1,10)]
        [int]$MaxRetries = 3,
        [ValidateRange(1,300)]
        [int]$InitialBackoffSeconds = 1
    )

    if ($SearchType -eq 'labels' -and -not $RepositoryId) {
        throw "Find-GitHubLabel requires -RepositoryId (GitHub's labels search endpoint takes repository_id as a separate parameter, not a query qualifier)."
    }

    $headers = Get-GitHubApiHeader -Token $Token

    $queryParams = [ordered]@{ q = $Query; per_page = $PerPage; page = $Page }
    if ($Sort)  { $queryParams['sort']  = $Sort }
    if ($Order) { $queryParams['order'] = $Order }
    if ($SearchType -eq 'labels') { $queryParams['repository_id'] = $RepositoryId }

    $queryString = ($queryParams.GetEnumerator() |
        ForEach-Object { "$($_.Key)=$([uri]::EscapeDataString([string]$_.Value))" }) -join '&'
    $uri = "https://api.github.com/search/$SearchType`?$queryString"

    $attempt = 0
    $backoffSeconds = $InitialBackoffSeconds

    while ($attempt -le $MaxRetries) {
        try {
            $attempt++
            $responseHeaders = @{}
            $response = Invoke-RestMethod -Uri $uri -Headers $headers -Method Get `
                -ResponseHeadersVariable responseHeaders -ErrorAction Stop
            
            $linkHeader = $responseHeaders['Link']
            $result = [GitHubSearchResult]::new($response.total_count, $response.incomplete_results, $response.items, $linkHeader)
            return $result
        }
        catch {
            $shouldRetry = $false
            $waitSeconds = $backoffSeconds
            
            try {
                $response = $_.Exception.Response
                if ($null -ne $response) {
                    $statusCode = [int]$response.StatusCode
                    
                    if ($statusCode -eq 429 -or $statusCode -eq 403) {
                        $shouldRetry = $true
                        
                        if ($null -ne $response.Headers) {
                            $headerValue = $null
                            if ($response.Headers.TryGetValues('Retry-After', [ref]$headerValue)) {
                                if ($null -ne $headerValue -and $headerValue.Count -gt 0) {
                                    $waitSeconds = [int]$headerValue[0]
                                }
                            }
                            else {
                                $headerValue = $null
                                if ($response.Headers.TryGetValues('X-RateLimit-Reset', [ref]$headerValue)) {
                                    if ($null -ne $headerValue -and $headerValue.Count -gt 0) {
                                        $resetEpoch = [long]$headerValue[0]
                                        $resetTime = [DateTimeOffset]::FromUnixTimeSeconds($resetEpoch)
                                        $waitSeconds = [Math]::Max(1, [int]($resetTime - [DateTimeOffset]::UtcNow).TotalSeconds)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            catch {
                Write-Verbose "Error parsing rate limit headers: $_"
                $shouldRetry = $true
            }

            if ($shouldRetry -and $attempt -lt $MaxRetries) {
                Write-Verbose "Rate limited (attempt $attempt/$MaxRetries). Retrying in $waitSeconds seconds."
                Start-Sleep -Seconds $waitSeconds
                $backoffSeconds = [Math]::Min(300, $backoffSeconds * 2)
                continue
            }

            Write-Error "GitHub search request failed: $($_.Exception.Message)"
            throw $_
        }
    }
}
