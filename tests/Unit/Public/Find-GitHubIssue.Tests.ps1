$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'Find-GitHubIssue Function' {
    It 'Find-GitHubIssue function exists' {
        Get-Command Find-GitHubIssue -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}


