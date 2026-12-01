[CmdletBinding()]
param(
    [string]$CentralApiUrl,
    [string]$CentralApiToken = "",
    [string]$ClientName = "",
    [string]$Cnpj = "",
    [string]$NomeLoja = "",
    [string]$Responsavel = "",
    [string]$SubgrupoId = "",
    [string]$SubgrupoNome = "",
    [string]$CloudProvider = "",
    [string]$CloudLocalPath = "",
    [int]$IntervaloMinutos = 30,
    [switch]$NaoCriarTarefa,
    [switch]$Interface
)

$ErrorActionPreference = "Stop"
$scriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$configPath = Join-Path $scriptRoot "monitorar_backups.config.json"
$monitorScript = Join-Path $scriptRoot "monitorar_backups.ps1"
$updaterScript = Join-Path $scriptRoot "atualizar_monitor_cliente.ps1"
$inovaRoot = "C:\InovaFarma"
$computerName = $env:COMPUTERNAME
$clientId = ($computerName.ToLowerInvariant() -replace "[^a-z0-9._-]", "-")
$resolvedClientName = if ($ClientName) { $ClientName } else { $computerName }
$sevenZipPath = Join-Path $inovaRoot "InovaFarmaAPI\7z\7za.exe"
$destinationFile = Join-Path $inovaRoot "DestinoBackup.txt"
$powershellPath = (Get-Command powershell.exe).Source
$backupRoot = ""
$script:ManualBackupRoots = @()
$script:Terminais = @()
$script:CloudTargets = @()

function Show-CloudSetupForm {
    $cloudForm = New-Object System.Windows.Forms.Form
    $cloudForm.Text = "Configurar nuvem (opcional)"
    $cloudForm.Size = New-Object System.Drawing.Size(560, 430)
    $cloudForm.StartPosition = "CenterParent"
    $cloudForm.FormBorderStyle = "FixedDialog"
    $cloudForm.MaximizeBox = $false

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Verificacao de backup na nuvem"
    $title.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $title.Location = New-Object System.Drawing.Point(24, 20)
    $title.AutoSize = $true
    $cloudForm.Controls.Add($title)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "Deixe como Nenhuma se a loja nao usa nuvem. Use a pasta sincronizada local."
    $hint.Location = New-Object System.Drawing.Point(24, 54)
    $hint.AutoSize = $true
    $cloudForm.Controls.Add($hint)

    $providerLabel = New-Object System.Windows.Forms.Label
    $providerLabel.Text = "Provedor"
    $providerLabel.Location = New-Object System.Drawing.Point(24, 92)
    $providerLabel.AutoSize = $true
    $cloudForm.Controls.Add($providerLabel)
    $provider = New-Object System.Windows.Forms.ComboBox
    $provider.Location = New-Object System.Drawing.Point(190, 88)
    $provider.Size = New-Object System.Drawing.Size(330, 24)
    $provider.DropDownStyle = [System.Windows.Forms.ComboBoxStyle]::DropDownList
    @("Nenhuma", "OneDrive", "GoogleDrive", "MEGA") | ForEach-Object { [void]$provider.Items.Add($_) }
    $provider.SelectedItem = if ($CloudProvider) { $CloudProvider } else { "Nenhuma" }
    $cloudForm.Controls.Add($provider)

    $fields = @(
        @{ Key = "CloudLocalPath"; Label = "Pasta local sincronizada"; Value = $CloudLocalPath }
    )
    $controls = @{}
    foreach ($fieldIndex in 0..($fields.Count - 1)) {
        $field = $fields[$fieldIndex]
        $fieldTop = 128 + ($fieldIndex * 40)
        $label = New-Object System.Windows.Forms.Label
        $label.Text = $field.Label
        $label.Location = New-Object System.Drawing.Point(24, $fieldTop)
        $label.AutoSize = $true
        $cloudForm.Controls.Add($label)
        $input = New-Object System.Windows.Forms.TextBox
        $input.Location = New-Object System.Drawing.Point(190, ($fieldTop - 4))
        $input.Size = New-Object System.Drawing.Size(330, 24)
        $input.Text = [string]$field.Value
        $cloudForm.Controls.Add($input)
        $controls[$field.Key] = $input
    }

    $save = New-Object System.Windows.Forms.Button
    $save.Text = "Salvar"
    $save.Location = New-Object System.Drawing.Point(190, 310)
    $save.Size = New-Object System.Drawing.Size(120, 34)
    $save.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $cloudForm.Controls.Add($save)
    $cloudForm.AcceptButton = $save
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = "Cancelar"
    $cancel.Location = New-Object System.Drawing.Point(320, 310)
    $cancel.Size = New-Object System.Drawing.Size(120, 34)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $cloudForm.Controls.Add($cancel)
    $cloudForm.CancelButton = $cancel

    if ($cloudForm.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    $selectedProvider = [string]$provider.SelectedItem
    if ($selectedProvider -eq "Nenhuma") {
        $script:CloudProvider = ""
        $script:CloudTargets = @()
        return
    }
    if ([string]::IsNullOrWhiteSpace($controls.CloudLocalPath.Text)) {
        [System.Windows.Forms.MessageBox]::Show("Informe a pasta local sincronizada pela nuvem.", "Configuracao de nuvem", "OK", "Warning") | Out-Null
        return
    }
    $script:CloudProvider = $selectedProvider
    $script:CloudLocalPath = $controls.CloudLocalPath.Text.Trim()
    $script:CloudTargets = @([ordered]@{
        Id = ($selectedProvider.ToLowerInvariant() + "-loja")
        Nome = $selectedProvider
        Provider = $selectedProvider
        LocalPath = $script:CloudLocalPath
    })
}

function Show-ManualSetupForm {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Configurar backups manuais (opcional)"
    $form.Size = New-Object System.Drawing.Size(560, 420)
    $form.StartPosition = "CenterParent"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Pastas com backups manuais"
    $title.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $title.Location = New-Object System.Drawing.Point(24, 20)
    $title.AutoSize = $true
    $form.Controls.Add($title)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "Adicione uma pasta por origem. O monitor procura backups nas subpastas."
    $hint.Location = New-Object System.Drawing.Point(24, 54)
    $hint.AutoSize = $true
    $form.Controls.Add($hint)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Location = New-Object System.Drawing.Point(24, 88)
    $list.Size = New-Object System.Drawing.Size(496, 205)
    foreach ($entry in @($script:ManualBackupRoots)) {
        $path = if ($entry -is [string]) { [string]$entry } elseif ($entry.LocalPath) { [string]$entry.LocalPath } elseif ($entry.Path) { [string]$entry.Path } else { "" }
        if ($path) { [void]$list.Items.Add($path) }
    }
    $form.Controls.Add($list)

    $add = New-Object System.Windows.Forms.Button
    $add.Text = "Adicionar pasta..."
    $add.Location = New-Object System.Drawing.Point(24, 305)
    $add.Size = New-Object System.Drawing.Size(140, 32)
    $add.Add_Click({
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = "Selecione a pasta de backups manuais"
        if ($dialog.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK -and $dialog.SelectedPath) {
            if (-not @($list.Items | Where-Object { $_ -eq $dialog.SelectedPath }).Count) { [void]$list.Items.Add($dialog.SelectedPath) }
        }
    }.GetNewClosure())
    $form.Controls.Add($add)

    $remove = New-Object System.Windows.Forms.Button
    $remove.Text = "Remover selecionada"
    $remove.Location = New-Object System.Drawing.Point(174, 305)
    $remove.Size = New-Object System.Drawing.Size(160, 32)
    $remove.Add_Click({ if ($list.SelectedIndex -ge 0) { $list.Items.RemoveAt($list.SelectedIndex) } }.GetNewClosure())
    $form.Controls.Add($remove)

    $save = New-Object System.Windows.Forms.Button
    $save.Text = "Salvar"
    $save.Location = New-Object System.Drawing.Point(260, 350)
    $save.Size = New-Object System.Drawing.Size(120, 32)
    $save.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Controls.Add($save)
    $form.AcceptButton = $save
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = "Cancelar"
    $cancel.Location = New-Object System.Drawing.Point(390, 350)
    $cancel.Size = New-Object System.Drawing.Size(120, 32)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel)
    $form.CancelButton = $cancel

    if ($form.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:ManualBackupRoots = @($list.Items | ForEach-Object { [string]$_ })
    }
}

function Show-TerminalSetupForm {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Configurar terminais (opcional)"
    $form.Size = New-Object System.Drawing.Size(620, 540)
    $form.StartPosition = "CenterParent"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Pastas de backup dos terminais"
    $title.Font = New-Object System.Drawing.Font("Segoe UI", 14, [System.Drawing.FontStyle]::Bold)
    $title.Location = New-Object System.Drawing.Point(24, 20)
    $title.AutoSize = $true
    $form.Controls.Add($title)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "Informe um nome e o caminho compartilhado de cada terminal."
    $hint.Location = New-Object System.Drawing.Point(24, 54)
    $hint.AutoSize = $true
    $form.Controls.Add($hint)

    $nameLabel = New-Object System.Windows.Forms.Label
    $nameLabel.Text = "Nome"
    $nameLabel.Location = New-Object System.Drawing.Point(24, 92)
    $nameLabel.AutoSize = $true
    $form.Controls.Add($nameLabel)
    $nameInput = New-Object System.Windows.Forms.TextBox
    $nameInput.Location = New-Object System.Drawing.Point(150, 88)
    $nameInput.Size = New-Object System.Drawing.Size(430, 24)
    $form.Controls.Add($nameInput)

    $idLabel = New-Object System.Windows.Forms.Label
    $idLabel.Text = "Identificador (opcional)"
    $idLabel.Location = New-Object System.Drawing.Point(24, 128)
    $idLabel.AutoSize = $true
    $form.Controls.Add($idLabel)
    $idInput = New-Object System.Windows.Forms.TextBox
    $idInput.Location = New-Object System.Drawing.Point(150, 124)
    $idInput.Size = New-Object System.Drawing.Size(430, 24)
    $form.Controls.Add($idInput)

    $pathLabel = New-Object System.Windows.Forms.Label
    $pathLabel.Text = "Caminho"
    $pathLabel.Location = New-Object System.Drawing.Point(24, 164)
    $pathLabel.AutoSize = $true
    $form.Controls.Add($pathLabel)
    $pathInput = New-Object System.Windows.Forms.TextBox
    $pathInput.Location = New-Object System.Drawing.Point(150, 160)
    $pathInput.Size = New-Object System.Drawing.Size(330, 24)
    $form.Controls.Add($pathInput)
    $browse = New-Object System.Windows.Forms.Button
    $browse.Text = "Procurar..."
    $browse.Location = New-Object System.Drawing.Point(490, 158)
    $browse.Size = New-Object System.Drawing.Size(90, 28)
    $browse.Add_Click({
        $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
        $dialog.Description = "Selecione ou navegue até a pasta compartilhada do terminal"
        if ($dialog.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) { $pathInput.Text = $dialog.SelectedPath }
    }.GetNewClosure())
    $form.Controls.Add($browse)

    $list = New-Object System.Windows.Forms.ListBox
    $list.Location = New-Object System.Drawing.Point(24, 205)
    $list.Size = New-Object System.Drawing.Size(556, 220)
    $list.DisplayMember = "DisplayName"
    foreach ($terminal in @($script:Terminais)) {
        if ($terminal -and $terminal.Caminho) {
            [void]$list.Items.Add([PSCustomObject]@{ Id = [string]$terminal.Id; Nome = [string]$terminal.Nome; Caminho = [string]$terminal.Caminho; DisplayName = "$($terminal.Nome) ($($terminal.Id)) - $($terminal.Caminho)" })
        }
    }
    $form.Controls.Add($list)

    $add = New-Object System.Windows.Forms.Button
    $add.Text = "Adicionar terminal"
    $add.Location = New-Object System.Drawing.Point(24, 435)
    $add.Size = New-Object System.Drawing.Size(150, 32)
    $add.Add_Click({
        if ([string]::IsNullOrWhiteSpace($nameInput.Text) -or [string]::IsNullOrWhiteSpace($pathInput.Text)) {
            [System.Windows.Forms.MessageBox]::Show("Preencha o nome e o caminho do terminal.", "Terminal incompleto", "OK", "Warning") | Out-Null
            return
        }
        $terminalId = if ($idInput.Text.Trim()) { $idInput.Text.Trim() } else { ($nameInput.Text.Trim().ToLowerInvariant() -replace "[^a-z0-9._-]", "-") }
        [void]$list.Items.Add([PSCustomObject]@{ Id = $terminalId; Nome = $nameInput.Text.Trim(); Caminho = $pathInput.Text.Trim(); DisplayName = "$($nameInput.Text.Trim()) ($terminalId) - $($pathInput.Text.Trim())" })
        $nameInput.Clear(); $idInput.Clear(); $pathInput.Clear()
    }.GetNewClosure())
    $form.Controls.Add($add)
    $remove = New-Object System.Windows.Forms.Button
    $remove.Text = "Remover selecionado"
    $remove.Location = New-Object System.Drawing.Point(184, 435)
    $remove.Size = New-Object System.Drawing.Size(160, 32)
    $remove.Add_Click({ if ($list.SelectedIndex -ge 0) { $list.Items.RemoveAt($list.SelectedIndex) } }.GetNewClosure())
    $form.Controls.Add($remove)

    $save = New-Object System.Windows.Forms.Button
    $save.Text = "Salvar"
    $save.Location = New-Object System.Drawing.Point(330, 480)
    $save.Size = New-Object System.Drawing.Size(120, 32)
    $save.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Controls.Add($save)
    $form.AcceptButton = $save
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = "Cancelar"
    $cancel.Location = New-Object System.Drawing.Point(460, 480)
    $cancel.Size = New-Object System.Drawing.Size(120, 32)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel)
    $form.CancelButton = $cancel

    if ($form.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
        $script:Terminais = @($list.Items | ForEach-Object { [PSCustomObject]@{ Id = $_.Id; Nome = $_.Nome; Caminho = $_.Caminho } })
    }
}

function Show-SetupForm {
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing

    $form = New-Object System.Windows.Forms.Form
    $form.Text = "Instalar monitoramento de backups"
    $form.Size = New-Object System.Drawing.Size(560, 600)
    $form.StartPosition = "CenterScreen"
    $form.FormBorderStyle = "FixedDialog"
    $form.MaximizeBox = $false

    $title = New-Object System.Windows.Forms.Label
    $title.Text = "Configurar computador cliente"
    $title.Font = New-Object System.Drawing.Font("Segoe UI", 16, [System.Drawing.FontStyle]::Bold)
    $title.Location = New-Object System.Drawing.Point(24, 20)
    $title.AutoSize = $true
    $form.Controls.Add($title)

    $fields = @(
        @{ Key = "CentralApiUrl"; Label = "URL da API central"; Value = $CentralApiUrl; Secret = $false },
        @{ Key = "CentralApiToken"; Label = "Token central"; Value = $CentralApiToken; Secret = $true },
        @{ Key = "Cnpj"; Label = "CNPJ"; Value = $Cnpj; Secret = $false },
        @{ Key = "NomeLoja"; Label = "Nome da loja"; Value = $NomeLoja; Secret = $false },
        @{ Key = "Responsavel"; Label = "Responsavel"; Value = $Responsavel; Secret = $false }
    )
    $controls = @{}
    $top = 72
    foreach ($field in $fields) {
        $label = New-Object System.Windows.Forms.Label
        $label.Text = $field.Label
        $label.Location = New-Object System.Drawing.Point(24, $top)
        $label.AutoSize = $true
        $form.Controls.Add($label)

        $input = New-Object System.Windows.Forms.TextBox
        $input.Location = New-Object System.Drawing.Point(190, ($top - 4))
        $input.Size = New-Object System.Drawing.Size(330, 24)
        $input.Text = [string]$field.Value
        if ($field.Secret) { $input.UseSystemPasswordChar = $true }
        $form.Controls.Add($input)
        $controls[$field.Key] = $input
        $top += 54
    }

    $intervalLabel = New-Object System.Windows.Forms.Label
    $intervalLabel.Text = "Intervalo (minutos)"
    $intervalLabel.Location = New-Object System.Drawing.Point(24, $top)
    $intervalLabel.AutoSize = $true
    $form.Controls.Add($intervalLabel)
    $intervalInput = New-Object System.Windows.Forms.NumericUpDown
    $intervalInput.Location = New-Object System.Drawing.Point(190, ($top - 4))
    $intervalInput.Size = New-Object System.Drawing.Size(100, 24)
    $intervalInput.Minimum = 5
    $intervalInput.Maximum = 1440
    $intervalInput.Value = $IntervaloMinutos
    $form.Controls.Add($intervalInput)

    $cloudButton = New-Object System.Windows.Forms.Button
    $cloudButton.Text = "Nuvem (opcional)"
    $cloudButton.Location = New-Object System.Drawing.Point(24, ($top + 40))
    $cloudButton.Size = New-Object System.Drawing.Size(150, 30)
    $cloudButton.Add_Click({ Show-CloudSetupForm })
    $form.Controls.Add($cloudButton)

    $manualButton = New-Object System.Windows.Forms.Button
    $manualButton.Text = "Backup manual"
    $manualButton.Location = New-Object System.Drawing.Point(190, ($top + 40))
    $manualButton.Size = New-Object System.Drawing.Size(150, 30)
    $manualButton.Add_Click({ Show-ManualSetupForm })
    $form.Controls.Add($manualButton)

    $terminalButton = New-Object System.Windows.Forms.Button
    $terminalButton.Text = "Terminais"
    $terminalButton.Location = New-Object System.Drawing.Point(356, ($top + 40))
    $terminalButton.Size = New-Object System.Drawing.Size(150, 30)
    $terminalButton.Add_Click({ Show-TerminalSetupForm })
    $form.Controls.Add($terminalButton)

    $createTask = New-Object System.Windows.Forms.CheckBox
    $createTask.Text = "Criar tarefa agendada e executar agora"
    $createTask.Checked = -not $NaoCriarTarefa
    $createTask.Location = New-Object System.Drawing.Point(190, ($top + 80))
    $createTask.AutoSize = $true
    $form.Controls.Add($createTask)

    $install = New-Object System.Windows.Forms.Button
    $install.Text = "Instalar"
    $install.Location = New-Object System.Drawing.Point(190, ($top + 118))
    $install.Size = New-Object System.Drawing.Size(120, 34)
    $install.DialogResult = [System.Windows.Forms.DialogResult]::OK
    $form.Controls.Add($install)
    $form.AcceptButton = $install

    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = "Cancelar"
    $cancel.Location = New-Object System.Drawing.Point(320, ($top + 118))
    $cancel.Size = New-Object System.Drawing.Size(120, 34)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
    $form.Controls.Add($cancel)
    $form.CancelButton = $cancel

    if ($form.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return $false }
    if ([string]::IsNullOrWhiteSpace($controls.CentralApiUrl.Text) -or [string]::IsNullOrWhiteSpace($controls.CentralApiToken.Text)) {
        [System.Windows.Forms.MessageBox]::Show("URL da API e token sao obrigatorios.", "Dados incompletos", "OK", "Warning") | Out-Null
        return $false
    }
    $script:CentralApiUrl = $controls.CentralApiUrl.Text.Trim()
    $script:CentralApiToken = $controls.CentralApiToken.Text
    $script:Cnpj = $controls.Cnpj.Text.Trim()
    $script:NomeLoja = $controls.NomeLoja.Text.Trim()
    $script:Responsavel = $controls.Responsavel.Text.Trim()
    $script:IntervaloMinutos = [int]$intervalInput.Value
    $script:NaoCriarTarefa = -not $createTask.Checked
    return $true
}

function Test-IsAdministrator {
    $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [System.Security.Principal.WindowsPrincipal]::new($identity)
    return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Restart-InstallerElevated {
    $scriptPath = $MyInvocation.MyCommand.Path
    if (-not $scriptPath) { $scriptPath = (Join-Path $scriptRoot "instalar_monitor_cliente.ps1") }

    $argumentList = @("-NoProfile", "-ExecutionPolicy", "Bypass", "-File", ('"{0}"' -f $scriptPath))
    if ($Interface -or [string]::IsNullOrWhiteSpace($CentralApiUrl)) { $argumentList += "-Interface" }
    if ($CentralApiUrl) { $argumentList += "-CentralApiUrl"; $argumentList += ('"{0}"' -f $CentralApiUrl) }
    if ($CentralApiToken) { $argumentList += "-CentralApiToken"; $argumentList += ('"{0}"' -f $CentralApiToken) }
    if ($Cnpj) { $argumentList += "-Cnpj"; $argumentList += ('"{0}"' -f $Cnpj) }
    if ($NomeLoja) { $argumentList += "-NomeLoja"; $argumentList += ('"{0}"' -f $NomeLoja) }
    if ($Responsavel) { $argumentList += "-Responsavel"; $argumentList += ('"{0}"' -f $Responsavel) }
    if ($SubgrupoId) { $argumentList += "-SubgrupoId"; $argumentList += ('"{0}"' -f $SubgrupoId) }
    if ($SubgrupoNome) { $argumentList += "-SubgrupoNome"; $argumentList += ('"{0}"' -f $SubgrupoNome) }
    $argumentList += "-IntervaloMinutos"; $argumentList += [string]$IntervaloMinutos

    Start-Process -FilePath (Get-Command powershell.exe).Source -ArgumentList $argumentList -Verb RunAs -Wait | Out-Null
    exit
}

if (-not $NaoCriarTarefa -and -not (Test-IsAdministrator)) {
    Restart-InstallerElevated
}

if ($Interface -or [string]::IsNullOrWhiteSpace($CentralApiUrl)) {
    if (-not (Show-SetupForm)) { exit 0 }
}

if (-not $CloudTargets -and $CloudProvider -and $CloudProvider -ne "Nenhuma") {
    $CloudTargets = @([ordered]@{
        Id = ($CloudProvider.ToLowerInvariant() + "-loja")
        Nome = $CloudProvider
        Provider = $CloudProvider
        LocalPath = $CloudLocalPath
    })
}
if (-not $CloudTargets) { $CloudTargets = @() }

if (Test-Path -LiteralPath $destinationFile -PathType Leaf) {
    $candidate = (Get-Content -LiteralPath $destinationFile -Raw).Trim()
    if ($candidate -and (Test-Path -LiteralPath $candidate -PathType Container)) {
        $backupRoot = $candidate
    }
}

if (-not (Test-Path -LiteralPath $monitorScript -PathType Leaf)) {
    throw "monitorar_backups.ps1 nao encontrado em $scriptRoot"
}

if (-not (Test-Path -LiteralPath $updaterScript -PathType Leaf)) {
    throw "atualizar_monitor_cliente.ps1 nao encontrado em $scriptRoot"
}

$config = [ordered]@{
    ConfigVersion = 2
    ClientId = $clientId
    ClientName = $resolvedClientName
    Cnpj = $Cnpj
    NomeLoja = if ($NomeLoja) { $NomeLoja } else { $resolvedClientName }
    Responsavel = $Responsavel
    SubgrupoId = if ($SubgrupoId) { $SubgrupoId } else { $clientId }
    SubgrupoNome = if ($SubgrupoNome) { $SubgrupoNome } else { if ($NomeLoja) { $NomeLoja } else { $resolvedClientName } }
    Terminais = @($Terminais)
    CloudTargets = @($CloudTargets)
    CentralApiUrl = $CentralApiUrl.TrimEnd("/")
    CentralApiToken = $CentralApiToken
    InovaFarmaRoot = $inovaRoot
    ServiceBackupRoot = (Join-Path $inovaRoot "BACKUP")
    ManualBackupRoots = @($ManualBackupRoots)
    BackupRoot = ""
    BackupNamePattern = "INOVAFARMA*"
    MaxAgeHours = 24
    ValidateSqlBackups = $true
    SqlServer = ".\SQL2016"
    SevenZipPath = $sevenZipPath
    ReplicationPaths = @()
    ReportDirectory = (Join-Path $env:ProgramData "InovaFarma\MonitoramentoBackup")
}

$config | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $configPath -Encoding UTF8
Write-Output "Configuracao gerada: $configPath"
Write-Output "Cliente: $resolvedClientName ($clientId)"
Write-Output "Destino detectado: $(if ($backupRoot) { $backupRoot } else { 'sera lido pelo monitor' })"
Write-Output "Central: $CentralApiUrl"

if (-not $NaoCriarTarefa) {
    if (-not (Test-IsAdministrator)) {
        throw "Acesso negado: execute o instalador em um PowerShell como Administrador ou aceite a elevação UAC."
    }

    $monitorTaskName = "Monitoramento Backup InovaFarma"
    $monitorTaskArguments = "-NoProfile -ExecutionPolicy Bypass -File `"$monitorScript`""
    $monitorAction = New-ScheduledTaskAction -Execute $powershellPath -Argument $monitorTaskArguments
    $monitorTrigger = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes $IntervaloMinutos)
    $principal = New-ScheduledTaskPrincipal -UserId "SYSTEM" -LogonType ServiceAccount -RunLevel Highest

    try {
        Register-ScheduledTask -TaskName $monitorTaskName -Action $monitorAction -Trigger $monitorTrigger -Principal $principal -Force | Out-Null

        $updateTaskName = "Atualizar Configuracao Monitoramento InovaFarma"
        $updateTaskArguments = "-NoProfile -ExecutionPolicy Bypass -File `"$updaterScript`""
        $updateAction = New-ScheduledTaskAction -Execute $powershellPath -Argument $updateTaskArguments
        $updateTrigger = New-ScheduledTaskTrigger -AtStartup
        Register-ScheduledTask -TaskName $updateTaskName -Action $updateAction -Trigger $updateTrigger -Principal $principal -Force | Out-Null

        Write-Output "Tarefa agendada: $monitorTaskName (a cada $IntervaloMinutos minuto(s))"
        Write-Output "Tarefa agendada: $updateTaskName (ao iniciar; no maximo uma vez por dia)"
    } catch {
        throw "Nao foi possivel criar as tarefas agendadas. Execute como Administrador e confirme a elevacao UAC. Detalhe: $($_.Exception.Message)"
    }
}

& $powershellPath -NoProfile -ExecutionPolicy Bypass -File $monitorScript
