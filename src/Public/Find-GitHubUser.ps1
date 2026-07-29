function Find-GitHubUser {
    <#
    .SYNOPSIS
        Search GitHub users.

    .DESCRIPTION
        Searches GitHub users using the REST Search API.

    .PARAMETER Keywords
        Free-text keywords to search for in user names and profiles.

    .PARAMETER Qualifier
        Advanced qualifiers as a hashtable (e.g., @{ followers = '> 1000'; location = 'Seattle' }).

    .PARAMETER Sort
        Sort results by 'followers', 'repositories', 'joined'. Defaults to relevance.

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
        [hashtable]$Qualifier = @{},
        [string]$Sort,
        [ValidateSet('asc','desc')][string]$Order,
        [ValidateRange(1,100)][int]$PerPage = 30,
        [ValidateRange(1,[int]::MaxValue)][int]$Page = 1,
        [string]$Token,
        [switch]$All
    )

    $query = ConvertTo-GitHubSearchQuery -Keywords $Keywords -Qualifier $Qualifier
    
    $result = Invoke-GitHubSearchRequest -SearchType users -Query $query -Token $Token `
        -Sort $Sort -Order $Order -PerPage $PerPage -Page $Page
    
    if ($All) {
        return Get-GitHubAllPages -FirstPage $result -Token $Token
    }
    return $result
}
