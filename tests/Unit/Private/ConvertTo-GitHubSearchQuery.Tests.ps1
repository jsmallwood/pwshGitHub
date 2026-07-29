$modulePath = "C:\Users\jason\OneDrive\Desktop\pwshGitHub\build\pwshGitHub.psd1"
Import-Module $modulePath -Force

Describe 'ConvertTo-GitHubSearchQuery Function' {
    It 'Module loads without error' {
        Get-Module pwshGitHub | Should Not BeNullOrEmpty
    }
}


