function Get-GitHubAllPages {
    param(
        [Parameter(Mandatory)]
        [GitHubSearchResult]$FirstPage,

        [string]$Token,
        [ValidateRange(1,10)]
        [int]$MaxRetries = 3,
        [ValidateRange(1,300)]
        [int]$InitialBackoffSeconds = 1
    )

    $allItems = @($FirstPage.Items)
    $currentUri = $FirstPage.NextPageUri
    $attempt = 0
    $backoffSeconds = $InitialBackoffSeconds

    while ($currentUri) {
        $headers = Get-GitHubApiHeader -Token $Token
        $responseHeaders = @{}
        $attempt++
        
        try {
            $response = Invoke-RestMethod -Uri $currentUri -Headers $headers -Method Get `
                -ResponseHeadersVariable responseHeaders -ErrorAction Stop
            
            if ($null -ne $response -and $null -ne $response.items) {
                $allItems += $response.items
            }
            
            $linkHeader = $responseHeaders['Link']
            $nextUri = $null
            if ($null -ne $linkHeader) {
                $match = [regex]::Match($linkHeader, '<([^>]+)>;\s*rel="next"')
                if ($match.Success -and $match.Groups.Count -gt 1) {
                    $nextUri = $match.Groups[1].Value
                }
            }
            $currentUri = $nextUri
            $attempt = 0
            $backoffSeconds = $InitialBackoffSeconds
        }
        catch {
            $shouldRetry = $false
            $waitSeconds = $InitialBackoffSeconds
            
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
                Write-Verbose "Request failed (attempt $attempt/$MaxRetries). Retrying in $waitSeconds seconds."
                Start-Sleep -Seconds $waitSeconds
                $backoffSeconds = [Math]::Min(300, $backoffSeconds * 2)
                continue
            }

            Write-Error "Failed to fetch additional pages: $($_.Exception.Message)"
            throw $_
        }
    }

    return [GitHubSearchResult]::new($FirstPage.TotalCount, $FirstPage.IncompleteResults, $allItems)
}
