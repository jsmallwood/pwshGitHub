$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'Find-GitHubUser Function' {
    It 'Find-GitHubUser function exists' {
        Get-Command Find-GitHubUser -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}


