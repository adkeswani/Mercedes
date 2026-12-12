Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
. (Join-Path $repoRoot 'scripts\lib\stage-validation-browser.ps1')
. (Join-Path $repoRoot 'scripts\lib\browser-automation.ps1')

$passed = 0

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
    $script:passed++
}

$browserSmokeSource = Get-Content -Raw -LiteralPath (
    Join-Path $repoRoot 'stage5\tool\run-browser-login-smoke.ps1'
)
Assert-True `
    -Condition $browserSmokeSource.Contains("'-d', 'web-server'") `
    -Message 'Integration tests must serve the app without launching a second Chrome execution.'
Assert-True `
    -Condition (-not $browserSmokeSource.Contains("'-d', 'chrome'")) `
    -Message 'Resident Chrome would execute the test in parallel with WebDriver.'
Assert-True `
    -Condition $browserSmokeSource.Contains(
        'materializationKey = @{ nullValue = $null }'
    ) `
    -Message 'Browser fixture omitted the canonical materialization key.'

$fixtureTokens = $null
$fixtureErrors = $null
$fixtureAst = [System.Management.Automation.Language.Parser]::ParseInput(
    $browserSmokeSource, [ref]$fixtureTokens, [ref]$fixtureErrors
)
$exerciseVersionAst = $fixtureAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.HashtableAst] -and
        @($node.KeyValuePairs | Where-Object {
            $_.Item1.Extent.Text -in @('versionNumber', 'storageFormat', 'blocks', 'slots')
        }).Count -eq 4
}, $true)
Assert-True -Condition ($null -ne $exerciseVersionAst) `
    -Message 'Exercise-types version fixture was not found.'
$seedTimestamp = '2026-12-06T12:00:00Z'
$exerciseTemplateId = 'press'
$timedExerciseTemplateId = 'hold'
$climbingExerciseTemplateId = 'boulder'
$amrapExerciseTemplateId = 'rounds'
$exerciseVersion = & ([scriptblock]::Create($exerciseVersionAst.Extent.Text))
$blocks = $exerciseVersion.blocks.arrayValue.values
$slots = $exerciseVersion.slots.arrayValue.values
Assert-True -Condition (
    $exerciseVersion.publishState.stringValue -eq 'published' -and
    [int]$exerciseVersion.blockCount.integerValue -eq $blocks.Count -and
    [int]$exerciseVersion.slotCount.integerValue -eq $slots.Count
) -Message 'Exercise-types fixture must use the canonical published typed-version header.'
for ($i = 0; $i -lt $slots.Count; $i++) {
    $slot = $slots[$i].mapValue.fields
    $block = $blocks[[int]$slot.blockSortOrder.integerValue].mapValue.fields
    Assert-True -Condition (
        [int]$slot.slotOrder.integerValue -eq $i -and
        $slot.blockId.stringValue -eq $block.blockId.stringValue -and
        $slot.slotId.stringValue -eq $exerciseVersion.slotIds.arrayValue.values[$i].stringValue -and
        $block.blockId.stringValue -eq $exerciseVersion.blockIds.arrayValue.values[$i].stringValue
    ) -Message 'Exercise-types pins must resolve to their declared blocks for per-set rule validation.'
}
$historyAssignment = $fixtureAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.AssignmentStatementAst] -and
        $node.Left.Extent.Text -eq '$historyDate'
}, $true)
Assert-True `
    -Condition ($null -ne $historyAssignment) `
    -Message 'Browser history fixture date assignment was not found.'
$historyExpression = [scriptblock]::Create($historyAssignment.Right.Extent.Text)
foreach ($today in @(
    [DateTime]::new(2026, 11, 7, 12, 0, 0),
    [DateTime]::new(2026, 11, 2, 0, 0, 0),
    [DateTime]::new(2026, 3, 9, 12, 0, 0)
)) {
    $historyDay = [DateTime]::ParseExact(
        (& $historyExpression), 'yyyy-MM-dd',
        [Globalization.CultureInfo]::InvariantCulture
    )
    Assert-True `
        -Condition (
            $historyDay -gt $today.AddDays(-7) -and
            $historyDay -lt $today.Date
        ) `
        -Message 'Completed fixture must remain past-dated inside the athlete activity window.'
}

. (Join-Path $repoRoot 'stage5\tool\seed-climbing-browser-fixtures.ps1')
. (Join-Path $repoRoot 'stage5\tool\seed-progress-browser-fixtures.ps1')
$progressWrites = @(Get-ProgressBrowserFixtureWrites `
    -ProjectId 'demo-progress' -TrainerId 'trainer' -AthleteId 'athlete' `
    -ProgramId 'program' -ExerciseId 'climb' `
    -Today ([DateTime]::new(2026, 11, 7, 14, 0, 0)))
Assert-True -Condition ($progressWrites.Count -lt 500) `
    -Message 'Progress fixture must fit in one Firestore commit.'
$pageWrites = @($progressWrites | Where-Object {
    $_.update.name -match '/workoutInstances/browser-progress-page-\d{3}$'
})
Assert-True -Condition ($pageWrites.Count -eq 105) `
    -Message 'Progress pagination fixture must exceed the 100-document page size.'
Assert-True -Condition (@($pageWrites | ForEach-Object {
    $_.update.fields.completedAt.timestampValue
} | Select-Object -Unique).Count -eq 1) `
    -Message 'Progress cursor coverage requires timestamp ties across pages.'
$progressCompletions = @($progressWrites | Where-Object {
    $_.update.name -match '/workoutInstances/browser-progress-(1|10|35|200)$'
})
Assert-True -Condition ($progressCompletions.Count -eq 4) `
    -Message 'Progress ranges require distinct week, fortnight, month, and year fixtures.'
Assert-True -Condition (@($progressCompletions | Where-Object {
    $_.update.fields.programVersion.integerValue -eq '1' -and
    $_.update.fields.programId.stringValue -eq 'program'
}).Count -eq 2) -Message 'Program partial selection requires two contributing workouts.'
Assert-True -Condition (@($progressCompletions | Where-Object {
    $_.update.fields.programVersion.integerValue -eq '0'
}).Count -eq 1) -Message 'Ad-hoc program containers must remain independent.'
Assert-True -Condition (@($progressCompletions | Where-Object {
    $_.update.fields.programId.stringValue -eq 'browser-progress-second-program'
}).Count -eq 1) -Message 'Cross-program selection needs a separate source program.'
$progressFixtureGate = $fixtureAst.Find({
    param($node)
    $node -is [System.Management.Automation.Language.IfStatementAst] -and
        $node.Clauses[0].Item1.Extent.Text -eq
            "`$TestTarget -match '(climbing|rpe)_progress_canary_test\.dart$'"
}, $true)
Assert-True -Condition ($null -ne $progressFixtureGate) `
    -Message 'Progress fixtures must remain scoped to climbing and RPE scenarios.'
$progressFixtureCondition = [scriptblock]::Create(
    $progressFixtureGate.Clauses[0].Item1.Extent.Text
)
foreach ($scenario in @(
    @{ target = 'climbing_progress_canary_test.dart'; seedsProgress = $true },
    @{ target = 'rpe_progress_canary_test.dart'; seedsProgress = $true },
    @{ target = 'activity_progress_canary_test.dart'; seedsProgress = $false },
    @{ target = 'program_assignment_canary_test.dart'; seedsProgress = $false },
    @{ target = 'workout_recovery_canary_test.dart'; seedsProgress = $false },
    @{ target = 'workspace_surfaces_canary_test.dart'; seedsProgress = $false }
)) {
    $TestTarget = "integration_test\$($scenario.target)"
    Assert-True -Condition (
        (& $progressFixtureCondition) -eq $scenario.seedsProgress
    ) -Message "Progress fixture isolation failed for $TestTarget."
}

$exerciseWrites = @(Get-ExerciseProgressBrowserFixtureWrites `
    -ProjectId 'demo-progress' -TrainerId 'trainer' -AthleteId 'athlete' `
    -ProgramId 'program' -ProgramInstanceId 'program-instance' `
    -WorkoutId 'workout' -ExerciseId 'press' -TimedExerciseId 'hold' `
    -AmrapExerciseId 'rounds' -Today ([DateTime]::new(2026, 11, 7)))
$exerciseCompletions = @($exerciseWrites | Where-Object {
    $_.update.name -match '/workoutInstances/browser-exercise-progress-\d+$'
})
Assert-True -Condition ($exerciseCompletions.Count -eq 2) `
    -Message 'Exercise charts require two historical completions plus the newly recorded workout.'
foreach ($completion in $exerciseCompletions) {
    Assert-True -Condition (
        $completion.update.fields.athleteId.stringValue -eq 'athlete' -and
        $completion.update.fields.workoutTemplateId.stringValue -eq 'workout' -and
        $completion.update.fields.workoutTemplateVersion.integerValue -eq '1'
    ) -Message 'Historical recordings must contribute to the same athlete and pinned workout source.'
}
$exerciseResults = @($exerciseWrites | Where-Object {
    $_.update.name -match '/slotResults/slot-standard$'
})
Assert-True -Condition (@($exerciseResults | ForEach-Object {
    $_.update.fields.weight.integerValue
} | Select-Object -Unique).Count -eq 2) `
    -Message 'Exercise chart fixtures need distinct numeric loads, not duplicate prescriptions.'
Assert-True -Condition (@($exerciseResults | ForEach-Object {
    $_.update.fields.reps.integerValue
} | Select-Object -Unique).Count -eq 2) `
    -Message 'Exercise chart fixtures need distinct numeric rep recordings.'

$functionalOutput = @'
BROWSER_TEST_STEP_START|identity=athlete|file=integration_test%2Frecovery.dart|condition=draft%20saved|route=%2Fathlete%2Fworkouts%2Fone|elapsedMs=0|artifact=C%3A%5Cartifacts
'@
$progress = Get-BrowserTestProgress -Output $functionalOutput
Assert-True `
    -Condition ($progress.Identity -eq 'athlete') `
    -Message 'Progress identity was not parsed.'
Assert-True `
    -Condition ($progress.Condition -eq 'draft saved') `
    -Message 'Progress condition was not decoded.'
Assert-True `
    -Condition (Test-BrowserScenarioStarted -Output $functionalOutput) `
    -Message 'Structured progress did not start the scenario clock.'
Assert-True `
    -Condition (Test-BrowserScenarioStarted `
        -Output '00:00 +0: recovery scenario') `
    -Message 'Flutter test output did not start the scenario clock.'
Assert-True `
    -Condition (-not (Test-BrowserScenarioStarted `
        -Output 'Building application for the web...')) `
    -Message 'Compilation output must not start the scenario clock.'
Assert-True `
    -Condition (-not (Test-ScreenshotHandshakeRetryEligible `
        -Output $functionalOutput `
        -Identity 'athlete')) `
    -Message 'A functional timeout must not be retried.'

$screenshotOutput =
    "BROWSER_SMOKE_ASSERTIONS_PASSED:athlete`n" +
    'waiting for screenshot response'
Assert-True `
    -Condition (Test-ScreenshotHandshakeRetryEligible `
        -Output $screenshotOutput `
        -Identity 'athlete') `
    -Message 'The post-assertion screenshot handshake should be retryable.'
Assert-True `
    -Condition (-not (Test-ScreenshotHandshakeRetryEligible `
        -Output "$screenshotOutput`nAll tests passed." `
        -Identity 'athlete')) `
    -Message 'A completed test must not be classified for retry.'

$diagnostic = Format-BrowserScenarioTimeout `
    -Identity 'athlete' `
    -TestFile 'integration_test/recovery.dart' `
    -ArtifactPath 'C:\artifacts' `
    -Progress $progress `
    -TimeoutSeconds 90
foreach ($expected in @(
        'athlete',
        'integration_test/recovery.dart',
        '/athlete/workouts/one',
        'draft saved',
        'C:\artifacts',
        '90 seconds'
    )) {
    Assert-True `
        -Condition $diagnostic.Contains($expected) `
        -Message "Timeout diagnostic omitted: $expected"
}

$chromeFlags = @(Get-FocusIndependentChromeFlags -ChromeFlags @(
        '--headless=new',
        '--disable-renderer-backgrounding=false',
        '--window-size=1280,800'
    ))
foreach ($requiredFlag in @(
        '--disable-background-timer-throttling',
        '--disable-backgrounding-occluded-windows'
    )) {
    Assert-True `
        -Condition ($chromeFlags -contains $requiredFlag) `
        -Message "Chrome automation flag was omitted: $requiredFlag"
}
Assert-True `
    -Condition ($chromeFlags -contains '--disable-renderer-backgrounding=false') `
    -Message 'An explicit Chrome flag value was overridden.'
Assert-True `
    -Condition (
        @($chromeFlags | Where-Object {
                $_ -like '--disable-renderer-backgrounding*'
            }).Count -eq 1
    ) `
    -Message 'A caller-provided Chrome flag was duplicated.'
Assert-True `
    -Condition ($chromeFlags[0] -eq '--headless=new') `
    -Message 'Existing Chrome flag order was not preserved.'

$flutterDriveFlags = @(Get-FlutterDriveChromeFlagArguments)
foreach ($requiredFlag in @(
        '--disable-background-timer-throttling',
        '--disable-renderer-backgrounding',
        '--disable-backgrounding-occluded-windows'
    )) {
    Assert-True `
        -Condition (
            $flutterDriveFlags -contains "--web-browser-flag=$requiredFlag"
        ) `
        -Message "Flutter drive did not receive Chrome flag: $requiredFlag"
}

$tempRoot = Join-Path $env:TEMP (
    'stage-validation-browser-test-' + [Guid]::NewGuid().ToString('N')
)
New-Item -ItemType Directory -Path $tempRoot | Out-Null
$childScript = Join-Path $tempRoot 'spawn-child.ps1'
$childPidPath = Join-Path $tempRoot 'child.pid'
$parent = $null
$unrelated = $null
$ownedChildId = $null
$job = $null
try {
    @'
param([string]$ChildPidPath)
$child = Start-Process powershell `
    -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 60' `
    -WindowStyle Hidden `
    -PassThru
Set-Content -LiteralPath $ChildPidPath -Value $child.Id
Start-Sleep -Seconds 60
'@ | Set-Content -LiteralPath $childScript

    $unrelated = Start-Process powershell `
        -ArgumentList '-NoProfile', '-Command', 'Start-Sleep -Seconds 60' `
        -WindowStyle Hidden `
        -PassThru
    $parent = Start-Process powershell `
        -ArgumentList @(
            '-NoProfile',
            '-File',
            "`"$childScript`"",
            '-ChildPidPath',
            "`"$childPidPath`""
        ) `
        -WindowStyle Hidden `
        -PassThru
    $job = [StageValidationProcessJob]::new()
    $job.Add($parent)

    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while (
        -not (Test-Path -LiteralPath $childPidPath) -and
        [DateTime]::UtcNow -lt $deadline
    ) {
        Start-Sleep -Milliseconds 100
    }
    Assert-True `
        -Condition (Test-Path -LiteralPath $childPidPath) `
        -Message 'Owned child process did not report its PID.'
    $ownedChildId = [int](Get-Content -LiteralPath $childPidPath)

    $job.Dispose()
    $job = $null
    Start-Sleep -Seconds 1

    Assert-True `
        -Condition (-not (Get-Process -Id $parent.Id -ErrorAction SilentlyContinue)) `
        -Message 'Closing the job did not terminate its exact parent PID.'
    Assert-True `
        -Condition (-not (Get-Process `
            -Id $ownedChildId `
            -ErrorAction SilentlyContinue)) `
        -Message 'Closing the job did not terminate its owned child PID.'
    Assert-True `
        -Condition ([bool](Get-Process `
            -Id $unrelated.Id `
            -ErrorAction SilentlyContinue)) `
        -Message 'Job cleanup terminated an unrelated process.'
}
finally {
    if ($job) {
        $job.Dispose()
    }
    foreach ($processId in @(
            if ($parent) { $parent.Id }
            if ($ownedChildId) { $ownedChildId }
            if ($unrelated) { $unrelated.Id }
        )) {
        if (Get-Process -Id $processId -ErrorAction SilentlyContinue) {
            Stop-Process -Id $processId -Force -ErrorAction SilentlyContinue
        }
    }
    Remove-Item -LiteralPath $tempRoot -Recurse -Force
}

Write-Host "$passed stage validation browser harness assertions passed."
