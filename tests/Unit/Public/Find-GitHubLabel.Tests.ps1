$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'Find-GitHubLabel Function' {
    It 'Find-GitHubLabel function exists' {
        Get-Command Find-GitHubLabel -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}


