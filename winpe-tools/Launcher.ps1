# WinPE tool launcher GUI. Started by startnet.cmd via
# "powershell.exe ... -File <MediaDrive>:\Tools\Launcher.ps1" once the USB/media
# carrying the Tools folder is found. Lists every .exe under this script's own
# folder (Media = the portable tools on the USB/ISO) and under
# X:\Windows\System32\Tools (RAM = baked into boot.wim, e.g. msert.exe).

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

$MediaToolsDir = $PSScriptRoot
$RamToolsDir = "X:\Windows\System32\Tools"

function Get-ToolList {
    $tools = @()
    if ($MediaToolsDir -and (Test-Path $MediaToolsDir)) {
        Get-ChildItem -Path $MediaToolsDir -Filter "*.exe" -Recurse -File -ErrorAction SilentlyContinue |
            ForEach-Object {
                $tools += [PSCustomObject]@{
                    Name     = $_.BaseName
                    FileName = $_.Name
                    Source   = "Media"
                    FullPath = $_.FullName
                }
            }
    }
    if (Test-Path $RamToolsDir) {
        Get-ChildItem -Path $RamToolsDir -Filter "*.exe" -Recurse -File -ErrorAction SilentlyContinue |
            ForEach-Object {
                $tools += [PSCustomObject]@{
                    Name     = $_.BaseName
                    FileName = $_.Name
                    Source   = "RAM"
                    FullPath = $_.FullName
                }
            }
    }
    return $tools | Sort-Object Name
}

function Get-ActiveIPv4 {
    try {
        $addr = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue |
            Where-Object { $_.IPAddress -notlike "169.254.*" -and $_.IPAddress -ne "127.0.0.1" } |
            Select-Object -First 1 -ExpandProperty IPAddress
        if ($addr) { return $addr }
    } catch {}
    try {
        $lines = ipconfig | Select-String "IPv4"
        foreach ($line in $lines) {
            $parts = $line -split ":"
            if ($parts.Count -ge 2) {
                $ip = $parts[1].Trim()
                if ($ip -and $ip -notlike "169.254.*") { return $ip }
            }
        }
    } catch {}
    return $null
}

$script:AllTools = Get-ToolList

# ---- Form ----
$form = New-Object System.Windows.Forms.Form
$form.Text = "DiskTool - WinPE Tool Launcher"
$form.Size = New-Object System.Drawing.Size(760, 560)
$form.MinimumSize = New-Object System.Drawing.Size(560, 400)
$form.StartPosition = "CenterScreen"
$form.FormBorderStyle = [System.Windows.Forms.FormBorderStyle]::Sizable

# Header: active IPv4 / offline status
$headerLabel = New-Object System.Windows.Forms.Label
$headerLabel.Dock = [System.Windows.Forms.DockStyle]::Top
$headerLabel.Height = 30
$headerLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleLeft
$headerLabel.Font = New-Object System.Drawing.Font("Segoe UI", 10, [System.Drawing.FontStyle]::Bold)
$ip = Get-ActiveIPv4
$headerLabel.Text = if ($ip) { "  Network: $ip" } else { "  Network: offline" }
$form.Controls.Add($headerLabel)

# Search box
$searchPanel = New-Object System.Windows.Forms.Panel
$searchPanel.Dock = [System.Windows.Forms.DockStyle]::Top
$searchPanel.Height = 32

$searchLabel = New-Object System.Windows.Forms.Label
$searchLabel.Text = "Search:"
$searchLabel.AutoSize = $true
$searchLabel.Location = New-Object System.Drawing.Point(10, 8)
$searchPanel.Controls.Add($searchLabel)

$searchBox = New-Object System.Windows.Forms.TextBox
$searchBox.Location = New-Object System.Drawing.Point(65, 5)
$searchBox.Width = 660
$searchBox.Anchor = [System.Windows.Forms.AnchorStyles]::Top -bor `
                    [System.Windows.Forms.AnchorStyles]::Left -bor `
                    [System.Windows.Forms.AnchorStyles]::Right
$searchPanel.Controls.Add($searchBox)
$form.Controls.Add($searchPanel)

# Tool list
$listView = New-Object System.Windows.Forms.ListView
$listView.View = [System.Windows.Forms.View]::Details
$listView.FullRowSelect = $true
$listView.GridLines = $true
$listView.MultiSelect = $false
$listView.Dock = [System.Windows.Forms.DockStyle]::Fill
$listView.Columns.Add("Name", 200) | Out-Null
$listView.Columns.Add("File", 160) | Out-Null
$listView.Columns.Add("Source", 70) | Out-Null
$listView.Columns.Add("Full path", 280) | Out-Null

function Update-ListView {
    param([string]$Filter = "")
    $listView.BeginUpdate()
    $listView.Items.Clear()
    $filtered = if ($Filter) {
        $script:AllTools | Where-Object { $_.Name -like "*$Filter*" -or $_.FileName -like "*$Filter*" }
    } else {
        $script:AllTools
    }
    foreach ($t in $filtered) {
        $item = New-Object System.Windows.Forms.ListViewItem($t.Name)
        $item.SubItems.Add($t.FileName) | Out-Null
        $item.SubItems.Add($t.Source) | Out-Null
        $item.SubItems.Add($t.FullPath) | Out-Null
        $item.Tag = $t.FullPath
        $listView.Items.Add($item) | Out-Null
    }
    $listView.EndUpdate()
}
Update-ListView

$searchBox.Add_TextChanged({ Update-ListView -Filter $searchBox.Text })

function Invoke-SelectedTool {
    if ($listView.SelectedItems.Count -eq 0) { return }
    $path = [string]$listView.SelectedItems[0].Tag
    if (-not (Test-Path $path)) {
        [System.Windows.Forms.MessageBox]::Show(
            "File not found:`r`n$path", "Launch failed",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
        return
    }
    try {
        Start-Process -FilePath $path -WorkingDirectory (Split-Path $path -Parent)
    } catch {
        [System.Windows.Forms.MessageBox]::Show(
            "Failed to launch:`r`n$($_.Exception.Message)", "Launch failed",
            [System.Windows.Forms.MessageBoxButtons]::OK,
            [System.Windows.Forms.MessageBoxIcon]::Error) | Out-Null
    }
}

$listView.Add_DoubleClick({ Invoke-SelectedTool })
$listView.Add_KeyDown({
    param($eventSender, $eventArgs)
    if ($eventArgs.KeyCode -eq [System.Windows.Forms.Keys]::Enter) { Invoke-SelectedTool }
})
$form.Controls.Add($listView)
$listView.BringToFront()

# Bottom action buttons
$buttonPanel = New-Object System.Windows.Forms.Panel
$buttonPanel.Dock = [System.Windows.Forms.DockStyle]::Bottom
$buttonPanel.Height = 46

$launchButton = New-Object System.Windows.Forms.Button
$launchButton.Text = "Launch Tool"
$launchButton.Location = New-Object System.Drawing.Point(10, 8)
$launchButton.Size = New-Object System.Drawing.Size(100, 30)
$launchButton.Add_Click({ Invoke-SelectedTool })
$buttonPanel.Controls.Add($launchButton)

$cmdButton = New-Object System.Windows.Forms.Button
$cmdButton.Text = "Command Prompt"
$cmdButton.Location = New-Object System.Drawing.Point(120, 8)
$cmdButton.Size = New-Object System.Drawing.Size(130, 30)
$cmdButton.Add_Click({ Start-Process -FilePath "cmd.exe" })
$buttonPanel.Controls.Add($cmdButton)

$notepadButton = New-Object System.Windows.Forms.Button
$notepadButton.Text = "Notepad"
$notepadButton.Location = New-Object System.Drawing.Point(260, 8)
$notepadButton.Size = New-Object System.Drawing.Size(90, 30)
$notepadButton.Add_Click({ Start-Process -FilePath "notepad.exe" })
$buttonPanel.Controls.Add($notepadButton)

$rebootButton = New-Object System.Windows.Forms.Button
$rebootButton.Text = "Reboot"
$rebootButton.Location = New-Object System.Drawing.Point(360, 8)
$rebootButton.Size = New-Object System.Drawing.Size(90, 30)
$rebootButton.Add_Click({
    $confirm = [System.Windows.Forms.MessageBox]::Show(
        "Reboot now?", "Confirm reboot",
        [System.Windows.Forms.MessageBoxButtons]::YesNo,
        [System.Windows.Forms.MessageBoxIcon]::Warning)
    if ($confirm -eq [System.Windows.Forms.DialogResult]::Yes) {
        Start-Process -FilePath "wpeutil.exe" -ArgumentList "reboot"
    }
})
$buttonPanel.Controls.Add($rebootButton)

$exitButton = New-Object System.Windows.Forms.Button
$exitButton.Text = "Exit to Shell"
$exitButton.Location = New-Object System.Drawing.Point(460, 8)
$exitButton.Size = New-Object System.Drawing.Size(100, 30)
$exitButton.Add_Click({ $form.Close() })
$buttonPanel.Controls.Add($exitButton)

$form.Controls.Add($buttonPanel)

[System.Windows.Forms.Application]::Run($form)
