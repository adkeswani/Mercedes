# Training Domain Model Design

> **Status:** Approved direction for implementation
>
> **Purpose:** Define the domain boundaries, lifecycle rules, ownership model,
> and synchronization behavior needed for reusable training content and
> athlete-specific delivery.

## 1. Goals

The model must support:

- Reusable exercise, workout, and program libraries.
- Top-down and bottom-up creation.
- Trainer-to-athlete assignment.
- Subscribed programs that receive future trainer updates.
- Independent copies that can be customized.
- Stable historical workouts and exercise details.
- Multiple concurrent programs per athlete.
- Flexible workout formats and exercise measurements.
- Persistent notes and instance-specific discussions.
- Clear trainer-client access boundaries.
- One responsive application with capability-based UX.

The model should keep synchronization and ownership rules predictable. The UI
must explain meaningful consequences, but users should not need to understand
the storage implementation.

## 2. Core Concepts

### 2.1 Content hierarchy

```text
Exercise
  -> Exercise Version
    -> Workout Template
      -> Workout Template Version
        -> Program Template
          -> Program Template Version
            -> Athlete Program Instance
              -> Scheduled Workout Instance
```

Trainers may start at any level:

- Create exercises and assemble them into a workout.
- Create a workout and create exercises without leaving the builder.
- Create a program and create its workouts and exercises in place.

Every exercise, workout, and program can be explicitly copied.

### 2.2 Logical objects and immutable versions

An exercise, workout, or program is a stable logical object with organizational
metadata. Execution-relevant changes create immutable versions.

Versions ensure that historical and assigned content can identify exactly what
was prescribed.

| Object | Stable/live fields | Versioned fields |
| --- | --- | --- |
| Exercise | ID, owner, tags, folder, archival state | Name, instructions, media, exercise type, measurement configuration, grading configuration |
| Workout | ID, owner, tags, folder, optional client scope, archival state | Name, format, ordered blocks, exercise-version references, prescriptions |
| Program | ID, owner, tags, folder, optional client scope, archival state | Name, description, ordered workouts, phase separators, relative schedule |

An explicit copy creates a new logical object and records provenance to its
source. Normal editing publishes a new version of the same logical object.

## 3. Principal Entities

### 3.1 Trainer-client relationship

`TrainerClientRelationship` represents the business relationship independently
of any program.

Required concepts:

- `trainerId`
- `athleteId`
- `status`: active or ended
- `startedAt`
- `endedAt`
- audit fields

This relationship controls:

- Whether the athlete appears in the trainer's client workspace.
- Whether the trainer may assign or update eligible content.
- Whether the athlete may access content exposed through the trainer.
- Whether subscriptions remain linked.

Program enrollment must not be used as a substitute for this relationship.

### 3.2 Exercise

`Exercise` is a trainer-owned logical library item.

Required concepts:

- Stable exercise ID.
- Trainer owner ID.
- Current version number.
- Tags and optional folder.
- Source provenance when copied.
- Archival and audit fields.

`ExerciseVersion` is immutable and contains:

- Display name.
- Instructions.
- Photos, video, and external media references.
- Exercise type.
- Measurement configuration.
- Grading configuration.
- Publication metadata.

Initial grading support should allow V-scale and trainer-defined gym colors.
The schema must be extensible to additional grading systems.

Exercises are global within the trainer's library. They are not duplicated into
per-athlete exercise libraries.

### 3.3 Workout template

`WorkoutTemplate` is a trainer-owned reusable workout definition.

Required concepts:

- Stable workout ID.
- Trainer owner ID.
- Current version number.
- Tags and optional folder.
- Optional `clientAthleteId` for a trainer-owned client-specific copy.
- Source provenance when copied.
- Archival and audit fields.

`WorkoutTemplateVersion` is immutable and contains an ordered list of typed
workout blocks.

Each exercise occurrence must have a stable prescription/slot ID and reference:

- Exercise ID.
- Exercise version.
- Prescription and measurement settings.
- Position within the workout.

A stable slot ID is required because the same exercise may appear more than
once in a workout and results must map to the correct occurrence.

Workout format and training category are separate concepts. For example,
`strength` may be a category while `timedIntervals` is a format.

The block model must accommodate:

- Standard sets and repetitions.
- Duration and distance work.
- Timed intervals.
- Circuits.
- Climbing routes with canonical grades (legacy grade/color routes remain readable).
- AMRAP time caps and completed rounds.
- Climbing circuits with repeatable canonical-grade prescriptions.
- Free climbing with optional athlete grade/count results.
- Future block types without redesigning the entire workout entity.

### 3.4 Program template

`ProgramTemplate` is a trainer-owned reusable program definition.

Required concepts:

- Stable program ID.
- Trainer owner ID.
- Current version number.
- Tags and optional folder.
- Optional `clientAthleteId` for a trainer-owned client-specific copy.
- Source provenance when copied.
- Archival and audit fields.

`ProgramTemplateVersion` is immutable and contains an ordered sequence of:

- Workout references.
- Phase separators.

Phase separators are organizational labels only. They do not implement
progression or scheduling behavior. Trainers may freely reorder workouts and
phase separators.

Workout references pin a workout template version and contain their relative
schedule within the program.

An athlete may have multiple active program instances. There is no separate
main/add-on program concept.

### 3.5 Athlete program instance

`AthleteProgramInstance` represents a program delivered to one athlete. It is
owned by the athlete, while the assigning trainer retains limited permissions
during an active trainer-client relationship.

Required concepts:

- Athlete owner ID.
- Assigning trainer ID.
- Source program ID and source version.
- Relationship mode: subscribed or copied.
- Start date and derived expected end date.
- Lifecycle status.
- Link/unlink timestamps and reason.
- Audit fields.
- One private, ephemeral completion draft keyed as `completionDrafts/current`,
  versioned independently from the immutable completed record.

#### Subscribed mode

A subscribed program remains linked to the trainer's template. New trainer
versions propagate to eligible future workout instances.

#### Copied mode

A copied program is independent. It does not receive future source-template
updates and may be customized freely.

The first structural customization of a subscribed program or workout converts
the affected subscribed content into an independent copy. The UI must explain
and confirm this before applying the edit.

The following actions are not structural customizations and do not convert a
subscription:

- Adding persistent notes.
- Creating or replying to comment threads.
- Adding reactions.
- Recording scheduling state.
- Recording completion data.

### 3.6 Scheduled workout instance

`ScheduledWorkoutInstance` contains both the athlete-specific prescription and
the completion state. Completion is not a separate top-level object.

Required concepts:

- Athlete owner ID.
- Assigning trainer ID.
- Parent program instance ID, when applicable.
- Source workout ID and version.
- Relationship mode.
- Scheduled date.
- Materialized workout blocks and exercise-version references.
- Status and completion timestamp.
- Per-slot results.
- RPE, duration, and athlete completion notes.
- Link/unlink metadata.
- Audit fields.

The materialized prescription allows the workout to become an independent,
stable historical record.

The completion draft belongs exclusively to the workout athlete and parent
instance. It contains schema/instance/athlete identity, currently editable RPE,
duration and notes, a recovery position, an extensible map keyed by stable
exercise-slot IDs, monotonic revision, client/session ID, client and server
timestamps, and canonical source route. Unsupported schema or mismatched
identity is invalid rather than silently coerced.

Local and server copies may diverge while offline or across tabs. Selection is
deterministic (revision first, then server time and stable tie-breakers) and
different-client divergence is disclosed to the athlete. A newer revision from
the same current tab ID is adopted as a continuation rather than mislabeled as
a cross-tab conflict. A stale tab may not overwrite an equal or newer revision.
Successful completion atomically removes the server draft while creating the
immutable completion state; device state is cleared only after success. No
trainer access to private in-progress completion notes is implied by trainer
access to scheduled or completed workout details.

## 4. Subscription and Propagation Rules

### 4.1 Eligible propagation

A trainer's template update may propagate only when all of the following are
true:

- The program or workout remains subscribed.
- The trainer-client relationship is active.
- The workout is incomplete.
- The workout is scheduled for today or the future.

Past or completed workouts never change.

### 4.2 Propagation behavior

When a subscribed program publishes a new version:

1. Record the new immutable template version.
2. Find active subscribed program instances.
3. Reconcile only eligible current/future workout instances.
4. Create, update, reschedule, or cancel eligible instances to match the new
   version.
5. Preserve historical instances, completion data, notes, threads, and
   reactions.
6. Record the applied source version and propagation audit data.

Propagation should run in an idempotent server-side job. Re-running the same
source-version update must produce no additional changes.

### 4.3 Unlinking

Linked content retains its current materialized state and stops receiving
updates when:

- It is structurally customized and converted to a copy.
- Its workout is completed.
- Its workout becomes historical.
- The trainer-client relationship ends.

When a trainer-client relationship ends:

- Existing athlete content remains usable.
- Subscriptions unlink.
- No future template changes propagate.
- The athlete loses access to browse or subscribe to the trainer's library.

## 5. Ownership and Permissions

Every repository mutation and security rule must verify ownership and the
active relationship before writing.

### 5.1 Templates

- Trainer owns their exercise, workout, and program templates.
- Only the owner may publish structural versions or change organization.
- A copy is owned by its creator and does not grant mutation rights to the
  source.
- Future staff support may share template ownership, but is out of scope.

### 5.2 Athlete instances

- Athlete owns assigned program and workout instances.
- Assigning trainer may read the instance while the trainer-client
  relationship is active.
- Assigning trainer may update scheduling and prescribed content only while the
  workout is incomplete and current/future.
- Athlete controls completion results.
- Neither party may overwrite data authored by the other.
- After completion or the scheduled date passes, prescribed content and results
  are immutable.
- Trainer and athlete may continue participating in shared threads and
  reactions on historical content.

## 6. Visibility and Libraries

### 6.1 Trainer workspace

The trainer experience presents a folder-style workspace containing:

- Exercise templates.
- Workout templates.
- Program templates.
- Client workspaces.

Each client workspace contains:

- Subscribed programs.
- Independent program copies.
- Individually assigned workouts.
- Schedule and history.
- Results, notes, discussions, and messages.

Folders, tags, and saved views organize content but do not determine ownership
or authorization.

### 6.2 Athlete visibility

Athletes:

- See programs and workouts assigned or otherwise exposed to them.
- See the exercise details required by those visible workouts.
- Do not browse the trainer's complete exercise library.
- May access eligible program/workout library content only while the
  trainer-client relationship is active.

## 7. Notes, Threads, and Reactions

Persistent notes and instance discussions are separate concepts.

### 7.1 Persistent notes

`PersistentNote` attaches to a logical exercise, workout, or program rather than
to a version or instance.

Required concepts:

- Subject type and logical subject ID.
- Trainer-client context where applicable.
- Author ID.
- Visibility, such as private or shared.
- Note body.
- Audit fields.

Because the subject is logical, notes remain available across all versions and
instances. An athlete's squat rack-height note therefore follows that exercise
when it appears in future workouts.

### 7.2 Discussion threads

`DiscussionThread` attaches to a specific exercise slot, workout instance, or
program instance.

`ThreadMessage` contains:

- Thread ID.
- Author ID.
- Body and supported media references.
- Audit fields.

`MessageReaction` contains:

- Message ID.
- Reactor ID.
- Reaction type.
- Audit fields.

Athletes and trainers may create threads, reply, and react when they can view
the parent instance. Historical instances remain discussable.

## 8. Personal Bests and Activity

Exercise measurement configuration determines personal-best comparison.

Examples:

- Weight: greater is better.
- Repetitions: greater is better.
- Distance: greater is better.
- Duration: comparison direction is configured by the exercise; longer may be
  better for endurance while shorter may be better for timed completion.
- Climbing grade: compare using the configured grading system.

Workout completion, comments, reactions, personal bests, assignments, and
program lifecycle changes should emit activity events or update equivalent
read projections. Dashboard screens consume these projections rather than
reconstructing all activity from raw documents on every read.

## 9. Responsive Application Model

Desktop, mobile, and web use one application and one domain model.

- Role determines authorization.
- Device and selected web mode determine available presentation capabilities.
- Mobile emphasizes viewing, completion, and basic creation/updates.
- Full web/desktop mode provides complete library and builder workflows.
- Web may also present the restricted app-style view.

Capability restrictions are UX concerns and must not replace backend
authorization.

## 10. Stage 4 Model Impact

The existing Stage 4 model is a useful migration base rather than disposable
code. The following changes are required.

| Existing model | Required change |
| --- | --- |
| `UserProfile` | Keep as account identity. Do not encode trainer-client relationships or device capabilities on the profile. |
| `Enrollment` | Retain only for program access if still needed; add `TrainerClientRelationship` as the durable roster and authorization boundary. |
| `ExerciseTemplate` | Split into a logical exercise header and immutable exercise versions. Add explicit owner, tags, folder, provenance, and current version. |
| `WorkoutTemplate` | Add explicit owner, tags, folder, and provenance. Preserve immutable versions but replace flat prescriptions with typed blocks and stable slot IDs that pin exercise versions. |
| `Program` | Keep immutable versions and relative scheduling. Add tags and provenance; replace the workout-only list with ordered workout and phase-separator entries. |
| `WorkoutInstance` | Evolve into the athlete-owned materialized scheduled workout. Add relationship mode, unlink metadata, stable slot results, and stricter historical immutability. |
| `programAssignmentId` grouping | Replace or back with a first-class `AthleteProgramInstance` document containing lifecycle and subscription state. |
| `ExerciseNote` | Generalize into persistent notes keyed to logical exercise, workout, or program subjects with author and visibility. |
| `Comment` | Replace optional-scope inference with explicit instance subject type/ID and thread/message/reaction entities. |
| `WorkoutType` and `ExerciseMode` | Separate category, workout format, block type, measurement type, and grading configuration. |
| Program folders | Generalize organizational metadata so exercises, workouts, programs, and client workspace views use consistent folder/tag concepts. |

Repository serialization, providers, Firestore indexes, and security rules must
change with each migrated entity. Compatibility readers should treat existing
exercise documents as version 1 and existing assigned workouts as independent
materialized copies unless a safe subscription relationship can be proven.

## 11. Implementation Sequence

1. Add the trainer-client relationship and explicit ownership primitives.
2. Add exercise versioning and migrate existing exercises to version 1.
3. Add tags, folders, provenance, and shared library abstractions.
4. Introduce typed workout blocks and stable exercise slot IDs.
5. Adapt workout and program versions to the new references.
6. Add athlete program instances and explicit subscribed/copied modes.
7. Materialize scheduled workout instances and enforce historical immutability.
8. Implement server-side subscription propagation and unlinking.
9. Implement persistent notes, discussion threads, and reactions.
10. Build activity projections and dashboard queries.
11. Build responsive trainer libraries, client workspaces, and athlete flows.

Each step must include domain tests, repository tests, Firestore security-rule
tests, and any required backfill tests before the next step depends on it.

### Stage 5 implementation status

The Stage 5 model and migration foundation checkpoint is complete in `stage5/`,
including sequence steps 1 through 4, the athlete-program-instance slice in
step 6, and server-side subscription propagation in step 8.

#### Current checkpoint

Remaining product implementation is prioritized in
[`remaining-features.md`](remaining-features.md); this section records the
implemented model checkpoint rather than serving as the active backlog.

The Stage 5 model and migration foundation remains complete; Stage 4 is
unchanged. Authenticated desktop web now provides Athlete and Trainer
workspaces with namespaced routes, remembered mode, and header identity while
preserving the existing mobile experience below the responsive breakpoint.

Athlete Calendar, My Programs, and Workout History are implemented, and the
production authorization/index drift affecting those queries has been fixed.
History pagination remains deferred. Trainer read surfaces are wired for
Clients, Instruction Library, Workout Library, Program Library, and
Calendar/Assignments. Trainer Dashboard is now a bounded unified activity feed
for completed workouts, first-class workout-instance discussion/reaction
events, and active programs ending within seven calendar days. It uses
per-active-athlete scoped queries so Firestore can prove access, provides
inline quick coaching interactions, and keeps completed history immutable.
The client workspace and remaining creation, editing, and assignment
workflows are the next recommended slices.

Personal Best activity remains explicitly deferred: measurement comparator,
event, and tie semantics must be established before PB records or dashboard
events are emitted.

Local release validation now includes exact-query Firestore emulator coverage,
populated trainer and athlete browser canaries with retained screenshot
artifacts, deployed rules/index parity checks, and ordered full-configuration
deployment. A separate staging Firebase project remains optional and deferred.
Browser coverage is intentionally read-surface focused; creation/editing,
assignment, propagation, completion, immutable-history, and permission-boundary
mutation workflows remain to be covered. Athlete Progress and Messages are
still placeholders, mobile-specific UX refinement is later work, and the
deferred **Delete my account** requirement still needs owned-data
deletion/anonymization plus explicit relationship/history handling.

- Trainer-client relationships use deterministic
  `{trainerId}_{athleteId}` document IDs, retain ended relationships for audit,
  and may be reactivated by the trainer.
- Active relationships now gate new enrollment and workout assignment.
  Template reads temporarily retain Stage 4 signed-in behavior because existing
  assigned workouts still resolve live template documents; relationship-scoped
  library reads will become safe when scheduled workouts are materialized.
- Loading the trainer roster safely infers a missing durable relationship from
  each active legacy enrollment owned by that trainer. The owner-scoped
  migration is idempotent, ignores personal self-enrollments, tolerates missing
  or later-changed program headers, and preserves an existing ended relationship
  so an explicit roster removal is never undone. It is deliberately scoped to
  the roster so legacy-data errors cannot block authentication. The migration
  timestamp becomes `startedAt` because legacy enrollment data cannot prove when
  the broader trainer-client relationship originally began.
- Exercise and workout template headers now persist an immutable `ownerId`.
  Compatibility readers derive a missing owner from `createdBy`, and the next
  owner mutation writes `ownerId` as an incremental backfill.
- Owner library queries continue using `createdBy` during this compatibility
  window so existing Stage 4 documents remain visible.
- Exercise headers now contain stable ownership, lifecycle, audit metadata, and
  `currentVersion`. Immutable `exerciseVersions` contain name, description,
  instructions, media/video, exercise type, measurement configuration, grading
  configuration, and publication metadata.
- Compatibility readers treat unversioned Stage 4 exercise documents as
  version 1. The owner-only idempotent backfill materializes version 1 and
  removes execution fields from the header; editing a legacy document
  atomically preserves its original fields as version 1 and publishes version
  2. The web app invokes this backfill after authenticated startup so every
  legacy owner is migrated with their own authorization context.
- Workout prescriptions now persist `exerciseId` plus `exerciseVersion`.
  New prescriptions are immutable subdocuments so Firestore rules can validate
  each owner-scoped exercise-version pin; compatibility readers still support
  legacy array-backed workout versions and resolve missing pins to version 1.
  Scheduled workout details use the workout instance's pinned workout version
  and link to each pinned exercise version, preserving historical content.
- Exercise notes continue to use the logical exercise ID and therefore follow
  the exercise across versions.
- Public YouTube attachment metadata is versioned execution content. The
  canonical watch URL plus video ID, title, thumbnail URL, channel ID, and
  channel title are copied into the new `ExerciseVersion` as non-authoritative
  display metadata. Replacing or removing an attachment publishes another
  version and never rewrites historical versions.
- Public channel browsing is a source-media workflow, not template import.
  Channel identity is independent of Firebase/Google sign-in. The client keeps
  only the last channel reference locally; no trainer-channel ownership is
  inferred or persisted.
- `youtubeChannelCatalogs/{channelId}` is shared source infrastructure rather
  than trainer-owned domain data. Its manifest atomically selects an active
  generation; generation-prefixed page documents contain at most 50 normalized
  records. Functions/Admin owns writes and leases. Exercise versions copy the
  selected metadata, so later catalogue revalidation, removal, or a video
  becoming private cannot rewrite historical training content.
- Exercise, workout, and program headers now share stable tags, an optional
  type-scoped flat folder, and immutable copy provenance. Repository
  organization mutations verify both template and folder ownership.
- Trainer-owned workout and program headers may additionally carry a nullable
  `clientAthleteId`. Null means the shared library. Setting or changing the
  field requires an active relationship owned by the trainer; exercise
  templates never carry client scope. The Trainer UI partitions shared content
  from one collapsible section per client, then applies the same folder metadata
  inside each partition, so an item appears exactly once.
- Tags are trimmed, case-insensitively deduplicated while preserving the first
  display spelling, limited to 20 values and 40 characters each, and filtered
  client-side over the bounded owner library query.
- Folder and client sections default expanded. Web collapse preferences are
  keyed by authenticated user, library type, client/shared scope, and folder in
  `localStorage`; non-web platforms retain the same state in memory.
- Existing headers safely resolve missing metadata as empty tags, no folder,
  and no provenance; the next owner organization mutation materializes tags and
  folder state. Legacy provenance remains null because copy history cannot be
  reconstructed safely.
- The existing `programFolders` collection and IDs are retained as the shared
  folder store. Missing `itemType` means `program`, while new exercise and
  workout folders are explicitly discriminated. This preserves the Stage 4
  program-folder UX and prevents cross-type folder assignment. Each library
  returns at most 100 folders. The program compatibility read scans at most 300
  owner folders before type filtering so up to 100 folders for each of the
  three supported types cannot hide a legacy or typed program folder.
- Folder deletion first tombstones the folder, then moves matching templates
  to Unfiled in bounded batches before removing the folder. A retry accepts an
  owner/type-matching tombstone and resumes that cleanup; tombstones remain
  invalid for rename and item assignment.
- Workout and program copies record the source's current version; copied
  exercises atomically materialize source content as version 1. Provenance is
  created with the copy and cannot be rewritten.
- Workout versions now store ordered typed blocks for standard exercise work,
  timed intervals, circuits, climbing routes, AMRAP, climbing circuits, and
  free climbing. Each exercise occurrence has
  a stable slot ID and continues to pin an immutable `exerciseId` plus
  `exerciseVersion`.
- New typed versions stage an immutable manifest plus stable-ID block and slot
  children, then atomically seal the complete snapshot and advance the template
  header. Earlier typed-subcollection snapshots, array-backed versions, and
  prescription-subcollection versions remain readable; array slots use their
  ordinal and prescription subcollections retain persisted sort order.
  Immutable legacy versions are not rewritten.
- Strength/reps activities (including each non-climbing circuit slot) record
  separate reps and pounds for every set. Entry starts with the prescribed
  slot set count (one if unspecified); athletes can add/remove rows. Completion
  requires one through fifty sets and validates every row. New or modified
  prescriptions and raw set drafts also enforce fifty sets per exercise,
  independently of the fifty-slot workout limit. Oversized legacy prescriptions
  produce an actionable error before expanding rows; existing legacy aggregate
  actuals remain readable. Timed, AMRAP, and climbing
  recording and optional climbing instructions are unchanged.
- `ExerciseActual.setResults` is an immutable ordered list of
  `ExerciseSetActual(reps, weight)`. Firestore serializes it as a canonical
  scalar, e.g. `8:50|6:55`, with aggregate `sets/reps/weight` absent or null.
  A single full-string rules regex validates all sets, including the last,
  without extra lookups or nested unrolling, enforcing the fifty-set cap.
  The existing fifty-slot immutable validation-snapshot authorization
  remains intact. Numbers use at most 15 digits for exact web/native integer
  interoperability; normal Firestore document-size limits still apply.
- Raw `setInputs` draft rows retain blanks and invalid edits locally and on the
  server. The wire scalar percent-encodes each field independently, separated
  by `:` and `|`; drafts validate shape/encoding, not completed numeric values.
  Legacy aggregate results are preserved as one honestly labeled observation,
  never multiplied into invented recorded sets. Old aggregate drafts restore
  one editable row with a persistent compatibility notice, not copies of the
  aggregate; athletes must explicitly confirm their recorded sets before
  completing that draft.
  Completed workout details, Exercise progress history, and charts display
  each new recorded set separately; a source selection still selects a slot,
  rather than creating separate selectors for its sets.
  Scheduled older templates also accept new per-set results only when their
  immutable inline/child prescription is reps-mode (and a typed block is
  standard/circuit); historical aggregate completions need no migration.
- New completion actuals are stored as `slotResults/{slotId}` documents and
  completion transitions are transactional. Firestore rules atomically bind
  each result to the parent result index and pinned workout slot. Existing
  list-backed actuals, including Stage 4 writes to newly shaped instances,
  remain readable and have an athlete-owned migration that maps safe unique or
  complete repeated-exercise results to pinned slots. Ambiguous partial
  repeated-exercise results are rejected rather than guessed.
- The current builder creates and edits all seven typed block kinds through
  the block-type picker and typed editors.
- User-facing catalogue terminology is **Instruction Library**. Library
  entries provide reusable instructions/media; workout exercises/activities
  carry prescriptions. Existing `ExerciseTemplate`, slot IDs, `/exercises`
  routes, and Firestore collections are unchanged. Linking controls say
  **Attach instructions**, optionally for climbing circuits.
- `climbingCircuit` has one result slot, an optional exercise association,
  and an ordered `rows` prescription
  plus a parallel unique `rowIds` manifest. Each row has a stable `rowId`,
  `gradingSystem` (`vScale` or `yds`), canonical `grade`, positive integer
  `climbs`, nullable positive `maxAttemptsPerClimb`, optional `notes`, and
  optional positive integer `workSeconds`/`restSeconds`.
  Grade lists are explicit and difficulty-ordered, never alphabetically sorted.
  Up to nine rows share **one** result identity; the existing nine-block
  and nine-slot workout limits remain independent of row counts.
  An unlinked circuit uses a canonical `builtin-climbing-circuit` slot,
  version 1, name `Climbing Circuit`, mode `reps`, with no slot prescriptions.
  Its reserved identity bypasses exercise lookup only for a canonical circuit
  slot. Adding/removing a real owned exercise preserves the slot and row IDs;
  linked exercises still pin an owned immutable exercise version.
- `freeClimbing` contains trainer notes, an optional drill video, and one
  built-in result slot
  (`exerciseId: builtin-free-climbing`, version 1, mode `reps`). This reserved
  identity is exempt from exercise-template lookup **only** for an otherwise
  canonical free-climbing slot; it cannot authorize other block kinds or
  sets/reps/count/grade prescriptions.
- Free Climbing also supports optional positive integer block-level
  `workSeconds`/`restSeconds`. Circuit row timers and overall Free Climbing
  timers are independent start/pause/reset execution aids, not actual metrics
  or automatic completion. They remain in immutable prescriptions and history,
  not drafts/results; active clocks survive scrolling but not navigation/reload.
  Missing timer fields preserve legacy published shapes and behavior.
- Both climbing block kinds support nullable canonical `videoUrl` fields:
  HTTPS links, with YouTube links normalized to canonical watch URLs. Authoring
  reuses the existing YouTube library picker and exercise video preview.
  Removing/replacing a video changes only a new draft/version. Copy/reorder
  preserves it, and recovered completion/history reads the pinned version's
  media rather than saving media inside athlete drafts or actuals.
- Circuit actuals have `climbingType: climbingCircuit`, ordered `circuitRows`
  (`rowId`, `completed`, nullable `notes` and `rpe`), and `rowIds` identical to
  the pinned prescription. They do not record partial climbs or actual
  attempts. Free actuals have `climbingType: freeClimbing`, nullable block
  `notes`/`rpe`, and optional `freeRows` (`rowId`, `gradingSystem`, `grade`,
  positive integer `attempts`, boolean `sent`, nullable `notes`). Each free row
  is one climb, not an aggregate count per grade. Free rows have no prescribed
  attempt cap. All optional RPE values use the existing integer 1–10 scale.
- Local/server drafts retain raw unfinished free-row number text and stable
  row identities. The draft codec checks shape, canonical grades, RPE, and
  manifest integrity; restoration checks pinned circuit rows. Submission
  additionally validates positive attempts. Both new kinds require a result
  document, but free climbing may complete with an empty `freeRows` list.
  Local drafts remain complete inline DTOs. Server climbing inputs are
  separate `completionDrafts/current/climbingInputs/{slotId}` children, read
  transactionally with the primary draft and checked against its revision and
  client ID. Each save writes the primary and every declared child together
  with fresh server timestamps. This bounds per-document rules validation
  while supporting nine slots with nine rows each. Completion removes all
  declared children and the primary draft atomically.
- Free Climbing prescriptions and pinned assignments are unchanged. Historical
  grade-count results (`climbs`) remain readable but are not displayed or used
  in progress. Recognized legacy draft rows are discarded on restore/save;
  block notes and RPE are retained, and invalid data still fails validation.
  New writes require per-climb attempts and sent status. No backfill invents
  individual climbs from old aggregate counts.
- New single climbing routes carry `gradingSystem` and a canonical `grade`,
  with empty color. Absence of `gradingSystem` identifies legacy grade/color
  routes; their existing nonempty grade/color validation is retained.
  Editing a legacy route requires an explicit canonical grade selection for
  the new version; no old version/completion is rewritten or color mapped.
- Firestore validates ordered/unique row manifests, canonical grades,
  positive counts/caps, result shape, row identity, and optional RPE alongside
  existing owner/athlete enforcement. Circuit authoring row checks are split
  across the two mandatory immutable block/slot children to stay inside the
  per-write expression limit; an incomplete or invalid child set cannot seal.
  Those children validate the version's `climbingSlotIds` manifest, allowing
  completion to require all climbing actuals without scanning every row.
  Versions predating the new types keep their existing completion behavior.
  Completed detail uses the instance's pinned version, not the latest version.
- Program assignment now creates an athlete-owned `AthleteProgramInstance` and
  all pinned scheduled workouts in one atomic batch. A caller-supplied
  idempotency key makes retries safe, and deterministic workout IDs prevent
  duplicate materialization.
- Program instances record assigning trainer, source program/version,
  subscribed or copied mode, start/expected-end dates, lifecycle state,
  link/unlink metadata, and audit fields. Every new program workout references
  the first-class instance; `programAssignmentId` remains as an equal-valued
  compatibility alias.
- Existing assignment groups remain readable and have an athlete-owned,
  idempotent backfill. Because legacy data cannot prove subscription intent,
  migrated groups conservatively become independent copies.
- Legacy workouts that predate the immutable `scheduledAt` authorization field
  remain readable but structurally immutable until a trusted administrative
  migration supplies that timestamp; clients cannot self-assert it.
- Structural customization uses a confirmation-gated domain operation that
  atomically converts the program instance and current/future incomplete
  workouts to copied mode. Past and completed workouts are not rewritten.
- Ending a trainer-client relationship first enters a recoverable `ending`
  state that blocks new assignments, then idempotently changes active
  subscriptions to independent copies with `relationshipEnded` unlink audit
  metadata before finalizing `ended`. Trainers may mutate workouts only while
  the relationship is active.
- Program schedule entries now carry stable IDs across immutable versions.
  Versions created before this field resolve to `legacy-{sortOrder}` so their
  already-materialized workouts can be reconciled without rewriting the
  immutable source snapshot.
- Publishing a program version atomically records a pending propagation job.
  A retry-enabled Firestore Cloud Function verifies the owning trainer, every
  pinned workout version, each subscribed program instance, and its active
  trainer-client relationship before reconciling.
- Each active subscribed athlete program instance records its latest applied
  source version plus pending/running/complete/failed propagation audit state,
  attempt count, timestamps, error details, and create/update/cancel counts.
  Deterministic entry IDs and guarded per-workout transactions make retries
  idempotent and allow interrupted jobs to resume safely.
- Reconciliation adds, substitutes, reorders, reschedules, or cancels only
  workouts that are still scheduled for today or later. It never rewrites
  copied/unlinked content; past, completed, missed, or already-cancelled
  workouts; completion results; athlete notes; persistent notes; discussion
  threads; or reactions.
- A schedule entry moved into the past is removed from the mutable future plan
  by cancelling its still-scheduled future occurrence; no historical workout
  is synthesized. A historical occurrence moved back into the future creates a
  new deterministic materialization and retains the historical record.
- Relationship ending blocks propagation immediately because every
  reconciliation mutation rechecks active relationship state. The existing
  unlink workflow then converts remaining subscribed materializations to
  copied mode without deleting athlete content.
- Legacy assignment groups remain conservative copied instances and therefore
  never begin receiving propagation during backfill.

## 12. Deferred Details

The model intentionally leaves these extensible rather than blocking the first
implementation:

- Exact typed block payloads for every workout format.
- Personal-best events/comparators and a separate climbing journal view.
  Canonical V-scale/YDS authoring, workout completion, and climbing Progress
  charts are implemented. Progress keeps grading systems separate, uses
  explicit single-route sends and recorded counts, and allows individual
  workout contributions to be selected across programs. Circuit trends use
  pinned versions; legacy gym colors are not converted or ranked.
  The contribution selector groups by source program identity, with collapsible
  headings, tri-state group checkboxes, and an Independent workouts group.
  Program names are display metadata only; unavailable historical names never
  remove completed-workout contributions or change pinned metric inputs.
  Progress charts use calendar weeks for highest recorded individual-climb
  grade, overall recorded climb volume, and per-grade recorded volume.
  Sent climbs only defaults off and applies to individual climbs in current
  and preceding periods; circuit volume still comes from completed rows.
  A logged climb counts once irrespective of attempts. Missing values remain
  gaps; no-activity weeks have zero volume. Methodological detail belongs in
  documentation, not explanatory panels in the app.
- The full personal-best comparator catalog.
- Search indexing and saved-view implementation.
- Native versus web capability presentation details.
- Staff sharing.
- Waiver-service integration.
- Payment-site account provisioning.
- YouTube OAuth/private-video and bulk exercise creation pipelines.
- CSV import pipelines.

These additions must conform to the ownership, versioning, subscription, and
historical immutability rules defined above.
