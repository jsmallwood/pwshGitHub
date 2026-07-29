$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'Find-GitHubCode Function' {
    It 'Find-GitHubCode function exists' {
        Get-Command Find-GitHubCode -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}


