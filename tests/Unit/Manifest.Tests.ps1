$manifestPath = "$PSScriptRoot/../../build/pwshGitHub.psd1"

Describe 'Module Manifest' {
    It 'Manifest file exists' {
        Test-Path $manifestPath | Should Be $true
    }

    It 'Manifest is valid PowerShell' {
        { Test-ModuleManifest -Path $manifestPath -ErrorAction Stop } | Should Not Throw
    }
}

Describe 'Module Functions' {
    BeforeEach {
        Import-Module $manifestPath -Force
    }

    It 'Find-GitHubRepository function exists' {
        Get-Command Find-GitHubRepository -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }

    It 'Find-GitHubIssue function exists' {
        Get-Command Find-GitHubIssue -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }

    It 'Find-GitHubCode function exists' {
        Get-Command Find-GitHubCode -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }

    It 'Find-GitHubUser function exists' {
        Get-Command Find-GitHubUser -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }

    It 'Find-GitHubCommit function exists' {
        Get-Command Find-GitHubCommit -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }

    It 'Find-GitHubLabel function exists' {
        Get-Command Find-GitHubLabel -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }

    It 'Find-GitHubTopic function exists' {
        Get-Command Find-GitHubTopic -ErrorAction SilentlyContinue | Should Not BeNullOrEmpty
    }
}

