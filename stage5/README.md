# Stage 5

Stage 5 starts the approved training domain model migration while preserving
the Stage 4 application behavior.

Implemented in this slice:

- Athlete **Progress > Profiles** supports private custom spider charts on
  desktop and mobile. Create a named profile with 3 to 12 named axes and
  nonnegative decimal values. Edit, Save, and Cancel are explicit; typing never
  autosaves. Axes can be added or removed while editing, and deleting a profile
  requires confirmation. Values replace the current profile rather than
  creating historical snapshots. Concurrent edits cannot silently overwrite
  a newer saved revision.
- All axes share an automatic ceiling: 5, 10, 20, 50, 100, 200, 500, 1000,
  continuing the 1/2/5 sequence. Zero-only profiles use 5. Charts use stable,
  theme-aware colors, with readable numeric values below the chart. Profiles
  are stored in `users/{uid}/spiderProfiles`; rules restrict access to the owner
  and validate every axis. Blank, negative, nonfinite, or values above `1e100`
  are rejected. No charting dependency is added.
- A responsive authenticated web shell that separates athlete and trainer
  workspaces without introducing roles, claims, permissions, or identity
  changes. Every signed-in user can switch modes from the desktop top-right
  segmented control or the phone navigation drawer.
- Route-driven web context under `/athlete/...` and `/trainer/...`. Direct links
  select the corresponding workspace, while the root route restores the last
  browser selection from `localStorage` and otherwise defaults to Athlete.
- Resilient workout completion at the canonical
  `/athlete/workouts/:instanceId` route. The legacy
  `/workouts/complete/:instanceId` URL redirects without changing instance
  identity. Full paths and queries survive sign-out, profile loading, and
  onboarding redirects, so a refresh or cold start returns to the workout
  rather than home.
- Completed workout entries in athlete and trainer dashboard feeds and the
  client workspace's Schedule, Workouts, and Activity tabs open the recorded
  workout's read-only details. Trainer quick comments and reactions remain
  separate controls.
- Exercise actuals remain intact when scrolling recycles an exercise card;
  recreated cards restore recorded values rather than prescription defaults.
- Workout and climbing timers calculate elapsed time from timestamps, retaining
  partial seconds across pause/resume and catching up after browser suspension.
  Countdown actuals stop at the selected duration. Completion callbacks run
  when the browser next executes; locked-screen alerts are not guaranteed.
- Athletes can change each workout timer's duration using its edit control.
  The trainer's duration remains the default and can be restored explicitly;
  changing duration resets and pauses that timer. Stopwatch timers can also
  become countdowns. Overrides are execution aids for the current screen:
  they survive ordinary rebuilds but are not saved in completion drafts or
  history. Existing elapsed work/rest actual recording remains unchanged.
  Persisting selected targets would require separate draft/result fields and
  validation across generic timers, AMRAP, climbing blocks, and circuit rows;
  it is deferred rather than treating a selected target as elapsed time.
- Dashboard workouts show **Begin** before a draft is saved and **Continue**
  with **In progress** once a device or server draft exists. This reuses existing
  draft data without introducing a separate started status. **Open** is shown
  while progress is loading or cannot be determined; failed lookups expose a
  retry action. The recording page heading shows the
  workout name and scheduled date; **Mark as Completed** finishes the workout.
  Exercises form a continuous list on phones and desktops, with a 3-pixel
  higher-contrast separator and 32 logical pixels of space on either side.
  Adding climbing rows moves the separator and following exercise naturally,
  without viewport-sized gaps or navigation buttons.
- Embedded YouTube players stop receiving pointer input while a dropdown or
  other popup route covers their screen, so selecting a grade or RPE cannot
  click through to the video. Closing the popup restores player interaction
  without reloading it.
- In-progress RPE, duration, and completion notes autosave after a debounce to
  both `localStorage` and the athlete-only
  `workoutInstances/{instanceId}/completionDrafts/current` document. The UI
  reports Saving, Saved, Offline (saved on this device), conflict recovery, and
  retryable failure states.
- Draft revisions are transactionally monotonic. Stale tabs cannot replace a
  newer server revision; startup reconciles valid local/server drafts by
  revision, server timestamp, and a deterministic client-ID tie-breaker, and
  tells the athlete when progress or a conflict was restored. Completion
  atomically writes the immutable result and deletes the server draft, then
  clears the local copy only after success.
- Athlete navigation for Today, My calendar, My programs, Workout history,
  Progress, and Messages. Dashboard **All** starts with the same current-day
  workouts shown by **Today's Workouts**, then groups recent completions,
  comments, and reactions under category headings. Schedule failures remain
  visible with a retry action, independently of the recent activity feed. My
  calendar now uses the athlete-owned date-range query directly instead of
  entering the trainer calendar's enrollment and legacy-migration flow.
- A dedicated My programs workspace backed by signed-in-athlete
  `AthleteProgramInstance` records. It runs the existing conservative legacy
  assignment backfill and renders loading, empty, error, active, completed,
  and cancelled states without creating a parallel enrollment model.
- A Workout history workspace backed by the signed-in athlete's immutable
  terminal records and overdue workout instances, using the existing
  `(athleteId, scheduledDate)` Firestore index.
- An accessible desktop account identity beside the Athlete/Trainer switch.
  It prefers the profile display name, then username, authentication display
  name, email, and finally a non-sensitive signed-in fallback. The text is
  constrained and ellipsized so the desktop header remains responsive.
- Trainer navigation for Dashboard, Clients, Instruction library, Workout library,
  Program library, and Calendar & assignments. Existing roster, library, and
  trainer calendar screens remain wired to their natural destinations.
- A real Trainer Dashboard at `/trainer/dashboard` with one bounded,
  activity feed, newest first within each category. **All** includes headings
  for Completions, Comments, Reactions, and Programs when populated; individual
  category filters remain unchanged. It combines completed workouts,
  workout-thread comments and reactions, and active athlete programs ending in
  the next seven calendar days. Filters cover All, Completions, Comments,
  Reactions, and Programs; Personal bests remains a disabled, clearly labelled
  coming-later filter until comparator and event semantics exist.
- Completed-workout cards expose athlete and workout identity, completion time,
  RPE and duration, latest discussion context, and current reaction counts.
  Trainers can add an inline quick comment and toggle one of the centralized
  coaching reactions. Interactions are additive records and never rewrite the
  completed workout. The first reaction creates its discussion thread and
  completion message atomically, without attempting message reads before
  the thread exists. Browser coverage exercises first reactions, replacements,
  removal, quick comments, and reactions to the latest comment.
- Progress opens a category selector with the implemented Climbing category;
  Messages retains its descriptive empty destination.
- Below 900 pixels, a hamburger drawer exposes the same mode-specific
  destinations and athlete/trainer switch as the desktop NavigationRail.
  Athlete destinations open their actual pages, with a single compact page
  app bar. Trainer mode on phones shows a placeholder until mobile trainer
  tools are implemented; the drawer can switch back to Athlete. Desktop
  trainer destinations remain fully available.
  Account identity, feedback, and sign out remain available in the drawer.
  The root restores the selected mode at every width. Login and onboarding
  do not expose workspace navigation.
- Selecting Climbing preserves the Progress hub in the navigation stack.
  The report's Back to Progress control also works for direct links.
- Athlete scheduling includes enrolled programs and all owned programs,
  including Assignable programs inside folders. Owners can schedule workouts
  for themselves without enrollment; other athletes still require enrollment
  and an active trainer relationship.
- Scheduling date fields keep the selected date and calendar button aligned
  inside an outlined input, including the recurring end date.
- Folder groups in the instruction, workout, and program libraries use
  distinct headers, indented item rows, and space between groups, including
  client-specific sections. Trainer Clients lists up to 50 active program
  instances per client using the security rules' bounded query.
- The athlete dashboard contains today's workouts and the completion,
  reaction, and comment activity feed only. Trainer tools live in the trainer
  workspace; climbing charts live under Progress, not dashboard feature cards.
- `TrainerClientRelationship` as the durable trainer roster and authorization
  boundary.
- Trainer-owned relationship lifecycle operations with active and ended
  states.
- Explicit `ownerId` fields for exercise and workout templates.
- Stable logical exercise headers with immutable execution-content versions.
- Public YouTube source browsing in Exercise create/edit without OAuth. Channel
  IDs, `@handles`, channel URLs, and resolvable legacy custom URLs are resolved
  by an authenticated, rate-limited Cloud Function; API credentials never
  enter Flutter. One server-owned, generation-published Firestore catalogue is
  shared per channel. Trainers page, search, and sort the complete indexed
  catalogue, see indexing/freshness/stale state, then drag or Attach one video.
- YouTube attachment writes use one shared command and publish the canonical
  URL plus non-authoritative display metadata into the next immutable exercise
  version. Replacement/removal is explicit. Private and unlisted videos remain
  unavailable until a future OAuth feature, and Firebase identity is never
  treated as YouTube channel ownership.
- Immutable typed workout blocks and typed authoring editors for standard
  exercises, timed intervals, circuits, AMRAP, climbing circuits, and free
  climbing. Climbing Route is no longer offered when adding a block; existing
  routes remain editable and retain their pinned completion/history behavior.
- **Quick add** creates multiple Instruction Library entries using only names
  and descriptions. Descriptions seed the initial instruction text; videos
  and other details can be added through the normal editor later. If a save
  fails partway through, only unsaved rows remain for retry. Browser coverage
  creates three entries, verifies their stored versions, and edits one through
  the normal editor.
- Quick add is an icon button beside the bottom-right **+** button in the
  Instruction Library.
- Athletes can **Discard progress** from workout recording after confirmation.
  This clears saved results and notes on the device and account, returns to
  the previous screen, and leaves the workout scheduled. A newer save from
  another editor must be reviewed before it can be discarded.
- Workout recording prefills one row per prescribed set. Rep-based circuits
  multiply sets by rounds: three rounds of three sets start with nine rows
  per exercise, separated by round headings. Saved entries are restored as-is;
  headings are shown only when the rows match the prescribed layout. Athletes
  can still add/remove sets. The 50-set limit includes all circuit rounds;
  larger prescriptions show an actionable error rather than truncating rows.
- The **Instruction Library** holds reusable guidance and videos. Workout
  exercises/activities carry prescriptions and can attach those instructions;
  climbing routes, circuits, and free climbing expose
  **Attach instructions (optional)**.
  Attached instruction versions supply their existing guidance and videos;
  climbing editors do not author separate videos. Existing block-level videos
  are preserved when editing/copying and still displayed in pinned history.
  Removing a route's attachment preserves its result identity, grade, target
  attempts, and trainer note. Trainer notes and prescriptions do not depend on
  attached instructions. New standalone route creation remains hidden; existing
  routes can still be edited and copied.
- Climbing circuits prescribe up to 30 stable-ID climbing or rest rows, with an
  optional Instruction Library link, max attempts **per climb**, and notes. Create
  a grades-only circuit without choosing an exercise, or add/remove its link
  later without changing row/result identities. Athletes
  record a completion checkbox, optional note, and optional RPE (1–10) per row;
  partial climb counts and actual attempts are not inferred. **Add rest row**
  inserts a timed recovery step without a grade or climb count. Rest rows count
  toward the 30-row limit but never contribute climbing volume or grades.
  Chained immutable five-row validation receipts keep all prescribed rows
  validated before publication without exceeding Firestore expression limits.
- Free climbing accepts a trainer note and optional Instruction Library link.
  Athlete grade/count result rows are optional; a note and RPE (both optional)
  suffice. It uses one
  reserved built-in result slot when no instructions are attached, rather
  than requiring a trainer-created exercise template.
- Optional trainer-prescribed work/rest countdowns apply per circuit row and
  overall for Free Climbing. Enter positive whole seconds or leave blank.
  Start/pause/reset controls are independent and survive scrolling offscreen;
  clocks are not recovered after leaving/reloading the screen. Reaching
  `Time!` never completes a climb or writes timing actuals. Completed history
  displays the pinned durations without interactive controls.
- New climbing grades are canonical dropdown selections in explicit
  difficulty order: V-scale (`VB`, `V0`–`V17`) or YDS (`5.0`–`5.9`,
  `5.10a`–`5.15d`). New single-route authoring no longer requires color.
  Existing arbitrary grade/color routes remain unchanged in immutable history.
- Climbing result inputs, including unfinished free-row counts, recover from
  athlete-only local/server drafts. Local drafts keep complete inline inputs;
  server drafts store one `climbingInputs/{slotId}` child per climbing slot
  beneath `completionDrafts/current`. Free-climbing rows live in that child's
  `climbs/{rowId}` collection, without the former nine-climb cap; circuit
  prescriptions allow up to 30 climbing/rest rows. Autosave writes only changed
  climb documents alongside the revision/client-ID headers. Recovery verifies
  row count, ordering, identities, and revisions.
  Successful saves retain a detached acknowledged snapshot; subsequent
  autosaves read the server revision header and reuse it while that revision
  is unchanged, rather than rereading every climb on every edit.
  The authenticated `prepareFreeClimbingCompletion` callable validates free
  climbs against the pinned slot and seals immutable results and summaries.
  A final rules-validated transaction checks the seal's draft revision,
  writes the remaining actuals, marks the workout completed, and removes
  draft headers. Retried backend cleanup removes nested draft documents.
  Failed preparation/finalization leaves the workout scheduled and recoverable.
  Completed details retain the original prescription and
  pinned exercise instructions/media after newer versions are published.
- Stable exercise-slot IDs that pin both the logical exercise ID and immutable
  exercise version for every occurrence.
- Workout completion actuals keyed by slot ID so repeated exercises are
  unambiguous.
- Activity prescriptions use optional positive whole-number sets/reps and
  nonnegative whole-number weight in pounds. Generic reps-mode activities
  require actual reps and weight on completion; prescriptions prefill those
  fields, but explicitly cleared or unfinished inputs stay recoverable in
  drafts and cannot be finalized. Actual reps may explicitly be `0` for an
  unsuccessful attempt; blank fields are never converted to zero. Sets remain
  optional and positive. Weight
  `0` means no added weight, not the athlete's body mass.
  Completion highlights invalid fields with red outlines and short inline
  errors, expands the affected exercise, and scrolls to the first invalid field.
  Invalid or incomplete numeric input continues to autosave as raw draft text.
- Progress > Exercise progress lists generic activities from all workout
  categories, including mixed climbing workouts. Temporarily select activities
  across workouts/programs to combine all their recordings in the chosen date
  range. Sources retain pinned workout version and slot identity; no automatic
  movement matching or saved grouping is introduced. Reps, weight (lb), and
  recorded duration have separate charts; points are recorded completions,
  oldest to newest, rather than a continuously scaled date axis.
  Each chart uses numbered axes and grid lines scaled to its selected recorded
  values, preserving a real zero baseline rather than fixed rep/load limits.
  Explicit zero-rep attempts appear at the reps chart's zero baseline,
  including when all selected results are zero. The weight chart shows the
  recorded attempted load, not a successful-lift personal best. History links
  open pinned completed workouts. Missing values are not zero; AMRAP rounds
  remain contextual history. Per-set logging, volume, estimated 1RM, and
  canonical movement identities are not inferred from existing records.
  The exercise-progress browser canary records a fresh numeric completion,
  combines it with two seeded historical completions, checks the reps and
  weight charts inside the visible viewport, opens a pinned chart point, and
  captures separate selector and chart screenshots after rendering settles.
- The pre-production integer-schema reset deliberately discards incompatible
  completions and affected generic drafts instead of converting free text.
  Run `node scripts\reset-incompatible-activity-data.js --project mercedes-app-11ce2`
  from the repository root to inventory exact affected records without writing.
  Append `--apply --allow-production` to execute an explicitly authorized reset.
  It clears obsolete text prescriptions while preserving template IDs,
  activity structure, compatible history, and unrelated data. Incompatible
  mixed-workout completions are deleted as a whole, including climbing results.
  Ownership, update-time checks, and a fresh post-reset inventory guard writes.
  Snapshot-backed completions are hydrated from their referenced generation;
  missing or corrupt generations abort inventory rather than deleting history.
- Shared stable tags, type-scoped flat folders, and immutable copy provenance
  for exercise, workout, and program headers. All three Trainer libraries now
  expose folder CRUD, safe move-to-Unfiled deletion, item move/tag editing,
  multi-tag filtering, visible tag chips, item counts, and accessible
  independently collapsible sections.
- Web collapse state is retained per authenticated user, library type, client
  scope, and folder in `localStorage`; mobile retains it in memory.
- Trainer-owned workout and program headers support nullable
  `clientAthleteId`. Active-relationship validation guards create and scope
  mutations in both repositories and Firestore rules. Null remains the legacy
  shared-library default, and exercises remain trainer-global.
- Workout and program libraries render one non-duplicating shared/client
  partition, with folders nested inside each client scope. Only explicit
  header scope is used; names and assignment side effects are never inferred.
- Active-relationship checks for new enrollments and workout assignments.
- First-class athlete-owned `AthleteProgramInstance` records with pinned source
  program versions, lifecycle dates/status, and explicit `subscribed` or
  `copied` relationship modes.
- Atomic, idempotent program materialization: the program instance and every
  scheduled workout are committed together, and each workout references the
  first-class instance while retaining the legacy assignment ID alias.
- Confirmation-gated subscription-to-copy conversion for structural
  customization. Deleting subscribed workouts uses a delete-specific warning
  about stopping program updates, not a request to create a copy; unlinking
  still happens before deletion to prevent updates restoring removed workouts.
  Calendar mutations and subscription unlinking use the device's local day:
  today's scheduled workouts remain removable after UTC midnight, while past
  days and completed history stay protected. If a server-propagated UTC
  timestamp expires early (or a fall-back day lasts 25 hours), the authenticated
  `repairWorkoutLocalDay` callable repairs only today's authorization timestamp
  using server time and a bounded device UTC offset. It verifies ownership and
  an active relationship for trainer requests; it cannot change the scheduled
  date, terminal workouts, or legacy records without `scheduledAt`. Existing
  Firestore deletion rules are unchanged.
  Also supports recoverable unlink-to-copy when a trainer-client
  relationship enters its `ending` state. New assignments are blocked before
  unlink batches run, and retries finish the transition to `ended`.
- Authoritative Cloud Function propagation for each newly published immutable
  program version. Active subscribed athlete program instances reconcile only
  current/future scheduled workouts by stable program-entry ID. Additions,
  removals, substitutions, ordering, and schedule changes are applied using
  each referenced workout template's latest published version, without touching historical/completed workouts or
  athlete-authored completion and communication data.
- Publishing a workout also updates unstarted current/future scheduled
  instances of that exact template, without republishing their programs.
  This covers standalone/recurring assignments and both subscribed and copied
  programs. Copied programs freeze their schedules, not referenced workout
  contents; a separately copied workout has its own template ID and remains
  independent. A creation/rescheduling trigger refreshes late assignments
  made from older program entries and workouts that become eligible after a
  schedule change. Program reconciliation cannot downgrade workout contents.
  Server propagation uses the existing UTC-day cutoff, checks program/template
  ownership and active trainer-client relationships, and skips inactive
  program instances, saved completion drafts, prepared climbing seals,
  recorded actuals, and terminal/history records. Updates are transactional,
  paginated, retry-safe, and audited on the published workout version.
- New completion drafts record their source workout template/version.
  Draft saves, climb sealing, and final completion reject stale editor versions
  instead of applying old results to changed exercises. Device-only progress
  is retained on a version conflict; discarding it and reopening the updated
  workout requires explicit confirmation. Older drafts without a source pin
  remain readable; server-saved drafts still prevent propagation.
- Retry-safe propagation audit state on program versions and athlete program
  instances (`pending`, `running`, `complete`, or `failed`), including target
  and applied versions, attempt timestamps, errors, and mutation counts.
- Firestore rules and indexes for relationship-scoped mutations.

Compatibility behavior:

- Existing exercise documents resolve as synthetic version 1. Owners may run
  the idempotent repository backfill, while the first edit atomically preserves
  legacy content as version 1 and publishes the edit as version 2.
- The web app runs that owner-verified backfill automatically after sign-in;
  failures surface through the app entry error state rather than being ignored.
- Loading the roster materializes missing durable trainer-client relationships
  from active legacy enrollments. The owner-scoped migration is idempotent,
  excludes personal self-enrollments, tolerates missing or later-changed program
  headers, and never reactivates an explicitly ended relationship. Migration
  failures stay within the roster instead of blocking sign-in.
- Existing array-backed and prescription-subcollection workout versions resolve
  as standard exercise blocks. Missing exercise versions resolve as version 1,
  and deterministic legacy slot IDs use array position or the persisted
  prescription order so old occurrences remain stable without rewriting
  immutable versions.
- New typed versions stage an immutable manifest plus stable-ID block and slot
  children, then atomically seal the complete snapshot and advance the template
  header. Firestore rules validate manifest ID uniqueness, block cardinality,
  completeness, and each owner-scoped exercise-version pin. The checked
  `climbingSlotIds` manifest requires circuit/free actuals at completion;
  earlier versions retain their existing completion requirements.
- Workout versions support up to 50 blocks and 50 exercise slots. New manifests
  retain `typedWorkoutBlocksV1` with `validationFormat: chainV1`: immutable,
  ordered receipts verify every block/slot child, and publication checks the
  final receipt. Draft replacement similarly proves all children were removed
  before deleting its receipts and reusing the version number.
  This avoids Firestore's 10 document-access calls per operation / 20 per batch;
  it does not change existing climbing-row limits.
- For pinned workouts larger than nine slots, completion and saved inputs use
  immutable `validationSnapshots/{generation}` children and a receipt for each
  pinned slot. The final transaction references the fully checked generation
  (`validatedSnapshotV1` actuals / `inputSnapshotId` drafts), rejecting missing
  required results, foreign pins, inline climbing in ordinary inputs, and
  changed workout references. The pinned slot count, not the client's format,
  requires snapshots above nine slots. Free-climb rows remain separate documents:
  each row and its unique ordered receipt are written atomically, and the last
  row receipt proves completeness before a slot can be sealed.
  Earlier published versions, drafts, and result formats remain readable.
  Generations are retained for integrity; interrupted attempts never become
  current. Larger workouts require more reads/writes, not larger rule batches.
  Firestore's 1 MiB per-document limit still applies to individual inputs and
  workout manifests.
- Existing list-backed completion actuals remain readable. Athlete-owned
  migration maps unique exercises, and complete repeated-exercise result sets,
  to pinned slot IDs; ambiguous partial repeated-exercise results are rejected
  rather than guessed.
- New and edited completions persist immutable-addressed
  `slotResults/{slotId}` documents. Repository ownership checks require the
  instance athlete, completion transitions are transactional, and Firestore
  rules require every result to match both the parent result index and pinned
  workout slot. Legacy synthesized slot IDs and Stage 4 list writes remain
  readable and migratable.
- Workout draft schema version 1 is intentionally extensible through stable
  slot IDs. RPE, duration, notes, recovery position, and circuit/free-climbing
  inputs now recover without changing the existing generic-actual behavior.
  Invalid schema or identity data is rejected and the unsafe local copy is
  removed with a visible warning.
- Existing exercise and workout documents without `ownerId` derive ownership
  from `createdBy`; owner mutations backfill `ownerId`.
- Owner library queries remain keyed by `createdBy` so existing Stage 4
  documents remain visible.
- Existing enrollments and assigned content remain readable after a
  relationship ends, but new assignments require an active relationship.
- Existing `programAssignmentId` groups remain readable. An athlete-owned,
  idempotent backfill creates conservative independent copies and adds
  `athleteProgramInstanceId` references without rewriting historical results.
- Legacy workouts without the immutable `scheduledAt` authorization field
  remain readable but cannot be structurally changed by clients; a trusted
  administrative migration is required before those records become mutable.
- Trainers may manage only current or future incomplete workouts while the
  relationship is active. Completed and past workouts remain historical;
  athletes must explicitly convert subscriptions before structural changes.
- Athlete Calendar and My Schedule now share the trainer-style monthly grid.
  Select a day to see workout names, program/status, and a direct Begin
  button or clickable workout row. Completed workouts open their details;
  today/future scheduled rows retain reschedule/cancel/delete actions.
- Signed-in template reads remain compatible with Stage 4 while assigned
  workout detail resolves its pinned immutable workout/exercise versions;
  owner-only template writes are enforced.
- Exercise notes remain keyed to the stable logical exercise ID, so they follow
  the exercise across versions.
- Existing headers without library metadata resolve with empty tags, no folder,
  and no provenance. The next owner organization mutation writes the new fields
  without rewriting immutable template versions.
- Existing untyped `programFolders` remain program folders. The collection name
  and IDs are retained for compatibility, while new folders carry an
  `itemType` discriminator and cannot be assigned across owners or types.
- Copy operations atomically record source template ID, source owner, pinned
  source version, timestamp, and copier. Provenance cannot be changed later.
- Legacy program entries without stable IDs resolve to deterministic
  `legacy-{sortOrder}` identities. New builder entries receive stable IDs before
  publication, and assigned workouts persist the ID and source order.
- Legacy athlete program instances without propagation fields read as
  `complete` at their recorded source version. Legacy assignment backfill
  remains conservative copied mode and is never enrolled into propagation.

Subscription propagation is server-authoritative: clients can request only a
`pending` job as part of the atomic program-version publish. They cannot mark a
job complete or mutate propagation audit fields. The retried Firestore create
trigger verifies program/workout ownership and the active trainer-client
relationship before every write. Ending or ended relationships, copied
instances, unlinked content, past workouts, and terminal workouts are skipped.
The Functions manifest adds only the repository test command and does not add,
remove, pin, or update any package, so the license notices and tooling
version/lock inventories are intentionally unchanged.

## Workout recovery limits

Browser-local recovery uses origin-scoped `localStorage`; no cookies are used.
It is a small typed fallback rather than an unlimited offline database, and a
user who clears site data, changes browser/profile, or uses private browsing
can lose the device copy. Firestore is authoritative across devices once
reachable. The app performs a best-effort lifecycle flush when the page is
hidden or backgrounded, but correctness does not depend on unload events.

The Flutter service worker may cache application assets, but it does not own,
merge, or guarantee workout drafts. A mobile operating system may evict a tab
or process at any time and the app cannot prevent that eviction. Recovery from
the local/server draft is the guarantee. A first-time offline visit that has
neither cached app assets nor a local draft cannot be recovered.

## Browser login smoke test

Integration targets use `flutter drive -d web-server`: Flutter serves the
app, and only the WebDriver-controlled browser executes it. Do not switch
to `-d chrome`, which also launches a resident test app and can create
competing draft writers against the same emulator fixtures.

The unified integration suite includes `workspace_surfaces_canary_test.dart`.
It retains the legacy identity, populated dashboard/library/calendar, dashboard
control-state, and collapse/expand checks. It also exercises every phone drawer
destination, selected state, mode switching, and the Progress category hub and
direct climbing route. After functional assertions pass,
it captures the 14 legacy expanded/collapsed workspace screenshots alongside
the climbing screenshots in the same validation artifact directory. Both
browser paths use headless Chrome; no visible test window is expected.
Additional phone captures cover both mode dashboards and drawers plus athlete
progress categories and climbing charts.
The exercise-types integration scenario also captures the standard, timed,
legacy climbing-route, and AMRAP cards plus completion details after verifying
the persisted results. These captures use
the completed workout's real read-only UI and settled frames, not synthetic
screens or an additional browser execution.
Surface diagnostics are enabled by the debug/emulator login seam for both
manual and automatic login; enabling them does not enable automatic login.
The dashboard's seven-day program-ending window uses calendar dates, not
168 elapsed hours, so daylight-saving changes do not hide boundary-day programs.

Stage 5 has browser integration coverage that starts the Flutter web app in
Chrome against local Firebase Auth and Firestore emulators and signs in through
the real login and bootstrap path. Both identities verify their accessible
header identity. The athlete run also navigates to and verifies seeded
first-class program instance data, completed workout history, and the
athlete-owned calendar query before capturing each surface.

Prerequisites:

- Flutter 3.41.2 with Chrome installed.
- ChromeDriver is resolved automatically for the installed Chrome major. An
  explicit `-ChromeDriverPath`, `CHROMEDRIVER_PATH`, or `PATH` driver takes
  precedence; otherwise the official Chrome for Testing driver is downloaded
  once and reused from
  `%LOCALAPPDATA%\Copilot\Mercedes\ChromeDriver\<major>\<version>\<platform>\`.
- Firebase CLI 15.15.0 and a Java runtime supported by the Firestore emulator.
- Windows Developer Mode enabled before the initial `flutter pub get`, because
  Flutter plugins require symbolic-link support.
- Ports 9099 (Auth) and 8080 (Firestore) available locally.

From the repository root, run:

```powershell
.\stage5\tool\run-browser-login-smoke.ps1
```

The script starts clean emulators, creates two non-secret deterministic
identities, seeds their bootstrap profiles, active trainer-athlete
relationship, an athlete program instance ending in seven days, a current
calendar workout, a completed historical workout, and its discussion and
reaction activity. It then runs the selected identity in Chrome's 1280x800
desktop viewport and shuts the emulators down:

| Role | Emulator email | Emulator password |
| --- | --- | --- |
| Trainer | `browser-smoke-trainer@mercedes.test` | `BrowserSmokeTrainer123!` |
| Athlete | `browser-smoke-athlete@mercedes.test` | `BrowserSmokeAthlete123!` |

Run the same login/bootstrap assertion as the athlete with:

```powershell
.\stage5\tool\run-browser-login-smoke.ps1 -Identity athlete
```

Each run seeds both identities and the relationship, signs in only the
selected identity, and opens that run's workspace route. Identity selection is
test context only: it does not represent a role or permission.
No real Firebase or Google credentials are required.
Google OAuth is deliberately not automated because its external consent UI is
not deterministic in the Firebase Auth emulator. Instead, the local-login
button is compiled in only when explicit browser-smoke and emulator flags are
present in a debug build; release builds cannot enable it.

### Screenshot artifacts

After the real login, route, workspace, identity, and data assertions pass, the
runner captures deterministic 1280x800 PNGs under the selected artifact
directory. A direct athlete integration run produces:

```text
stage5/test-artifacts/browser-login/
  athlete-header-identity.png
  athlete-my-programs.png
  athlete-workout-history.png
  athlete-calendar.png
  trainer-header-identity.png
  trainer-dashboard.png
  trainer-clients.png
  trainer-exercise-library.png
  trainer-exercise-library-collapsed.png
  trainer-workout-library.png
  trainer-workout-library-collapsed.png
  trainer-program-library.png
  trainer-program-library-collapsed.png
  trainer-calendar-assignments.png
```

The trainer run verifies the unified Dashboard feed and filters, active client
roster, grouped/tagged exercise, workout and program libraries, each library's
collapse/expand control, client-specific workout/program sections, and
Calendar/Assignments against deterministic emulator records. The Dashboard
assertion covers the exact program-ending, reaction, comment, and completion
event sequence.
Screenshots are diagnostic artifacts rather than golden assertions.
The runner drives the real Flutter application through ChromeDriver and the
emulator-only login seam. Successful screenshot directories must remain in the
worktree after validation; they are gitignored and must not be committed.

`integration_test/workout_climbing_canary_test.dart` adds real-UI trainer
creation/edit/publication of **Climbing Circuit** and **Free Climbing**, and
athlete recovery/completion/history against deterministic emulator fixtures.
It verifies grades-only circuit creation, optional exercise linking with stable
row/result IDs, per-row and overall countdown controls, and pinned durations.
Its fixture includes both grading systems, a newer published version, and a
second free-climbing block completed without any climb rows. It verifies
compact Grade/Attempts/Sent entry, per-climb notes, server draft recovery,
immutable version/block documents, and stable-slot actuals.
Role-specific tests skip the other identity. Its screenshots are
`trainer-climbing-authoring.png`, `athlete-free-climbing-entry.png`, and
`athlete-climbing-history.png` in the runner's selected artifact directory.

The workout-recovery canary also captures `athlete-workout-continue.png` after
saving a draft and returning to the dashboard, verifying the Begin-to-Continue
transition against real Firestore draft data.

Browser tests use one headless Chrome instance per invocation. No
foreground-window acknowledgment or user interaction is required.
The shared workspace fixture uses yesterday's completion and discussion
activity, keeping historical records inside the athlete dashboard's rolling
seven-day window. Workspace checks verify today's schedule in athlete All
and every populated category heading in both dashboards.

Flutter Web's semantics DOM does not reliably propagate ChromeDriver element
clears into `TextEditingController`, or native pointer gestures into
`Draggable`/`DragTarget` lifecycles. Native search, Attach, and drag behavior is
therefore covered by widget tests. The emulator-backed YouTube mutation canary
uses a debug-web, emulator, release-canary-query, and fake-catalogue-gated
action/status bridge to reset the actual Flutter search controller, invoke the
same attachment/save commands, capture rendered screenshots, and verify
immutable Firestore versions. The bridge is browser-test infrastructure only
and is unavailable in production builds.

The shared resolver validates the ChromeDriver major before launch, downloads
only over HTTPS from the official Chrome for Testing metadata and artifact
hosts, safely extracts under a locked temporary cache directory, and atomically
promotes a valid driver. `tooling-config.json`, `tooling-lock.json`, and
`tooling-versions.md` remain unchanged because no repository tool version is
pinned: the runtime driver intentionally follows the locally installed Chrome
major. ChromeDriver's existing BSD-3-Clause notice remains in
`THIRD_PARTY_NOTICES.md`.

The former manual-focus workaround is obsolete now that browser automation
uses a single headless Chrome instance.
Browser condition waits share a bounded 20-second deadline with their Flutter
pumps, so a slow frame is not rejected by a separate two-second cutoff. An
explicit shorter pump deadline is still supported and cannot exceed the
remaining condition deadline.

## Release authorization contract

Stage 5 web releases must deploy the client and its Firestore authorization
contract as one ordered release. Pass an explicit Firebase project ID or CLI
alias:

```powershell
.\deploy.ps1 `
  -Target web `
  -StageDir stage5 `
  -Environment prod `
  -Project prod
```

The script deploys Functions, Firestore rules, and indexes first with
`--force`, waits until every composite index in `firestore.indexes.json`
reports `READY`, and deploys Hosting only after that gate succeeds. The force
flag is the explicit Firebase CLI acknowledgement of the existing
failure/retry policy on the retryable, idempotent
`onProgramVersionPublished` propagation function; it does not bypass
application authorization or validation. `scripts/verify-web-deploy-contract.ps1`
is part of Stage 5 validation and fails if this acknowledgement, ordering,
explicit project requirement, or repository Firestore configuration is
removed. A Hosting-only release is not a complete Stage 5 release because new
client queries can depend on newer rules and composite indexes.

Authorization coverage is layered:

1. Firestore emulator tests execute the exact Dashboard, Calendar, My Programs,
   workout history, discussion/reaction mutation, and legacy-backfill query
   shapes. Fixtures include modern records, legacy records missing newer
   optional fields, ended relationships, and another athlete's data; authorized
   scoped queries must succeed while cross-athlete queries must fail.
2. Stage validation checks the combined deployment contract above. Release
   operators must select the intended Firebase project explicitly and review
   the active alias before deploying.
3. The deployed-environment canary uses dedicated non-personal trainer and
   athlete Auth accounts plus deterministic synthetic documents in the
   reserved `release-canary-` namespace. It exercises the real deployed app's
   login and header identity; the trainer's unified Dashboard, Clients,
   Instruction Library, Workout Library, Program Library, and
   Calendar/Assignments; and Athlete Calendar, My Programs, and Workout
   History. Every backend-backed surface must expose its exact seeded content;
   permission, application, missing-data, and empty-state results fail before
   screenshots are accepted.

Firebase environments are separate projects rather than Hosting preview
channels sharing one backend. The repository declares `dev`, `staging`, and
`prod`, pins only the existing production ID, removes the dangerous default
alias, and fails closed while development or staging is unprovisioned. Web
builds for non-production projects require explicit Firebase SDK values from
environment variables. The canary login form is compiled only with
`-EnableReleaseCanaryLogin` and is then exposed only at
`?release-canary=1`; no credentials are embedded in the application.
Production canary builds and runs require separate explicit opt-ins.

The complete manual provisioning, secret configuration, staging validation,
canary, cleanup, parity, and production promotion flow is documented in
`../docs/release-process.md`. Creating cloud projects, enabling billing/APIs,
deploying, and creating canary accounts remain explicit operator actions; no
cloud resources are modified by local validation.

Before deploying the public YouTube browser, enable YouTube Data API v3 in the
target Firebase project's Google Cloud project and set the server key with
`firebase functions:secrets:set YOUTUBE_API_KEY --project <project-id>`.
Restrict the key to YouTube Data API v3, then confirm metadata with
`firebase functions:secrets:get YOUTUBE_API_KEY --project <project-id>`;
this command does not reveal the value. `deploy.ps1` fails closed when the
secret is unavailable and deploys Functions/rules/indexes before Hosting.
No key or secret version is committed. The callable never uses `search.list`:
it indexes the uploads playlist in 50-video chunks and batches `videos.list`.
Transactional leases deduplicate refreshes; active generations remain visible
until the next generation publishes atomically. Incremental refresh stops at
known uploads, full revalidation runs at least every 25 days, and stale active
data remains available on quota/upstream failure. The 10,000-unit project
quota is protected by an 8,000-unit shared daily budget, a 200-unit per-user
daily budget, 30 callable requests per user per hour, and a 10-instance cap.
`cleanupYoutubeCatalogues` removes metadata older than 30 days daily. See
`../docs/release-process.md` for policy sources, costs, observability, setup,
deployment, and rollback.

Operators should use the guarded setup workflow rather than copying secret
values through custom shell commands:

```powershell
.\scripts\setup-youtube-production.ps1 -CheckOnly
.\scripts\setup-youtube-production.ps1
```

Check-only mode is read-only and fails with actionable diagnostics. Interactive
mode verifies project/manifest access and clean-main integration, requires
locked Functions dependencies and local `tsc`, requires an exact confirmation
before a guarded `npm ci` when they are absent, and delegates secret entry to
Firebase CLI. On Windows, both setup and `deploy.ps1` first verify real
non-elevated symlink capability for Flutter plugins. If it fails, run
`start ms-settings:developers`, turn on Developer Mode, and retry; check-only
mode never opens Settings. The Firebase dry run does not release Functions or
Firestore revisions, but it may enable required service APIs, create
service identities, or prepare IAM, so the script identifies it as a
cloud-preparation mutation with its own exact confirmation. Actual deployment
remains separately gated; both prompts default to no.

Screenshots remain useful diagnostics for layout and identity rendering, but
they are supplemental: they cannot establish that deployed rules and indexes
match the client query contract.

## Complete stage validation

Copilot's repository-local stage completion skill lives at
`.github/skills/stage-completion-testing/SKILL.md`. Its validation entry point
automatically runs the full Flutter suite, analyzer, Firestore rules suite,
backend function tests, and
every browser integration scenario for both emulator identities:

```powershell
.\scripts\run-stage-validation.ps1 -Stage stage5
```

Browser scenarios build the existing Functions package and run Auth,
Firestore, and Functions emulators together so callable completion and
recursive draft cleanup are verified without contacting production.

The script writes browser output to a unique
`stage5/test-artifacts/stage-validation/<UTC timestamp>-<run ID>/` directory
and prints that absolute directory plus every artifact path before it exits,
including on failure. Direct browser-smoke commands continue to use the
stable `stage5/test-artifacts/browser-login/` paths above.

### Browser validation boundary (2026-10-03)

The single permitted emulator-backed YouTube mutation canary built and seeded
successfully, then stopped before feature navigation while waiting for trainer
authentication/header identity. The retained screenshot shows the release
canary login form with the trainer email populated and authentication
incomplete:

`stage5/test-artifacts/release-canary/20261003T214456Z-886d590d/trainer-failure.png`

No YouTube catalogue, thumbnail, attach, save, reopen, or backend-metadata
browser assertion ran. The canary was not retried. The stage-validation script
has no supported non-browser-only mode, so it was not invoked afterward; its
unit/analyzer/rules matrices were run through their focused entry points
instead. The artifact is retained and gitignored.

The recurring blocker was traced to WebDriver typing through Flutter Web's
transient semantics password input. Release-canary mode now exposes a narrow
DOM event bridge that invokes the normal Flutter/Firebase authentication path
without populating the semantics-backed fields. Credentials are removed from DOM
attributes synchronously and authentication is not bypassed. This correction
has focused non-browser coverage but remains browser-unverified under the
no-retry boundary above.

An explicitly authorized rerun on 2026-10-03 proved the authentication fix:
the trainer identity header rendered and was retained at
`stage5/test-artifacts/release-canary/20261003T220501Z-00f03ae3/trainer-header-identity.png`.
The run then stopped on the dashboard's visible `All` filter because replacing
semantics-based login had also removed the harness's earlier semantics
activation. The retained failure artifact is
`stage5/test-artifacts/release-canary/20261003T220501Z-00f03ae3/trainer-failure.png`.
The harness now activates Flutter semantics immediately after authentication.
No YouTube browser assertion ran in that bounded rerun.

A final authorized emulator run reached the YouTube editor and visibly rendered
the complete three-video fake catalogue, `3 videos indexed`, and fresh-cache
state in
`stage5/test-artifacts/release-canary/20261003T220804Z-2472d08a/trainer-failure.png`.
The run stopped because the harness treated WebDriver's already-unwrapped text
result as `{ value: ... }`. Both affected text assertions now consume the
returned string directly. Search/sort, attach, thumbnail, save/reopen, and
backend-metadata browser assertions remained beyond that run's boundary.

One further explicitly authorized run rendered the same complete/fresh
catalogue at
`stage5/test-artifacts/release-canary/20261003T221231Z-d2ea8acb/trainer-failure.png`
but demonstrated that Flutter's painted text is not exposed through
`document.body.innerText`. Catalogue progress/freshness and reopened-thumbnail
checks now query Flutter semantics labels, matching the existing video and
control assertions. No further browser retry was performed.

The next explicitly authorized run passed catalogue progress/freshness,
complete-catalogue view-count sorting and search, drag attachment, save, and
backend immutable-version metadata. Its retained
`stage5/test-artifacts/release-canary/20261003T221608Z-cdc0c131/trainer-exercise-youtube-drag.png`
shows the canonical URL and 16:9 preview. The run stopped after reopening
because the harness appended `@release.canary` to the channel value restored
from preferences. Reopen now navigates away first and channel entry uses
replace semantics, preventing the duplicate handle. The retained boundary is
`stage5/test-artifacts/release-canary/20261003T221608Z-cdc0c131/trainer-failure.png`.

The next authorized run at
`stage5/test-artifacts/release-canary/20261003T222005Z-88be800a/trainer-failure.png`
confirmed the replaced channel value, catalogue reload, persisted canonical
URL, and reopened 16:9 preview. It stopped because the harness queried the
catalogue-card semantics label rather than an attached-preview label. The
preview now exposes explicit attached-video and canonical-open semantics, and
the harness asserts those labels directly.

After switching the reopened-preview capture to a real WebDriver wheel action,
the complete emulator canary passed on 2026-10-03. The retained artifact
directory is
`stage5/test-artifacts/release-canary/20261003T223819Z-eaced305/`; it contains
trainer and athlete identity/surface captures plus
`trainer-exercise-youtube-drag.png`,
`trainer-exercise-youtube-reopened.png`, and
`trainer-exercise-youtube-select.png`. The run verified complete/fresh
catalogue state, server-side search and view-count sorting, drag and select
attachment equivalence, 16:9 fallback preview and controls, save/reopen, and
immutable backend metadata using emulator-only fake YouTube data.

The desktop-sized viewport is the current smoke-test baseline. After navigation
and responsive layouts stabilize further, add a phone-sized viewport (for
example, 390x844) as a separate run of the same authentication assertion rather
than adding UX assertions to this smoke test.

Full browser E2E remains deferred until the UX stabilizes. That later suite
will cover trainer/athlete contexts, relationships, enrollments, assignment,
propagation, immutable history, and responsive workflows with isolated seeded
data and failure artifacts.

## Web workspace follow-ups

Athlete Progress (`/athlete/progress`) is the category hub, including for
existing external links. It offers **Climbing**, **Exercise progress**, and
**RPE Progress** (`/athlete/progress/rpe`). Nested routes keep Progress selected
in both the rail and drawer. As with other progress pages, trainers using their
athlete workspace see their own workouts, not a client's private data.
Climbing progress includes completed workouts of any type whose pinned version
contains a climbing route, circuit, or free-climbing block. Only those blocks
contribute climb results; ordinary exercises in mixed workouts do not.
The explicit types **Climbing - Power**, **Climbing - Endurance**,
**Climbing - Conditioning**, and **Climbing - Limit** also continue to count as
sessions even without climbing blocks or recorded climbs. Existing completed
general/legacy workouts with climbing blocks are included without migrating or
rewriting their history. The page reports sessions, recorded
climb volume and canonical grade distribution, highest recorded
individual-climb grades, recorded attempts, and circuit whole-row
completion trends against pinned workout versions. The view supports Last 7,
14, and 30 days, Last 12 months, and an inclusive custom range of 1 to 366 days.
Dates use actual completion timestamps in the viewer's local timezone, not
scheduled dates. Summary cards compare the immediately preceding equal-length
period. Three line charts show the highest recorded individual-climb grade,
total recorded climb volume across grading systems, and volume broken down by
the selected grading system's grades. **Chart interval** selects Day, Week
(default), Month, or Year independently of the date range. Calendar weeks
start on Monday, months on the first, and years on January 1; the first and
last intervals are clipped to the selected range. Interval changes regroup
already-loaded results without refetching or changing summary comparisons.
Grade legend chips toggle individual lines. Missing observations leave gaps,
not invented grades or climb counts; empty activity weeks have zero volume.
Overlapping dots are separated horizontally within their interval, with stable
ordering and unchanged vertical values. Lines retain their true coordinates;
tooltips and workout drill-down retain the actual interval and values.
Chart points and circuit/route records open immutable completed detail.
The UI contains labels, values, filters and workout data, not methodological
paragraphs or an optional explanation panel. The phone home links to the same
responsive view; climb-grade line charts fit the phone width without horizontal scrolling.
The grade pie uses actual recorded climb counts (not workouts or attempts) for
the selected workouts, grading system, date range, and sent/all filter. Missing
results are not inferred, and different grading systems are never compared.
Both climbing progress and RPE Progress show overall workout effort on a fixed
1–10 scale. Each included completed workout contributes its overall RPE once,
even when climb results are missing; grade and sent filters do not change RPE.
Calendar interval averages preserve fractional values in the chart, display
two decimal places, and open details containing every contributing workout's
exact RPE (including same-day completions) and immutable history link. Missing
RPE is not zero; empty intervals leave gaps. Long timelines scroll horizontally
with readable dates and accessible interval details.
RPE Progress defaults to the last 30 days, weekly intervals, and all workouts
selected. It supports the same presets and custom 1–366 day ranges, plus
independent selection of one or more completed workout instances across every
workout type. Duplicate names/templates remain distinct histories. Individual
workouts and ordinary programs named Individual workouts remain distinct.
Reads are scoped to the signed-in athlete and bounded by completion timestamps;
overall RPE does not require pinned exercise results or write historical data.
**Sent climbs only** is off by default. It filters individual climbs in the
charts, summaries, comparisons, and source lists to confirmed sends; completed
circuit prescriptions still contribute their known volume. Each logged climb
counts once, not once per attempt. Highest grades do not infer circuit sends.
**Choose workouts** provides checkboxes only for eligible climbing completions in
the selected date range. All are initially included, regardless of
program or independent assignment; excluding a workout recalculates current-range
charts, summaries, and source lists locally without mutating it or refetching.
Include/exclude-all actions and an explicit no-selection state are provided.
Workouts are organized into collapsible groups by their recorded workout type,
including general/legacy types when they contain climbing blocks.
Each tri-state group checkbox controls all
workouts of that type across programs and independent assignments, in the
selected date range. Individual checkboxes remain available.
Each dated workout shows its program name or **Independent workout** and its
recorded climb count, without a redundant period label. Changing the date range reloads the
report and refreshes the available workout list. Comparison-period workouts
are never listed, and workout selection does not alter those comparisons.
Assignment-linked and legacy versioned workouts retain
their program context; ad-hoc authorization containers do not imply membership.
Missing or access-restricted historical program names are labeled explicitly
without discarding the completed data.
Selections stay in the current view when changing ranges or refreshing and
are keyed by both athlete and instance identity. Workout labels use current
library titles for recognition; all metric inputs use pinned versions/results.

**Completed workouts by type** replaces the bottom Source workouts list with
a pie chart and a percentage/count legend. Each selected completed workout
eligible for climbing progress contributes once, using its recorded instance
workout type. Only the current date range contributes; preceding-period
workouts do not. Workout selection updates the distribution locally, while
grading-system, chart-interval, and sent-only controls do not change it.
Workout details remain accessible through the workout selector and chart
drill-downs.

Exercise classification remains reserved versioned metadata, not a UI choice.
New exercises use `ExerciseType.other`; adding an existing exercise to a
workout retains its version reference without changing its library metadata.
Exercise block choices and recording prescriptions are independent of this
classification and remain available.

V-scale and YDS are never converted or averaged. Explicit single-route and
per-climb Free Climbing `sent` results establish sent grades. Completed circuit
prescriptions contribute recorded volume, not confirmed sends. Unchecked
circuit rows may contain unknown partial work and omitted results are not zero.
Legacy grade/color routes are disclosed but excluded from ranked metrics.
Route attempts describe that workout, not cumulative attempts across sessions.
Circuit comparisons stay within the same template/version/block.

Free Climbing completion records one climb per compact row: Grade, Attempts,
and Sent on the first line, with Notes beneath. Add climb immediately adds a
row with one attempt, not sent, and the previous grade (V0 initially); the
single grade dropdown includes both V-scale and YDS. Free-climbing recording
has no application-level row cap (normal Firestore transaction/document size
limits still apply and failures are surfaced). Drafts retain unfinished attempt text and completion requires
positive integer attempts. Existing templates and assigned pinned workouts
use these results without republishing. Valid historical grade-count rows are
read for compatibility but omitted from history/progress and discarded when
restoring/saving a draft, preserving block notes and RPE. No counts are
converted into invented individual climbs or attempts.

The read-only repository pages all completions in the selected and preceding
bounded intervals using the existing `(athleteId, status, completedAt DESC)`
index, hydrates slot results, and caches each pinned version once per load.
New free-climbing results keep individual rows under
`slotResults/{slotId}/climbs/{rowId}`. Bounded chart queries use server-generated
grade/sent/attempt-count summaries rather than reading each climb; workout
details load the individual rows and notes. Existing inline individual-climb
results remain readable using the existing codec, without a bulk migration.
There is no document-count truncation. Loading/empty/error/Retry/Refresh states
are explicit. No new dependency or composite index is needed.
`integration_test/workout_climbing_canary_test.dart` additionally verifies
twenty climbs, server autosave/recovery, trusted finalization, immutable
detail, and `athlete-free-climbing-many-rows.png`.
`integration_test/climbing_progress_canary_test.dart` covers
presets/custom dates, contribution checkboxes and select-all/none, missing-data
interpretation, grade separation, grade-count pie, the embedded workout RPE
chart, immutable
source navigation, and 105 equal-timestamp completions across page boundaries.
It runs as athlete and trainer (whose own athlete workspace must not expose the
client's data), producing `athlete-climbing-progress.png`,
`athlete-climbing-progress-performance.png`,
`athlete-climbing-progress-selected.png`,
`athlete-climbing-progress-type-groups.png`,
`athlete-climbing-progress-grade-volume.png`,
`athlete-climbing-progress-circuits.png`,
`athlete-climbing-progress-workout-types.png`,
`athlete-climbing-grade-pie.png`, `athlete-climbing-rpe.png`, and
`trainer-own-progress-empty.png`.
`integration_test/rpe_progress_canary_test.dart` separately covers navigation
from the Progress hub, multi-workout selection across workout types,
fractional interval averages, missing RPE, recorded workout details and
immutable history navigation, preset and custom date filtering, and the
trainer's own empty history. It produces `athlete-rpe-progress.png` and
`trainer-own-rpe-empty.png`. Both tests are discovered automatically by full
stage validation and run independently as athlete and trainer. RPE-specific
fixture values are isolated to the RPE test target.

Standalone messaging remains a polished empty destination. General training
load/type/difficulty analytics, training-data export, standalone climbing
journaling, and Personal Best events remain deferred.
Dashboard pagination beyond the bounded initial feed and
Personal Best activity remain deferred. My programs is currently a read-only
instance list and Workout history is a read-only chronological list; existing
detail and completion routes remain available. Detail and edit flows continue
to use their flat Stage 4-compatible routes, so existing deep links remain
available alongside the shared responsive workspace navigation.

## Individual workouts scheduling

Athletes can schedule a single published workout (including recurrence) from
their existing Workout Library using **Schedule workout**, or choose
**Individual workouts** in self-service scheduling. No program entries or
enrollment are required. Ordinary structured programs remain unchanged.

On the first submitted standalone schedule, a transaction lazily creates the
private personal container `programs/individual-workouts-<athleteUid>` with
`systemKind: individualWorkouts`. Concurrent requests reuse that document;
an existing incompatible document is never overwritten. Viewing or cancelling
the screen does not create it. The marker and stored ID, never the display name,
identify the container. Existing programs named Self or Individual workouts,
instances, drafts, and history are not migrated, renamed, copied, or reassigned.

The container is excluded from normal program templates and cannot be edited,
copied, published, deleted, enrolled, or assigned as an entire program.
Repository checks and Firestore rules restrict standalone scheduling to the
athlete's own live published workout version. Instances retain the existing
workout-version and history behavior, `programVersion: 0`, and no materialized
program assignment. Calendar and progress grouping resolve its stored ID.
Roll out the matching Firestore rules with the client; no production data
mutation or bulk migration is required.
