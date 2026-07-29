# CLAUDE.md - pwshGitHub

## Project Overview

**Module Name:** `pwshGitHub`
**Purpose:** PowerShell module for GitHub.
**Runtime:** PowerShell 7 (pwsh) - cross-platform: Linux, macOS, Windows

---

## Project Structure

/
├── src/
│ ├── Classes/ # PowerShell classes
│ ├── Private/ # Private (internal) functions
│ ├── Public/ # Public (exported) functions
│ └── pwshGitHub.psm1 # Module root — dot-sources all classes, private, public
├── tests/
│ ├── Unit/ # Pester unit tests mirroring src/ structure
│ └── Integration/ # Integration tests (optional)
├── build/ # Build output and scripts
│ └── pwshGitHub.psd1 # Module manifest (generated or maintained here)
|____ CLAUDE.md

---

## Coding Conventions

### Naming

- **Variables:** camelCase — `$repoOwner`, `$pageNumber`
- **Parameters:** PascalCase — `param([string]$IssueTitle)`
- **Classes:** PascalCase — `class GitHubIssue`, `class IssueFilter`
- **Functions:** Approved PowerShell verb + PascalCase noun — `Get-GitHubIssue`, `New-GitHubIssue`, `Set-GitHubIssue`, `Remove-GitHubIssue`, `Invoke-GtIssueAction`
- **Private functions:** same verb-noun convention, not exported — `Get-GitHubApiHeader`, `ConvertTo-GitHubIssueObject`
- **Constants / enum values:** camelCase

## Requirements

- 

### Approved Verbs

Always use verbs from `Get-Verb`.

---

