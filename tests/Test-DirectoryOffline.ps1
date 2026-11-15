# Offline contract tests. All CIM and AD calls are replaced in this scope.
# These tests do not load ActiveDirectory or contact a domain controller.
$ErrorActionPreference='Stop'
$source=Get-Content (Join-Path $PSScriptRoot '../tools/Initialize-LabDirectory.ps1') -Raw
$setup=[scriptblock]::Create($source)
$uuid=[guid]'11111111-2222-3333-4444-555555555555'
$root='OU=NorthstarLab,DC=ad,DC=northstar,DC=test'
$marker='Managed by windows-identity-lab; fictional lab objects only'
$passed=0
foreach ($scenario in @('wrong-vm','wrong-domain','ou-collision','group-collision','wrong-scope','wrong-category','empty-dry-run','empty-apply','existing-apply')) {
    & {
        $state=@{Writes=0; Ous=0; Groups=0; Links=0; Imported=$false}
        function Get-CimInstance($ClassName) {
            if ($ClassName -eq 'Win32_ComputerSystemProduct') { return [pscustomobject]@{UUID=$uuid} }
            [pscustomobject]@{Model='VirtualBox'; Name='RH-LAB-DC01'; Domain='ad.northstar.test'}
        }
        function Import-Module($Name) {
            if ($Name -ne 'ActiveDirectory') { throw 'Unexpected module' }
            $state.Imported=$true
        }
        function Get-ADDomain {
            $dns=if ($scenario -eq 'wrong-domain') {'other.test'} else {'ad.northstar.test'}
            [pscustomobject]@{DNSRoot=$dns; NetBIOSName='NORTHSTAR'; DistinguishedName='DC=ad,DC=northstar,DC=test'}
        }
        function Get-ADObject($LDAPFilter,$Properties) {
            if ($scenario -like 'empty-*') { return }
            if ($LDAPFilter.StartsWith('(distinguishedName=')) {
                $dn=$LDAPFilter.Substring(19).TrimEnd(')')
                $description=if ($scenario -eq 'ou-collision') {'Unrelated object'} else {$marker}
                return [pscustomobject]@{ObjectClass='organizationalUnit'; DistinguishedName=$dn; Description=$description}
            }
            if ($LDAPFilter -notmatch 'sAMAccountName=([^)]*)') { throw 'Unexpected filter' }
            $name=$Matches[1]
            $description=if ($scenario -eq 'group-collision') {'Unrelated object'} else {$marker}
            [pscustomobject]@{ObjectClass='group'; DistinguishedName="CN=$name,OU=Groups,$root"; Description=$description}
        }
        function Get-ADGroup($Identity,$Filter,$Properties) {
            if ($Filter -and $scenario -eq 'empty-apply') { return }
            $name=if ($Identity -like 'CN=*') {($Identity -split ',')[0].Substring(3)} elseif ($Identity) {$Identity} else {($Filter -split "'")[1]}
            $scope=if ($name -like 'GG_*') {'Global'} else {'DomainLocal'}
            if ($scenario -eq 'wrong-scope') {$scope='Universal'}
            $category=if ($scenario -eq 'wrong-category') {'Distribution'} else {'Security'}
            $members=@()
            if ($scenario -eq 'existing-apply') {
                $members=@('GG_HR_Staff','GG_IT_Staff','GG_Auditors') | ForEach-Object {"CN=$_,OU=Groups,$root"}
            }
            [pscustomobject]@{DistinguishedName="CN=$name,OU=Groups,$root"; GroupScope=$scope; GroupCategory=$category; Members=$members}
        }
        function New-ADOrganizationalUnit($Name,$Path,$Description,$ProtectedFromAccidentalDeletion) {
            $state.Writes++; $state.Ous++
        }
        function New-ADGroup($Name,$SamAccountName,$GroupScope,$GroupCategory,$Path,$Description) {
            $state.Writes++; $state.Groups++
        }
        function Add-ADGroupMember($Identity,$Members) { $state.Writes++; $state.Links++ }
        $expected=@{
            'wrong-vm'='Expected the selected Northstar lab domain controller.'
            'wrong-domain'='Unexpected domain.'
            'ou-collision'='Unmanaged OU collision:'
            'group-collision'='Unmanaged group collision:'
            'wrong-scope'='Unexpected group scope/category:'
            'wrong-category'='Unexpected group scope/category:'
        }
        $argsForSetup=@{ExpectedVmUuid=$uuid}
        if ($scenario -eq 'wrong-vm') {$argsForSetup.ExpectedVmUuid=[guid]::Empty}
        if ($scenario -eq 'empty-dry-run') {$argsForSetup.WhatIf=$true}
        $caught=$null
        try {$result=& $setup @argsForSetup} catch {$caught=$_.Exception.Message}
        if ($expected.ContainsKey($scenario)) {
            if (-not $caught -or -not $caught.StartsWith($expected[$scenario])) {throw "$scenario failed: $caught"}
        } elseif ($caught) {throw "$scenario failed: $caught"}
        if ($scenario -eq 'empty-apply') {
            $summary=$result | ConvertFrom-Json
            if ($state.Ous -ne 5 -or $state.Groups -ne 7 -or $state.Links -ne 4 -or
                $summary.CreatedOus -ne 5 -or $summary.CreatedGroups -ne 7 -or $summary.AddedGroupLinks -ne 4) {
                throw 'Fresh directory did not create the expected objects and links.'
            }
        } elseif ($state.Writes -ne 0) {throw "$scenario unexpectedly made $($state.Writes) write calls"}
        if ($scenario -eq 'wrong-vm' -and $state.Imported) {throw 'Wrong VM reached AD module loading.'}
        Write-Output "PASS $scenario"
    }
    $passed++
}
Write-Output "$passed offline directory tests passed. AD deployment is not verified by mocks."
