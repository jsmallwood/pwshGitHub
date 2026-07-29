class GitHubSearchResult {
    [int]      $TotalCount
    [bool]     $IncompleteResults
    [object[]] $Items
    [string]   $NextPageUri
    [string]   $LastPageUri
    [string]   $FirstPageUri
    [string]   $PreviousPageUri

    GitHubSearchResult([int]$totalCount, [bool]$incompleteResults, [object[]]$items) {
        $this.TotalCount        = $totalCount
        $this.IncompleteResults = $incompleteResults
        $this.Items             = $items
    }

    GitHubSearchResult([int]$totalCount, [bool]$incompleteResults, [object[]]$items, [string]$linkHeader) {
        $this.TotalCount        = $totalCount
        $this.IncompleteResults = $incompleteResults
        $this.Items             = $items
        $this.ParseLinkHeader($linkHeader)
    }

    hidden ParseLinkHeader([string]$linkHeader) {
        if (-not $linkHeader) { return }

        $links = @{}
        $linkHeader -split ',' | ForEach-Object {
            if ($_ -match '<([^>]+)>;\s*rel="([^"]+)"') {
                $links[$matches[2]] = $matches[1]
            }
        }

        $this.NextPageUri     = $links['next']
        $this.LastPageUri     = $links['last']
        $this.FirstPageUri    = $links['first']
        $this.PreviousPageUri = $links['prev']
    }
}
