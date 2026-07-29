$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'Find-GitHubCommit Function' {
    It 'Find-GitHubCommit function exists' {
        Get-Command Find-GitHubCommit -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}


