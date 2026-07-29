function Find-GitHubLabel {
    <#
    .SYNOPSIS
        Search GitHub labels.

    .DESCRIPTION
        Searches GitHub labels within a specific repository using the REST Search API.

    .PARAMETER Keywords
        Free-text keywords to search for in label names and descriptions.

    .PARAMETER RepositoryId
        GitHub repository ID. Required parameter.

    .PARAMETER Sort
        Sort results by 'count', 'name'. Defaults to relevance.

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
        [Parameter(Mandatory)][long]$RepositoryId,
        [string]$Sort,
        [ValidateSet('asc','desc')][string]$Order,
        [ValidateRange(1,100)][int]$PerPage = 30,
        [ValidateRange(1,[int]::MaxValue)][int]$Page = 1,
        [string]$Token,
        [switch]$All
    )

    $query = ConvertTo-GitHubSearchQuery -Keywords $Keywords -Qualifier @{}
    
    $result = Invoke-GitHubSearchRequest -SearchType labels -Query $query -Token $Token `
        -Sort $Sort -Order $Order -PerPage $PerPage -Page $Page -RepositoryId $RepositoryId
    
    if ($All) {
        return Get-GitHubAllPages -FirstPage $result -Token $Token
    }
    return $result
}
