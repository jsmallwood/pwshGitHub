function Find-GitHubCode {
    <#
    .SYNOPSIS
        Search GitHub code.

    .DESCRIPTION
        Searches GitHub code using the REST Search API. Requires authentication for production use.

    .PARAMETER Keywords
        Free-text keywords to search for in code.

    .PARAMETER Language
        Filter results to a specific programming language.

    .PARAMETER Qualifier
        Advanced qualifiers as a hashtable (e.g., @{ repo = 'PowerShell/PowerShell' }).

    .PARAMETER Sort
        Sort results by 'indexed'. Defaults to relevance.

    .PARAMETER Order
        Sort order: 'asc' or 'desc'. Default is 'desc'.

    .PARAMETER PerPage
        Number of results per page (1-100). Default is 30.

    .PARAMETER Page
        Page number for pagination. Default is 1. Ignored when -All is specified.

    .PARAMETER Token
        GitHub personal access token for authentication.

    .PARAMETER All
        Fetch all pages of results. Note: This may result in many API requests and could hit rate limits.

    .OUTPUTS
        [GitHubSearchResult]
    #>
    [CmdletBinding()]
    [OutputType([GitHubSearchResult])]
    param(
        [Parameter(Position=0)][string]$Keywords,
        [string]$Language,
        [hashtable]$Qualifier = @{},
        [string]$Sort,
        [ValidateSet('asc','desc')][string]$Order,
        [ValidateRange(1,100)][int]$PerPage = 30,
        [ValidateRange(1,[int]::MaxValue)][int]$Page = 1,
        [string]$Token,
        [switch]$All
    )

    if ($Language) { $Qualifier['language'] = $Language }
    $query = ConvertTo-GitHubSearchQuery -Keywords $Keywords -Qualifier $Qualifier
    
    $result = Invoke-GitHubSearchRequest -SearchType code -Query $query -Token $Token `
        -Sort $Sort -Order $Order -PerPage $PerPage -Page $Page
    
    if ($All) {
        return Get-GitHubAllPages -FirstPage $result -Token $Token
    }
    return $result
}
