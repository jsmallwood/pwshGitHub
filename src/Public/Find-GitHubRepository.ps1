function Find-GitHubRepository {
    <#
    .SYNOPSIS
        Search GitHub repositories.

    .DESCRIPTION
        Searches GitHub repositories using the REST Search API. Returns repository metadata matching the specified keywords and qualifiers.

    .PARAMETER Keywords
        Free-text keywords to search for in repository names, descriptions, and README files.

    .PARAMETER Language
        Filter results to repositories written in a specific programming language (e.g., 'PowerShell', 'Go').

    .PARAMETER Qualifier
        Advanced qualifiers as a hashtable for fine-grained filtering (e.g., @{ stars = '> 1000'; created = '> 2024-01-01' }).
        See GitHub's documentation for full list of available qualifiers.

    .PARAMETER Sort
        Sort results by 'stars', 'forks', 'updated'. Defaults to relevance.

    .PARAMETER Order
        Sort order: 'asc' or 'desc'. Default is 'desc'.

    .PARAMETER PerPage
        Number of results per page (1-100). Default is 30.

    .PARAMETER Page
        Page number for pagination. Default is 1. Ignored when -All is specified.

    .PARAMETER Token
        GitHub personal access token for authentication. Falls back to $env:GITHUB_TOKEN if not provided.

    .PARAMETER All
        Fetch all pages of results. Note: This may result in many API requests and could hit rate limits.

    .EXAMPLE
        Find-GitHubRepository -Keywords 'powershell' -Language 'PowerShell'
        Searches for PowerShell repositories containing 'powershell'.

    .EXAMPLE
        Find-GitHubRepository -Keywords 'cli' -All
        Searches for all repositories with 'cli', fetching all available pages.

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
    
    $result = Invoke-GitHubSearchRequest -SearchType repositories -Query $query -Token $Token `
        -Sort $Sort -Order $Order -PerPage $PerPage -Page $Page
    
    if ($All) {
        return Get-GitHubAllPages -FirstPage $result -Token $Token
    }
    return $result
}
