$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'Find-GitHubRepository Function' {
    It 'Find-GitHubRepository function exists' {
        Get-Command Find-GitHubRepository -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}


