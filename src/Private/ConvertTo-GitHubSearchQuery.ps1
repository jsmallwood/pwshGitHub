function ConvertTo-GitHubSearchQuery {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string]$Keywords,
        [hashtable]$Qualifier = @{}
    )

    $parts = [System.Collections.Generic.List[string]]::new()
    if ($Keywords) { $parts.Add($Keywords.Trim()) }

    foreach ($key in $Qualifier.Keys) {
        foreach ($value in @($Qualifier[$key])) {
            $stringValue = [string]$value
            if ($stringValue -match '\s') { $stringValue = '"{0}"' -f $stringValue }
            $parts.Add("${key}:${stringValue}")
        }
    }

    $query = $parts -join ' '
    if (-not $query) { throw 'Provide -Keywords and/or -Qualifier: search query cannot be empty.' }
    if ($query.Length -gt 256) {
        Write-Warning "Search query is $($query.Length) characters; GitHub's documented 256-character limit (excluding qualifiers) may cause a 422."
    }
    return $query
}
