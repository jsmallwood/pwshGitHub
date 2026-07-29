$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'Find-GitHubTopic Function' {
    It 'Find-GitHubTopic function exists' {
        Get-Command Find-GitHubTopic -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}


