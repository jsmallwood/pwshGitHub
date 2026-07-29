function Find-GitHubIssue {
    <#
    .SYNOPSIS
        Search GitHub issues and pull requests.

    .DESCRIPTION
        Searches GitHub issues and pull requests using the REST Search API.

    .PARAMETER Keywords
        Free-text keywords to search for.

    .PARAMETER State
        Filter by issue state: 'open' or 'closed'.

    .PARAMETER Qualifier
        Advanced qualifiers as a hashtable (e.g., @{ repo = 'PowerShell/PowerShell'; is = 'pr' }).

    .PARAMETER Sort
        Sort results by 'created', 'updated', 'comments'. Defaults to relevance.

    .PARAMETER Order
        Sort order: 'asc' or 'desc'. Default is 'desc'.

    .PARAMETER PerPage
        Number of results per page (1-100). Default is 30.

    .PARAMETER Page
        Page number for pagination. Default is 1.

    .PARAMETER Token
        GitHub personal access token for authentication.

    .OUTPUTS
        [GitHubSearchResult]
    #>
    [CmdletBinding()]
    [OutputType([GitHubSearchResult])]
    param(
        [Parameter(Position=0)][string]$Keywords,
        [ValidateSet('open','closed')][string]$State,
        [hashtable]$Qualifier = @{},
        [string]$Sort,
        [ValidateSet('asc','desc')][string]$Order,
        [ValidateRange(1,100)][int]$PerPage = 30,
        [ValidateRange(1,[int]::MaxValue)][int]$Page = 1,
        [string]$Token
    )

    if ($State) { $Qualifier['state'] = $State }
    $query = ConvertTo-GitHubSearchQuery -Keywords $Keywords -Qualifier $Qualifier
    return Invoke-GitHubSearchRequest -SearchType issues -Query $query -Token $Token `
        -Sort $Sort -Order $Order -PerPage $PerPage -Page $Page
}
