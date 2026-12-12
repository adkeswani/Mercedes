param(
    [switch]$InsideEmulators,
    [switch]$SkipPubGet,
    [string]$ChromeDriverPath,
    [string]$TestTarget = $env:BROWSER_SMOKE_TEST_TARGET,
    [string]$StartGateName = $env:BROWSER_SMOKE_START_GATE,
    [ValidateSet('trainer', 'athlete')]
    [string]$Identity = 'trainer'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($StartGateName) {
    $startGate = [Threading.EventWaitHandle]::OpenExisting($StartGateName)
    try {
        if (-not $startGate.WaitOne(30000)) {
            throw 'Timed out waiting for the stage validation start gate.'
        }
    }
    finally {
        $startGate.Dispose()
    }
}

$projectId = 'mercedes-app-11ce2'
$stagePath = Split-Path -Parent $PSScriptRoot
$repoRoot = Split-Path -Parent $stagePath
$stageName = Split-Path -Leaf $stagePath
. (Join-Path $repoRoot 'scripts\lib\chromedriver.ps1')
. (Join-Path $repoRoot 'scripts\lib\browser-automation.ps1')
$ChromeDriverPath = Resolve-CompatibleChromeDriver `
    -ChromeDriverPath $ChromeDriverPath
$env:CHROMEDRIVER_PATH = $ChromeDriverPath
$artifactRoot = Join-Path $stagePath 'test-artifacts'
$artifactPath = Join-Path $artifactRoot 'browser-login'
if ($env:BROWSER_SMOKE_ARTIFACT_DIR_OVERRIDE) {
    $resolvedArtifactRoot = [IO.Path]::GetFullPath($artifactRoot)
    $resolvedArtifactPath = [IO.Path]::GetFullPath(
        $env:BROWSER_SMOKE_ARTIFACT_DIR_OVERRIDE
    )
    if (-not $resolvedArtifactPath.StartsWith(
            "$resolvedArtifactRoot\",
            [StringComparison]::OrdinalIgnoreCase
        )) {
        throw "Artifact directory must be inside $resolvedArtifactRoot."
    }
    $artifactPath = $resolvedArtifactPath
}
$identities = @{
    trainer = [ordered]@{
        Role = 'trainer'
        Email = 'browser-smoke-trainer@mercedes.test'
        Password = 'BrowserSmokeTrainer123!'
        DisplayName = 'Browser Smoke Trainer'
        Username = 'browser_smoke_trainer'
    }
    athlete = [ordered]@{
        Role = 'athlete'
        Email = 'browser-smoke-athlete@mercedes.test'
        Password = 'BrowserSmokeAthlete123!'
        DisplayName = 'Browser Smoke Athlete'
        Username = 'browser_smoke_athlete'
    }
}

if (-not $InsideEmulators) {
    $env:BROWSER_SMOKE_TEST_TARGET = $TestTarget

    Push-Location $repoRoot
    try {
        & npm --prefix functions run build
        if ($LASTEXITCODE -ne 0) {
            throw 'Browser validation Functions build failed.'
        }
        $innerCommand = 'powershell -NoProfile -ExecutionPolicy Bypass ' +
            "-File `"$stageName\tool\run-browser-login-smoke.ps1`" " +
            "-InsideEmulators -Identity $Identity"
        if ($SkipPubGet) {
            $innerCommand += ' -SkipPubGet'
        }
        & firebase emulators:exec `
            --only auth,firestore,functions `
            --project $projectId `
            $innerCommand
        if ($LASTEXITCODE -ne 0) {
            throw 'Browser login smoke test failed.'
        }
    }
    finally {
        Pop-Location
    }

    exit 0
}

function New-BrowserSmokeIdentity {
    param([System.Collections.IDictionary]$Config)

    $authBody = @{
        email = $Config.Email
        password = $Config.Password
        returnSecureToken = $true
    } | ConvertTo-Json
    $authUri = 'http://127.0.0.1:9099/identitytoolkit.googleapis.com/' +
        'v1/accounts:signUp?key=local-emulator'
    $authUser = Invoke-RestMethod `
        -Method Post `
        -Uri $authUri `
        -ContentType 'application/json' `
        -Body $authBody
    $uid = $authUser.localId
    $timestamp = (Get-Date).ToUniversalTime().ToString('o')

    $profileBody = @{
        fields = @{
            uid = @{ stringValue = $uid }
            displayName = @{ stringValue = $Config.DisplayName }
            email = @{ stringValue = $Config.Email }
            username = @{ stringValue = $Config.Username }
            discoverable = @{ booleanValue = $false }
            createdAt = @{ timestampValue = $timestamp }
            createdBy = @{ stringValue = $uid }
            updatedAt = @{ timestampValue = $timestamp }
            updatedBy = @{ stringValue = $uid }
        }

    } | ConvertTo-Json -Depth 5
    $profileUri = "http://127.0.0.1:8080/v1/projects/$projectId/" +
        "databases/(default)/documents/users/$uid"
    Invoke-RestMethod `
        -Method Patch `
        -Uri $profileUri `
        -Headers @{ Authorization = "Bearer $($authUser.idToken)" } `
        -ContentType 'application/json' `
        -Body $profileBody | Out-Null

    # Also create the `usernames/{canonical}` reservation doc that
    # UserProfileRepository.getUserByUsername() looks up; claimUsername()
    # writes both docs together in the real app, so the seed must mirror it.
    $canonicalUsername = $Config.Username.Trim().ToLowerInvariant()
    $usernameReservationBody = @{
        fields = @{
            uid = @{ stringValue = $uid }
        }
    } | ConvertTo-Json -Depth 5
    $usernameReservationUri = "http://127.0.0.1:8080/v1/projects/$projectId/" +
        "databases/(default)/documents/usernames/$canonicalUsername"
    Invoke-RestMethod `
        -Method Patch `
        -Uri $usernameReservationUri `
        -Headers @{ Authorization = "Bearer $($authUser.idToken)" } `
        -ContentType 'application/json' `
        -Body $usernameReservationBody | Out-Null

    return [pscustomobject]@{
        Role = $Config.Role
        Email = $Config.Email
        Password = $Config.Password
        Uid = $uid
        IdToken = $authUser.idToken
    }
}

function Get-FreeTcpPort {
    $listener = [Net.Sockets.TcpListener]::new(
        [Net.IPAddress]::Loopback,
        0
    )
    try {
        $listener.Start()
        return ([Net.IPEndPoint]$listener.LocalEndpoint).Port
    }
    finally {
        $listener.Stop()
    }
}

$trainer = New-BrowserSmokeIdentity -Config $identities.trainer
$athlete = New-BrowserSmokeIdentity -Config $identities.athlete
$relationshipId = "$($trainer.Uid)_$($athlete.Uid)"
$relationshipBody = @{
    writes = @(
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "trainerClientRelationships/$relationshipId"
                fields = @{
                    trainerId = @{ stringValue = $trainer.Uid }
                    athleteId = @{ stringValue = $athlete.Uid }
                    status = @{ stringValue = 'active' }
                    endedAt = @{ nullValue = $null }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
            updateTransforms = @(
                @{
                    fieldPath = 'startedAt'
                    setToServerValue = 'REQUEST_TIME'
                },
                @{
                    fieldPath = 'createdAt'
                    setToServerValue = 'REQUEST_TIME'
                },
                @{
                    fieldPath = 'updatedAt'
                    setToServerValue = 'REQUEST_TIME'
                }
            )
        }
    )
} | ConvertTo-Json -Depth 8
$commitUri = "http://127.0.0.1:8080/v1/projects/$projectId/" +
    'databases/(default)/documents:commit'
Invoke-RestMethod `
    -Method Post `
    -Uri $commitUri `
    -Headers @{ Authorization = "Bearer $($trainer.IdToken)" } `
    -ContentType 'application/json' `
    -Body $relationshipBody | Out-Null

$today = Get-Date
$calendarDate = $today.ToString('yyyy-MM-dd')
$historyDate = $today.AddDays(-1).ToString('yyyy-MM-dd')
$exerciseTypesDate = $today.AddDays(14).ToString('yyyy-MM-dd')
$calendarTimestamp = [DateTime]::ParseExact(
    $calendarDate,
    'yyyy-MM-dd',
    [Globalization.CultureInfo]::InvariantCulture
).ToUniversalTime().ToString('o')
$historyTimestamp = [DateTime]::ParseExact(
    $historyDate,
    'yyyy-MM-dd',
    [Globalization.CultureInfo]::InvariantCulture
).ToUniversalTime().ToString('o')
$exerciseTypesTimestamp = [DateTime]::ParseExact(
    $exerciseTypesDate,
    'yyyy-MM-dd',
    [Globalization.CultureInfo]::InvariantCulture
).ToUniversalTime().ToString('o')
$commentTimestamp = [DateTime]::Parse($historyTimestamp).
    AddMinutes(1).ToUniversalTime().ToString('o')
$reactionTimestamp = [DateTime]::Parse($historyTimestamp).
    AddMinutes(2).ToUniversalTime().ToString('o')
$seedTimestamp = $today.ToUniversalTime().ToString('o')
$programId = 'browser-athlete-program'
$programInstanceId = 'browser-athlete-program-instance'
$exerciseTemplateId = 'browser-trainer-exercise'
$calendarTemplateId = 'browser-calendar-workout'
$historyTemplateId = 'browser-history-workout'
$timedExerciseTemplateId = 'browser-timed-exercise'
$climbingExerciseTemplateId = 'browser-climbing-exercise'
$amrapExerciseTemplateId = 'browser-amrap-exercise'
$exerciseTypesTemplateId = 'browser-exercise-types-workout'
$exerciseFolderId = 'browser-exercise-folder'
$workoutFolderId = 'browser-workout-folder'
$programFolderId = 'browser-program-folder'
$discussionThreadId = 'browser-history-workout'
$discussionMessageId = 'browser-workout-discussion-message'
$celebrate = [char]::ConvertFromUtf32(0x1F389)
$workspaceSeedBody = @{
    writes = @(
        @(
            @('exercise', $exerciseFolderId, 'Browser exercises'),
            @('workout', $workoutFolderId, 'Browser workouts'),
            @('program', $programFolderId, 'Browser programs')
        ) | ForEach-Object {
            @{
                update = @{
                    name = "projects/$projectId/databases/(default)/documents/" +
                        "programFolders/$($_[1])"
                    fields = @{
                        ownerId = @{ stringValue = $trainer.Uid }
                        itemType = @{ stringValue = $_[0] }
                        name = @{ stringValue = $_[2] }
                        createdBy = @{ stringValue = $trainer.Uid }
                        createdAt = @{ timestampValue = $seedTimestamp }
                        updatedBy = @{ stringValue = $trainer.Uid }
                        updatedAt = @{ timestampValue = $seedTimestamp }
                        deletedAt = @{ nullValue = $null }
                        deletedBy = @{ nullValue = $null }
                    }
                }
            }
        }
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$exerciseTemplateId"
                fields = @{
                    ownerId = @{ stringValue = $trainer.Uid }
                    currentVersion = @{ integerValue = '1' }
                    tags = @{
                        arrayValue = @{
                            values = @(@{ stringValue = 'Strength' })
                        }
                    }
                    folderId = @{ stringValue = $exerciseFolderId }
                    provenance = @{ nullValue = $null }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$exerciseTemplateId/" +
                    'exerciseVersions/1'
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    name = @{ stringValue = 'Browser Trainer Exercise' }
                    description = @{
                        stringValue = 'Deterministic trainer exercise'
                    }
                    instructions = @{ stringValue = 'Controlled smoke movement' }
                    videoUrl = @{ nullValue = $null }
                    mediaUrls = @{ arrayValue = @{} }
                    exerciseType = @{ stringValue = 'strength' }
                    measurementConfiguration = @{
                        mapValue = @{
                            fields = @{
                                primary = @{ stringValue = 'repetitions' }
                                secondary = @{ arrayValue = @{} }
                            }
                        }
                    }
                    gradingConfiguration = @{ nullValue = $null }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    publishedBy = @{ stringValue = $trainer.Uid }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "programs/$programId"
                fields = @{
                    name = @{ stringValue = 'Browser Athlete Program' }
                    description = @{
                        stringValue = 'Deterministic athlete workspace program'
                    }
                    ownerId = @{ stringValue = $trainer.Uid }
                    type = @{ stringValue = 'assignable' }
                    status = @{ stringValue = 'published' }
                    currentVersion = @{ integerValue = '1' }
                    tags = @{
                        arrayValue = @{
                            values = @(
                                @{ stringValue = 'Client' },
                                @{ stringValue = 'Strength' }
                            )
                        }
                    }
                    folderId = @{ stringValue = $programFolderId }
                    clientAthleteId = @{ stringValue = $athlete.Uid }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "programs/$programId/programVersions/1"
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    entries = @{
                        arrayValue = @{
                            values = @(
                                @{
                                    mapValue = @{
                                        fields = @{
                                            entryId = @{
                                                stringValue = $calendarTemplateId
                                            }
                                            workoutTemplateId = @{
                                                stringValue = $calendarTemplateId
                                            }
                                            workoutTemplateVersion = @{
                                                integerValue = '1'
                                            }
                                            dayOffset = @{ integerValue = '0' }
                                            sortOrder = @{ integerValue = '0' }
                                            workoutName = @{
                                                stringValue = 'Browser Calendar Workout'
                                            }
                                        }
                                    }
                                }
                            )
                        }
                    }
                    changeNote = @{
                        stringValue = 'Deterministic trainer program version'
                    }
                    propagationState = @{ stringValue = 'complete' }
                    propagationAttempt = @{ integerValue = '0' }
                    propagationStartedAt = @{ nullValue = $null }
                    propagationCompletedAt = @{
                        timestampValue = $seedTimestamp
                    }
                    propagationFailedAt = @{ nullValue = $null }
                    propagationError = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "enrollments/$($programId)_$($athlete.Uid)"
                fields = @{
                    programId = @{ stringValue = $programId }
                    athleteId = @{ stringValue = $athlete.Uid }
                    addedAt = @{ timestampValue = $seedTimestamp }
                    addedBy = @{ stringValue = $trainer.Uid }
                    status = @{ stringValue = 'active' }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutTemplates/$calendarTemplateId/" +
                    'workoutTemplateVersions/1'
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    exercises = @{ arrayValue = @{} }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "athleteProgramInstances/$programInstanceId"
                fields = @{
                    athleteOwnerId = @{ stringValue = $athlete.Uid }
                    assigningTrainerId = @{ stringValue = $trainer.Uid }
                    sourceProgramId = @{ stringValue = $programId }
                    sourceProgramVersion = @{ integerValue = '1' }
                    relationshipMode = @{ stringValue = 'subscribed' }
                    startDate = @{ stringValue = $calendarDate }
                    expectedEndDate = @{
                        stringValue = $today.AddDays(7).ToString('yyyy-MM-dd')
                    }
                    workoutCount = @{ integerValue = '2' }
                    status = @{ stringValue = 'active' }
                    linkedAt = @{ timestampValue = $seedTimestamp }
                    unlinkedAt = @{ nullValue = $null }
                    unlinkReason = @{ nullValue = $null }
                    materializationKey = @{ nullValue = $null }
                    propagationState = @{ stringValue = 'complete' }
                    propagationTargetVersion = @{ integerValue = '1' }
                    propagationAttempt = @{ integerValue = '0' }
                    propagationCompletedAt = @{
                        timestampValue = $seedTimestamp
                    }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutTemplates/$historyTemplateId/" +
                    'workoutTemplateVersions/1'
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    exercises = @{ arrayValue = @{} }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutTemplates/$calendarTemplateId"
                fields = @{
                    name = @{ stringValue = 'Browser Calendar Workout' }
                    ownerId = @{ stringValue = $trainer.Uid }
                    workoutType = @{ stringValue = 'fullBody' }
                    currentVersion = @{ integerValue = '1' }
                    tags = @{
                        arrayValue = @{
                            values = @(
                                @{ stringValue = 'Client' },
                                @{ stringValue = 'Full Body' }
                            )
                        }
                    }
                    folderId = @{ stringValue = $workoutFolderId }
                    clientAthleteId = @{ stringValue = $athlete.Uid }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutTemplates/$historyTemplateId"
                fields = @{
                    name = @{ stringValue = 'Browser Completed Workout' }
                    ownerId = @{ stringValue = $trainer.Uid }
                    workoutType = @{ stringValue = 'fullBody' }
                    currentVersion = @{ integerValue = '1' }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $historyTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    'workoutInstances/browser-calendar-workout'
                fields = @{
                    programId = @{ stringValue = $programId }
                    programOwnerId = @{ stringValue = $trainer.Uid }
                    programVersion = @{ integerValue = '1' }
                    athleteProgramInstanceId = @{
                        stringValue = $programInstanceId
                    }
                    programAssignmentId = @{
                        stringValue = $programInstanceId
                    }
                    relationshipMode = @{ stringValue = 'subscribed' }
                    athleteId = @{ stringValue = $athlete.Uid }
                    workoutTemplateId = @{
                        stringValue = $calendarTemplateId
                    }
                    workoutTemplateVersion = @{ integerValue = '1' }
                    scheduledDate = @{ stringValue = $calendarDate }
                    scheduledAt = @{ timestampValue = $calendarTimestamp }
                    assignedBy = @{ stringValue = $trainer.Uid }
                    assignedAt = @{ timestampValue = $seedTimestamp }
                    status = @{ stringValue = 'scheduled' }
                    workoutType = @{ stringValue = 'fullBody' }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    'workoutInstances/browser-history-workout'
                fields = @{
                    programId = @{ stringValue = $programId }
                    programOwnerId = @{ stringValue = $trainer.Uid }
                    programVersion = @{ integerValue = '1' }
                    athleteProgramInstanceId = @{
                        stringValue = $programInstanceId
                    }
                    programAssignmentId = @{
                        stringValue = $programInstanceId
                    }
                    relationshipMode = @{ stringValue = 'subscribed' }
                    athleteId = @{ stringValue = $athlete.Uid }
                    workoutTemplateId = @{ stringValue = $historyTemplateId }
                    workoutTemplateVersion = @{ integerValue = '1' }
                    scheduledDate = @{ stringValue = $historyDate }
                    scheduledAt = @{ timestampValue = $historyTimestamp }
                    assignedBy = @{ stringValue = $trainer.Uid }
                    assignedAt = @{ timestampValue = $historyTimestamp }
                    status = @{ stringValue = 'completed' }
                    completedAt = @{ timestampValue = $historyTimestamp }
                    rpe = @{ integerValue = '8' }
                    durationMinutes = @{ integerValue = '45' }
                    workoutType = @{ stringValue = 'fullBody' }
                    createdAt = @{ timestampValue = $historyTimestamp }
                    updatedAt = @{ timestampValue = $historyTimestamp }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutDiscussionThreads/$discussionThreadId"
                fields = @{
                    workoutInstanceId = @{
                        stringValue = 'browser-history-workout'
                    }
                    trainerId = @{ stringValue = $trainer.Uid }
                    athleteId = @{ stringValue = $athlete.Uid }
                    completedAt = @{ timestampValue = $historyTimestamp }
                    createdAt = @{ timestampValue = $historyTimestamp }
                    createdBy = @{ stringValue = $athlete.Uid }
                    lastActivityAt = @{
                        timestampValue = $reactionTimestamp
                    }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutDiscussionThreads/$discussionThreadId/" +
                    "threadMessages/$discussionMessageId"
                fields = @{
                    authorId = @{ stringValue = $athlete.Uid }
                    body = @{ stringValue = 'Browser dashboard comment' }
                    createdAt = @{ timestampValue = $commentTimestamp }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutDiscussionThreads/$discussionThreadId/" +
                    "threadMessages/$discussionMessageId/" +
                    "reactions/$($trainer.Uid)"
                fields = @{
                    actorId = @{ stringValue = $trainer.Uid }
                    reactionId = @{ stringValue = 'celebrate' }
                    createdAt = @{ timestampValue = $reactionTimestamp }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$timedExerciseTemplateId"
                fields = @{
                    ownerId = @{ stringValue = $trainer.Uid }
                    currentVersion = @{ integerValue = '1' }
                    folderId = @{ stringValue = $exerciseFolderId }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$timedExerciseTemplateId/" +
                    'exerciseVersions/1'
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    name = @{ stringValue = 'Plank Hold' }
                    description = @{
                        stringValue = 'Deterministic timed smoke exercise'
                    }
                    instructions = @{ stringValue = 'Hold a rigid plank' }
                    videoUrl = @{ nullValue = $null }
                    mediaUrls = @{ arrayValue = @{} }
                    exerciseType = @{ stringValue = 'conditioning' }
                    measurementConfiguration = @{
                        mapValue = @{
                            fields = @{
                                primary = @{ stringValue = 'duration' }
                                secondary = @{ arrayValue = @{} }
                            }
                        }
                    }
                    gradingConfiguration = @{ nullValue = $null }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    publishedBy = @{ stringValue = $trainer.Uid }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$climbingExerciseTemplateId"
                fields = @{
                    ownerId = @{ stringValue = $trainer.Uid }
                    currentVersion = @{ integerValue = '1' }
                    folderId = @{ stringValue = $exerciseFolderId }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$climbingExerciseTemplateId/" +
                    'exerciseVersions/1'
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    name = @{ stringValue = 'Boulder Problem' }
                    description = @{
                        stringValue = 'Deterministic climbing smoke exercise'
                    }
                    instructions = @{ stringValue = 'Climb the marked route' }
                    videoUrl = @{ nullValue = $null }
                    mediaUrls = @{ arrayValue = @{} }
                    exerciseType = @{ stringValue = 'climbing' }
                    measurementConfiguration = @{
                        mapValue = @{
                            fields = @{
                                primary = @{ stringValue = 'attempts' }
                                secondary = @{ arrayValue = @{} }
                            }
                        }
                    }
                    gradingConfiguration = @{ nullValue = $null }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    publishedBy = @{ stringValue = $trainer.Uid }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$amrapExerciseTemplateId"
                fields = @{
                    ownerId = @{ stringValue = $trainer.Uid }
                    currentVersion = @{ integerValue = '1' }
                    folderId = @{ stringValue = $exerciseFolderId }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "exerciseTemplates/$amrapExerciseTemplateId/" +
                    'exerciseVersions/1'
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    name = @{ stringValue = 'Burpee Round' }
                    description = @{
                        stringValue = 'Deterministic AMRAP smoke exercise'
                    }
                    instructions = @{ stringValue = 'Burpees until the cap' }
                    videoUrl = @{ nullValue = $null }
                    mediaUrls = @{ arrayValue = @{} }
                    exerciseType = @{ stringValue = 'conditioning' }
                    measurementConfiguration = @{
                        mapValue = @{
                            fields = @{
                                primary = @{ stringValue = 'completion' }
                                secondary = @{ arrayValue = @{} }
                            }
                        }
                    }
                    gradingConfiguration = @{ nullValue = $null }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    publishedBy = @{ stringValue = $trainer.Uid }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutTemplates/$exerciseTypesTemplateId"
                fields = @{
                    name = @{ stringValue = 'Browser Exercise Types Workout' }
                    ownerId = @{ stringValue = $trainer.Uid }
                    workoutType = @{ stringValue = 'fullBody' }
                    currentVersion = @{ integerValue = '1' }
                    folderId = @{ stringValue = $workoutFolderId }
                    clientAthleteId = @{ stringValue = $athlete.Uid }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    createdBy = @{ stringValue = $trainer.Uid }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                    updatedBy = @{ stringValue = $trainer.Uid }
                    deletedAt = @{ nullValue = $null }
                    deletedBy = @{ nullValue = $null }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    "workoutTemplates/$exerciseTypesTemplateId/" +
                    'workoutTemplateVersions/1'
                fields = @{
                    versionNumber = @{ integerValue = '1' }
                    publishedAt = @{ timestampValue = $seedTimestamp }
                    storageFormat = @{
                        stringValue = 'typedWorkoutBlocksV1'
                    }
                    # Match published typed-version pins: per-set completion
                    # rules resolve each slot's prescription through its block.
                    publishState = @{ stringValue = 'published' }
                    blockCount = @{ integerValue = '4' }
                    slotCount = @{ integerValue = '4' }
                    blockIds = @{ arrayValue = @{ values = @(
                        @{ stringValue = 'block-standard' },
                        @{ stringValue = 'block-timed' },
                        @{ stringValue = 'block-climbing' },
                        @{ stringValue = 'block-amrap' }
                    ) } }
                    slotIds = @{ arrayValue = @{ values = @(
                        @{ stringValue = 'slot-standard' },
                        @{ stringValue = 'slot-timed' },
                        @{ stringValue = 'slot-climbing' },
                        @{ stringValue = 'slot-amrap' }
                    ) } }
                    blocks = @{
                        arrayValue = @{
                            values = @(
                                @{
                                    mapValue = @{
                                        fields = @{
                                            blockId = @{
                                                stringValue = 'block-standard'
                                            }
                                            type = @{
                                                stringValue = 'standardExercise'
                                            }
                                            sortOrder = @{ integerValue = '0' }
                                            slotIds = @{
                                                arrayValue = @{
                                                    values = @(
                                                        @{
                                                            stringValue =
                                                                'slot-standard'
                                                        }
                                                    )
                                                }
                                            }
                                            slotStartOrder = @{
                                                integerValue = '0'
                                            }
                                            slotCount = @{ integerValue = '1' }
                                        }
                                    }
                                },
                                @{
                                    mapValue = @{
                                        fields = @{
                                            blockId = @{
                                                stringValue = 'block-timed'
                                            }
                                            type = @{
                                                stringValue = 'timedInterval'
                                            }
                                            sortOrder = @{ integerValue = '1' }
                                            slotIds = @{
                                                arrayValue = @{
                                                    values = @(
                                                        @{
                                                            stringValue =
                                                                'slot-timed'
                                                        }
                                                    )
                                                }
                                            }
                                            slotStartOrder = @{
                                                integerValue = '0'
                                            }
                                            slotCount = @{ integerValue = '1' }
                                            rounds = @{ integerValue = '1' }
                                            workSeconds = @{
                                                integerValue = '30'
                                            }
                                            restSeconds = @{
                                                integerValue = '0'
                                            }
                                        }
                                    }
                                },
                                @{
                                    mapValue = @{
                                        fields = @{
                                            blockId = @{
                                                stringValue = 'block-climbing'
                                            }
                                            type = @{
                                                stringValue = 'climbingRoute'
                                            }
                                            sortOrder = @{ integerValue = '2' }
                                            slotIds = @{
                                                arrayValue = @{
                                                    values = @(
                                                        @{
                                                            stringValue =
                                                                'slot-climbing'
                                                        }
                                                    )
                                                }
                                            }
                                            slotStartOrder = @{
                                                integerValue = '0'
                                            }
                                            slotCount = @{ integerValue = '1' }
                                            grade = @{ stringValue = 'V4' }
                                            color = @{ stringValue = 'Blue' }
                                            targetAttempts = @{
                                                integerValue = '3'
                                            }
                                        }
                                    }
                                },
                                @{
                                    mapValue = @{
                                        fields = @{
                                            blockId = @{
                                                stringValue = 'block-amrap'
                                            }
                                            type = @{
                                                stringValue = 'amrap'
                                            }
                                            sortOrder = @{ integerValue = '3' }
                                            slotIds = @{
                                                arrayValue = @{
                                                    values = @(
                                                        @{
                                                            stringValue =
                                                                'slot-amrap'
                                                        }
                                                    )
                                                }
                                            }
                                            slotStartOrder = @{
                                                integerValue = '0'
                                            }
                                            slotCount = @{ integerValue = '1' }
                                            timeCapSeconds = @{
                                                integerValue = '60'
                                            }
                                        }
                                    }
                                }
                            )
                        }
                    }
                    slots = @{
                        arrayValue = @{
                            values = @(
                                @{
                                    mapValue = @{
                                        fields = @{
                                            slotId = @{
                                                stringValue = 'slot-standard'
                                            }
                                            blockSortOrder = @{ integerValue = '0' }
                                            slotOrder = @{ integerValue = '0' }
                                            blockId = @{
                                                stringValue = 'block-standard'
                                            }
                                            sortOrder = @{ integerValue = '0' }
                                            exerciseId = @{
                                                stringValue = $exerciseTemplateId
                                            }
                                            exerciseVersion = @{
                                                integerValue = '1'
                                            }
                                            exerciseName = @{
                                                stringValue =
                                                    'Browser Trainer Exercise'
                                            }
                                            prescription = @{
                                                mapValue = @{
                                                    fields = @{
                                                        mode = @{
                                                            stringValue = 'reps'
                                                        }
                                                        sets = @{
                                                            integerValue = '3'
                                                        }
                                                        reps = @{
                                                            integerValue = '10'
                                                        }
                                                        weight = @{
                                                            integerValue = '20'
                                                        }
                                                        restSeconds = @{
                                                            integerValue = '60'
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                },
                                @{
                                    mapValue = @{
                                        fields = @{
                                            slotId = @{
                                                stringValue = 'slot-timed'
                                            }
                                            blockSortOrder = @{ integerValue = '1' }
                                            slotOrder = @{ integerValue = '1' }
                                            blockId = @{
                                                stringValue = 'block-timed'
                                            }
                                            sortOrder = @{ integerValue = '0' }
                                            exerciseId = @{
                                                stringValue =
                                                    $timedExerciseTemplateId
                                            }
                                            exerciseVersion = @{
                                                integerValue = '1'
                                            }
                                            exerciseName = @{
                                                stringValue = 'Plank Hold'
                                            }
                                            prescription = @{
                                                mapValue = @{
                                                    fields = @{
                                                        mode = @{
                                                            stringValue = 'time'
                                                        }
                                                        durationSeconds = @{
                                                            integerValue = '30'
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                },
                                @{
                                    mapValue = @{
                                        fields = @{
                                            slotId = @{
                                                stringValue = 'slot-climbing'
                                            }
                                            blockSortOrder = @{ integerValue = '2' }
                                            slotOrder = @{ integerValue = '2' }
                                            blockId = @{
                                                stringValue = 'block-climbing'
                                            }
                                            sortOrder = @{ integerValue = '0' }
                                            exerciseId = @{
                                                stringValue =
                                                    $climbingExerciseTemplateId
                                            }
                                            exerciseVersion = @{
                                                integerValue = '1'
                                            }
                                            exerciseName = @{
                                                stringValue = 'Boulder Problem'
                                            }
                                            prescription = @{
                                                mapValue = @{
                                                    fields = @{
                                                        mode = @{
                                                            stringValue = 'reps'
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                },
                                @{
                                    mapValue = @{
                                        fields = @{
                                            slotId = @{
                                                stringValue = 'slot-amrap'
                                            }
                                            blockSortOrder = @{ integerValue = '3' }
                                            slotOrder = @{ integerValue = '3' }
                                            blockId = @{
                                                stringValue = 'block-amrap'
                                            }
                                            sortOrder = @{ integerValue = '0' }
                                            exerciseId = @{
                                                stringValue =
                                                    $amrapExerciseTemplateId
                                            }
                                            exerciseVersion = @{
                                                integerValue = '1'
                                            }
                                            exerciseName = @{
                                                stringValue = 'Burpee Round'
                                            }
                                            prescription = @{
                                                mapValue = @{
                                                    fields = @{
                                                        mode = @{
                                                            stringValue =
                                                                'amrap'
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            )
                        }
                    }
                }
            }
        },
        @{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    'workoutInstances/browser-exercise-types-workout'
                fields = @{
                    programId = @{ stringValue = $programId }
                    programOwnerId = @{ stringValue = $trainer.Uid }
                    programVersion = @{ integerValue = '1' }
                    athleteProgramInstanceId = @{
                        stringValue = $programInstanceId
                    }
                    programAssignmentId = @{
                        stringValue = $programInstanceId
                    }
                    relationshipMode = @{ stringValue = 'subscribed' }
                    athleteId = @{ stringValue = $athlete.Uid }
                    workoutTemplateId = @{
                        stringValue = $exerciseTypesTemplateId
                    }
                    workoutTemplateVersion = @{ integerValue = '1' }
                    scheduledDate = @{ stringValue = $exerciseTypesDate }
                    scheduledAt = @{ timestampValue = $exerciseTypesTimestamp }
                    assignedBy = @{ stringValue = $trainer.Uid }
                    assignedAt = @{ timestampValue = $seedTimestamp }
                    status = @{ stringValue = 'scheduled' }
                    workoutType = @{ stringValue = 'fullBody' }
                    createdAt = @{ timestampValue = $seedTimestamp }
                    updatedAt = @{ timestampValue = $seedTimestamp }
                }
            }
        }
    )
} | ConvertTo-Json -Depth 20
Invoke-RestMethod `
    -Method Post `
    -Uri $commitUri `
    -Headers @{ Authorization = 'Bearer owner' } `
    -ContentType 'application/json' `
    -Body $workspaceSeedBody | Out-Null

if (
    $Identity -eq 'trainer' -and
    $TestTarget -match 'workspace_surfaces_canary_test\.dart$'
) {
    $workspaceSeed = $workspaceSeedBody | ConvertFrom-Json
    $completion = @($workspaceSeed.writes | Where-Object {
        $_.update.name.EndsWith('/workoutInstances/browser-history-workout')
    })[0]
    $firstReactionSeed = @{
        writes = @(@{
            update = @{
                name = "projects/$projectId/databases/(default)/documents/" +
                    'workoutInstances/browser-unthreaded-workout'
                fields = $completion.update.fields
            }
        })
    } | ConvertTo-Json -Depth 20
    Invoke-RestMethod -Method Post -Uri $commitUri `
        -Headers @{ Authorization = 'Bearer owner' } `
        -ContentType 'application/json' -Body $firstReactionSeed | Out-Null
}

. (Join-Path $PSScriptRoot 'seed-climbing-browser-fixtures.ps1')
$climbingSeedBody = @{
    writes = @(Get-ClimbingBrowserFixtureWrites `
        -ProjectId $projectId -TrainerId $trainer.Uid -AthleteId $athlete.Uid `
        -ProgramId $programId -ProgramInstanceId $programInstanceId `
        -ExerciseId $climbingExerciseTemplateId -Timestamp $seedTimestamp `
        -ScheduledDate $exerciseTypesDate)
} | ConvertTo-Json -Depth 30
Invoke-RestMethod -Method Post -Uri $commitUri `
    -Headers @{ Authorization = 'Bearer owner' } `
    -ContentType 'application/json' -Body $climbingSeedBody | Out-Null

if ($TestTarget -match '(climbing|rpe)_progress_canary_test\.dart$') {
    . (Join-Path $PSScriptRoot 'seed-progress-browser-fixtures.ps1')
    $progressSeedBody = @{
        writes = @(Get-ProgressBrowserFixtureWrites `
            -ProjectId $projectId -TrainerId $trainer.Uid -AthleteId $athlete.Uid `
            -ProgramId $programId -ExerciseId $climbingExerciseTemplateId -Today $today)
    } | ConvertTo-Json -Depth 30
    $progressCommitParameters = @{
        Method = 'Post'; Uri = $commitUri; ContentType = 'application/json'
        Headers = @{ Authorization = 'Bearer owner' }; Body = $progressSeedBody
    }
    Invoke-RestMethod @progressCommitParameters | Out-Null
    if ($TestTarget -match 'rpe_progress_canary_test\.dart$') {
        $rpeSeedBody = @{
            writes = @(
                foreach ($entry in @(
                    @{ id = 'browser-progress-1'; value = @{ integerValue = '6' } },
                    @{ id = 'browser-progress-2'; value = @{ integerValue = '9' } },
                    @{ id = 'browser-progress-3'; value = @{ nullValue = $null } }
                )) {
                    @{
                        update = @{
                            name = "projects/$projectId/databases/(default)/documents/workoutInstances/$($entry.id)"
                            fields = @{ rpe = $entry.value }
                        }
                        updateMask = @{ fieldPaths = @('rpe') }
                    }
                }
            )
        } | ConvertTo-Json -Depth 15
        Invoke-RestMethod -Method Post -Uri $commitUri `
            -Headers @{ Authorization = 'Bearer owner' } `
            -ContentType 'application/json' -Body $rpeSeedBody | Out-Null
    }
}

if ($TestTarget -match 'activity_progress_canary_test\.dart$') {
    . (Join-Path $PSScriptRoot 'seed-progress-browser-fixtures.ps1')
    $exerciseProgressSeedBody = @{
        writes = @(Get-ExerciseProgressBrowserFixtureWrites `
            -ProjectId $projectId -TrainerId $trainer.Uid -AthleteId $athlete.Uid `
            -ProgramId $programId -ProgramInstanceId $programInstanceId `
            -WorkoutId $exerciseTypesTemplateId -ExerciseId $exerciseTemplateId `
            -TimedExerciseId $timedExerciseTemplateId -AmrapExerciseId $amrapExerciseTemplateId `
            -Today $today)
    } | ConvertTo-Json -Depth 30
    Invoke-RestMethod -Method Post -Uri $commitUri `
        -Headers @{ Authorization = 'Bearer owner' } `
        -ContentType 'application/json' -Body $exerciseProgressSeedBody | Out-Null
}

$selectedIdentity = if ($Identity -eq 'trainer') { $trainer } else { $athlete }
$attempt = $env:BROWSER_SMOKE_ATTEMPT
if ($attempt -and $attempt -ne '1') {
    $artifactPath = Join-Path $artifactPath "retry-$attempt"
}
$env:BROWSER_SMOKE_ARTIFACT_DIR = $artifactPath
New-Item -ItemType Directory -Force -Path $artifactPath | Out-Null
$identityArtifacts = @(
    "$Identity-auth-before-login.png",
    "$Identity-app-after-login.png",
    "$Identity-header-identity.png"
)
if ($Identity -eq 'trainer') {
    $identityArtifacts += @(
        'trainer-clients.png',
        'trainer-exercise-library.png',
        'trainer-exercise-library-collapsed.png',
        'trainer-workout-library.png',
        'trainer-workout-library-collapsed.png',
        'trainer-program-library.png',
        'trainer-program-library-collapsed.png',
        'trainer-calendar-assignments.png',
        'trainer-dashboard.png'
    )
}
else {
    $identityArtifacts += @(
        'athlete-my-programs.png',
        'athlete-workout-history.png',
        'athlete-calendar.png'
    )
}
foreach ($artifactName in $identityArtifacts) {
    Remove-Item `
        -LiteralPath (Join-Path $artifactPath $artifactName) `
        -Force `
        -ErrorAction SilentlyContinue
}

Push-Location $stagePath
$webServerProcess = $null
$chromeDriverProcess = $null
$browserSessionId = $null
$driverBaseUri = $null
try {
    if (-not $SkipPubGet) {
        & flutter pub get
        if ($LASTEXITCODE -ne 0) {
            throw 'flutter pub get failed.'
        }
    }

    if ($TestTarget) {
        $integrationPath = (Resolve-Path 'integration_test').Path
        $resolvedTestTarget = (Resolve-Path $TestTarget).Path
        if (-not $resolvedTestTarget.StartsWith(
                "$integrationPath\",
                [StringComparison]::OrdinalIgnoreCase
            )) {
            throw "Integration test must be inside $integrationPath."
        }
        $relativeTestTarget = $resolvedTestTarget.Substring(
            $stagePath.Length
        ).TrimStart('\')
        $driverPort = Get-FreeTcpPort
        Write-Output "BROWSER_RUNNER|pid=$PID|target=$relativeTestTarget|identity=$Identity|driverPort=$driverPort"
        $chromeDriverProcess = Start-Process `
            -FilePath $ChromeDriverPath `
            -ArgumentList "--port=$driverPort" `
            -PassThru `
            -WindowStyle Hidden
        Start-Sleep -Seconds 1
        Write-Output "BROWSER_CHROMEDRIVER|pid=$($chromeDriverProcess.Id)|port=$driverPort"
        if ($chromeDriverProcess.HasExited) {
            throw 'ChromeDriver exited before the browser test started.'
        }

        $flutterDriveArguments = @(
            'drive',
            '--driver', 'test_driver\integration_test.dart',
            '--target', $relativeTestTarget,
            '-d', 'web-server',
            '--no-keep-app-running',
            '--browser-dimension=1280x800',
            "--driver-port=$driverPort",
            '--timeout=180',
            '--no-pub',
            '--dart-define=USE_FIREBASE_EMULATORS=true',
            '--dart-define=BROWSER_LOGIN_SMOKE=true',
            "--dart-define=BROWSER_SMOKE_ROLE=$($selectedIdentity.Role)",
            "--dart-define=BROWSER_SMOKE_EMAIL=$($selectedIdentity.Email)",
            "--dart-define=BROWSER_SMOKE_PASSWORD=$($selectedIdentity.Password)",
            "--dart-define=BROWSER_TEST_ARTIFACT_PATH=$artifactPath"
        )
        foreach ($chromeFlagArgument in (
                Get-FlutterDriveChromeFlagArguments
            )) {
            $flutterDriveArguments += $chromeFlagArgument
        }
        & flutter @flutterDriveArguments
        if ($LASTEXITCODE -ne 0) {
            throw "Flutter integration test failed: $relativeTestTarget"
        }
        return
    }

    & flutter build web `
        --debug `
        --no-pub `
        --dart-define=USE_FIREBASE_EMULATORS=true `
        --dart-define=BROWSER_LOGIN_SMOKE=true `
        --dart-define=BROWSER_SMOKE_AUTO_LOGIN=true `
        "--dart-define=BROWSER_SMOKE_ROLE=$($selectedIdentity.Role)" `
        "--dart-define=BROWSER_SMOKE_EMAIL=$($selectedIdentity.Email)" `
        "--dart-define=BROWSER_SMOKE_PASSWORD=$($selectedIdentity.Password)"
    if ($LASTEXITCODE -ne 0) {
        throw 'Flutter web build failed.'
    }

    $python = Get-Command 'python' -ErrorAction Stop
    $webPort = Get-FreeTcpPort
    $driverPort = Get-FreeTcpPort
    $webServerProcess = Start-Process `
        -FilePath $python.Source `
        -ArgumentList '-m', 'http.server', "$webPort", '--bind', '127.0.0.1' `
        -WorkingDirectory (Join-Path $stagePath 'build\web') `
        -PassThru `
        -WindowStyle Hidden
    $chromeDriverProcess = Start-Process `
        -FilePath $ChromeDriverPath `
        -ArgumentList "--port=$driverPort" `
        -PassThru `
        -WindowStyle Hidden

    $driverBaseUri = "http://127.0.0.1:$driverPort"
    $driverDeadline = [DateTime]::UtcNow.AddSeconds(15)
    $driverReady = $false
    while ([DateTime]::UtcNow -lt $driverDeadline) {
        try {
            Invoke-RestMethod -Uri "$driverBaseUri/status" | Out-Null
            $driverReady = $true
            break
        }
        catch {
            Start-Sleep -Milliseconds 200
        }
    }
    if (-not $driverReady -or $chromeDriverProcess.HasExited) {
        throw 'ChromeDriver did not become ready for the browser smoke test.'
    }

    $sessionBody = @{
        capabilities = @{
            alwaysMatch = @{
                browserName = 'chrome'
                'goog:chromeOptions' = @{
                    args = @(Get-FocusIndependentChromeFlags -ChromeFlags @(
                        '--headless=new',
                        '--window-size=1280,800',
                        '--disable-gpu',
                        '--no-sandbox'
                    ))
                }
            }
        }
    } | ConvertTo-Json -Depth 6
    $session = Invoke-RestMethod `
        -Method Post `
        -Uri "$driverBaseUri/session" `
        -ContentType 'application/json' `
        -Body $sessionBody
    $browserSessionId = $session.value.sessionId
    if (-not $browserSessionId) {
        throw 'ChromeDriver did not return a browser session ID.'
    }

    function Save-BrowserScreenshot {
        param([string]$Name)

        $screenshot = Invoke-RestMethod `
            -Uri "$driverBaseUri/session/$browserSessionId/screenshot"
        $screenshotBytes = [Convert]::FromBase64String($screenshot.value)
        if ($screenshotBytes.Length -eq 0) {
            throw "Browser smoke screenshot was empty: $Name"
        }
        [IO.File]::WriteAllBytes(
            (Join-Path $artifactPath "$Name.png"),
            $screenshotBytes
        )
    }

    $expectedWorkspace = if ($Identity -eq 'trainer') {
        'trainer'
    }
    else {
        'athlete'
    }
    $workspaceRoute = if ($Identity -eq 'trainer') {
        'trainer/dashboard'
    }
    else {
        'athlete/today'
    }
    $appUri = "http://127.0.0.1:$webPort/#/$workspaceRoute"
    Invoke-RestMethod `
        -Method Post `
        -Uri "$driverBaseUri/session/$browserSessionId/url" `
        -ContentType 'application/json' `
        -Body (@{ url = $appUri } | ConvertTo-Json) |
        Out-Null

    $authenticatedState = $null
    $loginDeadline = [DateTime]::UtcNow.AddSeconds(60)
    $identityScript = @{
        script = @'
return document.body ? {
  email: document.body.getAttribute('data-browser-smoke-authenticated'),
  workspace: document.body.getAttribute('data-browser-smoke-workspace'),
  identity: document.body.getAttribute('data-browser-smoke-account-identity')
} : null;
'@
        args = @()
    } | ConvertTo-Json
    while ([DateTime]::UtcNow -lt $loginDeadline) {
        $result = Invoke-RestMethod `
            -Method Post `
            -Uri "$driverBaseUri/session/$browserSessionId/execute/sync" `
            -ContentType 'application/json' `
            -Body $identityScript
        $authenticatedState = $result.value
        if (
            $authenticatedState.email -eq $selectedIdentity.Email -and
            $authenticatedState.workspace -eq $expectedWorkspace -and
            $authenticatedState.identity -eq $identities[$Identity].DisplayName
        ) {
            break
        }
        Start-Sleep -Milliseconds 250
    }
    if (
        $authenticatedState.email -ne $selectedIdentity.Email -or
        $authenticatedState.workspace -ne $expectedWorkspace -or
        $authenticatedState.identity -ne $identities[$Identity].DisplayName
    ) {
        $currentUrl = Invoke-RestMethod `
            -Uri "$driverBaseUri/session/$browserSessionId/url"
        throw (
            'Browser smoke did not reach the expected authenticated ' +
            "workspace. URL: $($currentUrl.value)"
        )
    }

    $currentUrl = Invoke-RestMethod `
        -Uri "$driverBaseUri/session/$browserSessionId/url"
    $currentRoute = ([Uri]$currentUrl.value).Fragment.TrimStart('#')
    if ($currentRoute -ne "/$workspaceRoute") {
        throw (
            "Browser smoke expected /$workspaceRoute but reached " +
            "$currentRoute."
        )
    }

    Write-Host "BROWSER_SMOKE_ROUTE_ASSERTIONS_PASSED:$Identity"
    Save-BrowserScreenshot -Name "$Identity-header-identity"

    if ($Identity -eq 'athlete') {
        $surfaceChecks = @(
            [ordered]@{
                Route = '/athlete/programs'
                Marker = 'data-browser-smoke-surface-athlete-programs'
                Screenshot = 'athlete-my-programs'
                ExpectedContent = 'Browser Athlete Program'
            },
            [ordered]@{
                Route = '/athlete/history'
                Marker = 'data-browser-smoke-surface-athlete-history'
                Screenshot = 'athlete-workout-history'
                ExpectedContent = 'Browser Completed Workout'
            },
            [ordered]@{
                Route = '/athlete/calendar'
                Marker = 'data-browser-smoke-surface-athlete-calendar'
                Screenshot = 'athlete-calendar'
                ExpectedContent = 'Browser Calendar Workout'
            }
        )
    }
    else {
        $surfaceChecks = @(
            [ordered]@{
                Route = '/trainer/dashboard'
                Marker = 'data-browser-smoke-surface-trainer-dashboard'
                Screenshot = 'trainer-dashboard'
                ExpectedContent = (
                    'Program ending soon: Browser Athlete Program (7 days) | ' +
                    "Reaction: $celebrate 1 | " +
                    'Comment: Browser dashboard comment | ' +
                    'Completion: Browser Completed Workout'
                )
                ExpectedControls = @(
                    [ordered]@{ Label = 'All filter'; Disabled = $false },
                    [ordered]@{
                        Label = 'Completions filter'
                        Disabled = $false
                    },
                    [ordered]@{
                        Label = 'Comments filter'
                        Disabled = $false
                    },
                    [ordered]@{
                        Label = 'Reactions filter'
                        Disabled = $false
                    },
                    [ordered]@{
                        Label = 'Programs filter'
                        Disabled = $false
                    },
                    [ordered]@{
                        Label = 'Personal bests'
                        Disabled = $true
                    }
                )
            },
            [ordered]@{
                Route = '/trainer/clients'
                Marker = 'data-browser-smoke-surface-trainer-clients'
                Screenshot = 'trainer-clients'
                ExpectedContent = 'Browser Smoke Athlete'
            },
            [ordered]@{
                Route = '/trainer/exercises'
                Marker = 'data-browser-smoke-surface-trainer-exercises'
                Screenshot = 'trainer-exercise-library'
                ExpectedContent = (
                    'Browser Trainer Exercise | Strength | ' +
                    'Browser exercises | Unfiled'
                )
                CollapseControl = 'Collapse Browser exercises'
            },
            [ordered]@{
                Route = '/trainer/workouts'
                Marker = 'data-browser-smoke-surface-trainer-workouts'
                Screenshot = 'trainer-workout-library'
                ExpectedContent = (
                    'Browser Calendar Workout | Client | Full Body | ' +
                    'Browser workouts | Clients | Unfiled'
                )
                CollapseControl = 'Collapse Browser Smoke Athlete'
            },
            [ordered]@{
                Route = '/trainer/programs'
                Marker = 'data-browser-smoke-surface-trainer-programs'
                Screenshot = 'trainer-program-library'
                ExpectedContent = (
                    'Browser Athlete Program | Client | Strength | ' +
                    'Browser programs | Clients | Unfiled'
                )
                CollapseControl = 'Collapse Browser Smoke Athlete'
            },
            [ordered]@{
                Route = '/trainer/calendar'
                Marker = 'data-browser-smoke-surface-trainer-calendar'
                Screenshot = 'trainer-calendar-assignments'
                ExpectedContent = (
                    'Browser Smoke Athlete | Browser Athlete Program | ' +
                    'Browser Calendar Workout'
                )
            }
        )
    }
    foreach ($surface in $surfaceChecks) {
            $navigateScript = @{
                script = 'window.location.hash = arguments[0]; return true;'
                args = @($surface.Route)
            } | ConvertTo-Json
            Invoke-RestMethod `
                -Method Post `
                -Uri "$driverBaseUri/session/$browserSessionId/execute/sync" `
                -ContentType 'application/json' `
                -Body $navigateScript | Out-Null

            $surfaceReady = $false
            $surfaceState = $null
            $surfaceDeadline = [DateTime]::UtcNow.AddSeconds(30)
            $surfaceScript = @{
                script = @'
return document.body ? {
  state: document.body.getAttribute(arguments[0]),
  content: document.body.getAttribute(arguments[0] + '-content'),
  text: document.body.innerText || ''
} : null;
'@
                args = @($surface.Marker)
            } | ConvertTo-Json
            while ([DateTime]::UtcNow -lt $surfaceDeadline) {
                $result = Invoke-RestMethod `
                    -Method Post `
                    -Uri "$driverBaseUri/session/$browserSessionId/execute/sync" `
                    -ContentType 'application/json' `
                    -Body $surfaceScript
                $surfaceState = $result.value
                if (
                    $surfaceState.state -and
                    $surfaceState.state -ne 'ready'
                ) {
                    throw (
                        "$($surface.Route) reported " +
                        "'$($surfaceState.state)' instead of populated."
                    )
                }
                if (
                    $surfaceState.text -match
                    'permission-denied|something went wrong|unable to load|' +
                    'error:|no .* yet|unavailable'
                ) {
                    throw "$($surface.Route) rendered an error or empty state."
                }
                if ($surfaceState.state -eq 'ready') {
                    if ($surfaceState.content -eq $surface.ExpectedContent) {
                        $surfaceReady = $true
                        break
                    }
                }
                Start-Sleep -Milliseconds 250
            }
            if (-not $surfaceReady) {
                if ($surfaceState.state -eq 'ready') {
                    throw (
                        "$($surface.Route) loaded " +
                        "'$($surfaceState.content)', expected " +
                        "'$($surface.ExpectedContent)'."
                    )
                }
                throw "Browser smoke did not load $($surface.Route)."
            }
            $expectedControls = @()
            if ($surface.Contains('ExpectedControls')) {
                $expectedControls = @($surface['ExpectedControls'])
            }
            if (
                $expectedControls.Count -gt 0 -or
                $surface.Contains('CollapseControl')
            ) {
                $semanticsScript = @{
                    script = @'
const placeholder = document.querySelector('flt-semantics-placeholder');
if (placeholder) {
  placeholder.click();
}
return true;
'@
                    args = @()
                } | ConvertTo-Json
                Invoke-RestMethod `
                    -Method Post `
                    -Uri (
                        "$driverBaseUri/session/$browserSessionId/" +
                        'execute/sync'
                    ) `
                    -ContentType 'application/json' `
                    -Body $semanticsScript | Out-Null
            }
            foreach ($control in $expectedControls) {
                if (-not $control) {
                    continue
                }
                $controlScript = @{
                    script = @'
const expected = arguments[0];
const element = Array.from(document.querySelectorAll('[aria-label]'))
  .find((candidate) =>
    (candidate.getAttribute('aria-label') || '').includes(expected)
  );
return element ? {
  found: true,
  disabled: element.getAttribute('aria-disabled') === 'true' ||
    element.hasAttribute('disabled')
} : { found: false, disabled: false };
'@
                    args = @($control.Label)
                } | ConvertTo-Json
                $controlResult = $null
                $controlDeadline = [DateTime]::UtcNow.AddSeconds(10)
                do {
                    $controlResult = Invoke-RestMethod `
                        -Method Post `
                        -Uri (
                            "$driverBaseUri/session/$browserSessionId/" +
                            'execute/sync'
                        ) `
                        -ContentType 'application/json' `
                        -Body $controlScript
                    if (-not $controlResult.value.found) {
                        Start-Sleep -Milliseconds 200
                    }
                } while (
                    -not $controlResult.value.found -and
                    [DateTime]::UtcNow -lt $controlDeadline
                )
                if (-not $controlResult.value.found) {
                    throw (
                        "$($surface.Route) did not expose accessible control " +
                        "'$($control.Label)'."
                    )
                }
                if (
                    [bool]$controlResult.value.disabled -ne
                    [bool]$control.Disabled
                ) {
                    throw (
                        "$($surface.Route) control '$($control.Label)' " +
                        'reported the wrong disabled state.'
                    )
                }
            }
            if ($surface.Contains('CollapseControl')) {
                $labelsScript = @{
                    script = @'
return Array.from(document.querySelectorAll('[aria-label]'))
  .map((candidate) => candidate.getAttribute('aria-label'))
  .filter(Boolean);
'@
                    args = @()
                } | ConvertTo-Json
                $collapseScript = @{
                    script = @'
const expected = arguments[0];
const element = Array.from(document.querySelectorAll('[aria-label]'))
  .find((candidate) =>
    (candidate.getAttribute('aria-label') || '').includes(expected)
  );
if (!element) return false;
element.click();
return true;
'@
                    args = @($surface.CollapseControl)
                } | ConvertTo-Json
                $collapseResult = $null
                $collapseDeadline = [DateTime]::UtcNow.AddSeconds(10)
                do {
                    $collapseResult = Invoke-RestMethod `
                        -Method Post `
                        -Uri (
                            "$driverBaseUri/session/$browserSessionId/" +
                            'execute/sync'
                        ) `
                        -ContentType 'application/json' `
                        -Body $collapseScript
                    if (-not $collapseResult.value) {
                        Start-Sleep -Milliseconds 200
                    }
                } while (
                    -not $collapseResult.value -and
                    [DateTime]::UtcNow -lt $collapseDeadline
                )
                if (-not $collapseResult.value) {
                    $labelsResult = Invoke-RestMethod `
                        -Method Post `
                        -Uri (
                            "$driverBaseUri/session/$browserSessionId/" +
                            'execute/sync'
                        ) `
                        -ContentType 'application/json' `
                        -Body $labelsScript
                    throw (
                        "$($surface.Route) did not expose collapse control " +
                        "'$($surface.CollapseControl)'. Available labels: " +
                        (@($labelsResult.value) -join ' | ')
                    )
                }
                Start-Sleep -Milliseconds 500
                Save-BrowserScreenshot -Name "$($surface.Screenshot)-collapsed"
                $expandLabel = $surface.CollapseControl -replace '^Collapse ', 'Expand '
                $expandScript = @{
                    script = @'
const expected = arguments[0];
const element = Array.from(document.querySelectorAll('[aria-label]'))
  .find((candidate) =>
    (candidate.getAttribute('aria-label') || '').includes(expected)
  );
if (!element) return false;
element.click();
return true;
'@
                    args = @($expandLabel)
                } | ConvertTo-Json
                $expandResult = $null
                $expandDeadline = [DateTime]::UtcNow.AddSeconds(10)
                do {
                    $expandResult = Invoke-RestMethod `
                        -Method Post `
                        -Uri (
                            "$driverBaseUri/session/$browserSessionId/" +
                            'execute/sync'
                        ) `
                        -ContentType 'application/json' `
                        -Body $expandScript
                    if (-not $expandResult.value) {
                        Start-Sleep -Milliseconds 200
                    }
                } while (
                    -not $expandResult.value -and
                    [DateTime]::UtcNow -lt $expandDeadline
                )
                if (-not $expandResult.value) {
                    $labelsResult = Invoke-RestMethod `
                        -Method Post `
                        -Uri (
                            "$driverBaseUri/session/$browserSessionId/" +
                            'execute/sync'
                        ) `
                        -ContentType 'application/json' `
                        -Body $labelsScript
                    throw (
                        "$($surface.Route) did not expose expand control " +
                        "'$expandLabel' after collapsing. Available labels: " +
                        (@($labelsResult.value) -join ' | ')
                    )
                }
                Start-Sleep -Milliseconds 500
            }
            $currentUrl = Invoke-RestMethod `
                -Uri "$driverBaseUri/session/$browserSessionId/url"
            $currentRoute = ([Uri]$currentUrl.value).Fragment.TrimStart('#')
            if ($currentRoute -ne $surface.Route) {
                throw (
                    "Browser smoke expected $($surface.Route) but reached " +
                    "$currentRoute."
                )
            }
            Save-BrowserScreenshot -Name $surface.Screenshot
        }
    Write-Host "BROWSER_SMOKE_ASSERTIONS_PASSED:$Identity"
}
finally {
    if ($browserSessionId -and $driverBaseUri) {
        try {
            Invoke-RestMethod `
                -Method Delete `
                -Uri "$driverBaseUri/session/$browserSessionId" |
                Out-Null
        }
        catch {
            Write-Warning "Could not close Chrome session: $_"
        }
    }
    if ($chromeDriverProcess -and -not $chromeDriverProcess.HasExited) {
        Stop-Process -Id $chromeDriverProcess.Id -Force
    }
    if ($webServerProcess -and -not $webServerProcess.HasExited) {
        Stop-Process -Id $webServerProcess.Id -Force
    }
    Pop-Location
}
