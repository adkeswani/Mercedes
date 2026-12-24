import {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} from '@firebase/rules-unit-testing';
import { readFileSync } from 'fs';
import { resolve } from 'path';
import { deleteField, serverTimestamp, setLogLevel } from 'firebase/firestore';

setLogLevel('error');

const RULES_PATH = resolve(__dirname, '..', 'firestore.rules');

// Test user IDs
const OWNER = 'owner-uid';
const ATHLETE = 'athlete-uid';
const STRANGER = 'stranger-uid';
const PROGRAM_ID = 'program-1';
const FOLDER_ID = 'folder-1';
const ENROLLMENT_ID = `${PROGRAM_ID}_${ATHLETE}`;
const RELATIONSHIP_ID = `${OWNER}_${ATHLETE}`;

let testEnv;

beforeAll(async () => {
  testEnv = await initializeTestEnvironment({
    projectId: 'demo-mercedes-rules-test',
    firestore: {
      rules: readFileSync(RULES_PATH, 'utf8'),
    },
  });
});

afterAll(async () => {
  await testEnv.cleanup();
});

beforeEach(async () => {
  await testEnv.clearFirestore();
});

async function seedActiveRelationship() {
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    await ctx.firestore()
      .collection('trainerClientRelationships')
      .doc(RELATIONSHIP_ID)
      .set({
        trainerId: OWNER,
        athleteId: ATHLETE,
        status: 'active',
        startedAt: new Date(),
        endedAt: null,
        createdAt: new Date(),
        createdBy: OWNER,
        updatedAt: new Date(),
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      });
  });
}

/** Seed a standard relationship, program, and enrollment. */
async function seedProgramWithEnrollment() {
  await testEnv.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await db.collection('trainerClientRelationships').doc(RELATIONSHIP_ID).set({
      trainerId: OWNER,
      athleteId: ATHLETE,
      status: 'active',
    });
    await db.collection('programs').doc(PROGRAM_ID).set({
      ownerId: OWNER,
      name: 'Test Program',
      type: 'assignable',
      status: 'published',
      currentVersion: 1,
      createdBy: OWNER,
    });
    await db.collection('enrollments').doc(ENROLLMENT_ID).set({
      programId: PROGRAM_ID,
      athleteId: ATHLETE,
      addedBy: OWNER,
      status: 'active',
    });
  });
}

describe('Private spider profiles', () => {
  const profile = () => ({
    ownerId: ATHLETE, name: 'Climbing', revision: 1,
    updatedAt: serverTimestamp(),
    axes: [
      { name: 'Strength', value: 2.5 },
      { name: 'Technique', value: 0 },
      { name: 'Endurance', value: 21 },
    ],
  });
  const own = () => testEnv.authenticatedContext(ATHLETE).firestore()
    .doc(`users/${ATHLETE}/spiderProfiles/profile`);

  it('owner can create, read, update and delete decimal and zero values', async () => {
    const doc = own();
    await assertSucceeds(doc.set(profile()));
    await assertSucceeds(doc.get());
    await assertSucceeds(doc.update({
      axes: Array.from({ length: 12 }, (_, i) => ({ name: `Axis ${i}`, value: i })),
      revision: 2, updatedAt: serverTimestamp(),
    }));
    await assertSucceeds(doc.delete());
  });

  it('other users and anonymous clients cannot read or mutate profiles', async () => {
    await own().set(profile());
    for (const context of [
      testEnv.authenticatedContext(STRANGER), testEnv.unauthenticatedContext(),
    ]) {
      const doc = context.firestore().doc(`users/${ATHLETE}/spiderProfiles/profile`);
      await assertFails(doc.get());
      await assertFails(doc.set(profile()));
      await assertFails(doc.delete());
      await assertFails(context.firestore().collection(`users/${ATHLETE}/spiderProfiles`).get());
    }
  });

  it('rejects invalid values in every axis and malformed profile fields', async () => {
    for (const value of [-1, NaN, Infinity, 1e101, '', null]) {
      for (const index of [0, 2, 11]) {
        const axes = Array.from({ length: 12 }, (_, i) => ({ name: `Axis ${i}`, value: 0 }));
        axes[index].value = value;
        await assertFails(own().set({ ...profile(), axes }));
      }
    }
    for (const patch of [
      { name: '' }, { name: ' ' }, { ownerId: STRANGER }, { revision: 2 },
      { axes: [] }, { axes: profile().axes.slice(0, 2) },
      { axes: Array.from({ length: 13 }, () => ({ name: 'x', value: 0 })) },
      { axes: [{ name: ' ', value: 0 }, ...profile().axes.slice(1)] },
      { axes: [{ name: 'x', value: 0, extra: true }, ...profile().axes.slice(1)] },
      { extra: true }, { updatedAt: new Date(2000, 0, 1) },
    ]) {
      await assertFails(own().set({ ...profile(), ...patch }));
    }
  });

  it('rejects stale revisions and owner changes', async () => {
    await own().set(profile());
    await assertFails(own().update({ revision: 1, updatedAt: serverTimestamp() }));
    await assertFails(own().update({ ownerId: STRANGER, revision: 2, updatedAt: serverTimestamp() }));
  });
});

describe('Individual workouts', () => {
  const id = `individual-workouts-${ATHLETE}`;
  const container = () => ({
    name: 'Individual workouts', ownerId: ATHLETE,
    systemKind: 'individualWorkouts', type: 'personal',
    status: 'published', currentVersion: 0,
    createdBy: ATHLETE, updatedBy: ATHLETE,
    createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
    deletedAt: null, deletedBy: null,
  });
  const assignment = () => ({
    programId: id, programOwnerId: ATHLETE, programVersion: 0,
    athleteId: ATHLETE, assignedBy: ATHLETE,
    workoutTemplateId: 'individual-workout', workoutTemplateVersion: 1,
    workoutType: 'strength', status: 'scheduled',
    scheduledDate: '2099-01-01', athleteProgramInstanceId: null,
    programAssignmentId: null, programEntryId: null,
  });
  async function seedWorkout(overrides = {}, versionOverrides = {}) {
    await testEnv.withSecurityRulesDisabled(async ctx => {
      const ref = ctx.firestore().collection('workoutTemplates').doc('individual-workout');
      await ref.set({
        createdBy: ATHLETE, currentVersion: 1, workoutType: 'strength',
        deletedAt: null, ...overrides,
      });
      await ref.collection('workoutTemplateVersions').doc('1').set({
        versionNumber: 1, publishState: 'published', ...versionOverrides,
      });
    });
  }

  it('owner can lazily create once with concurrent transactions and schedule', async () => {
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const ref = db.collection('programs').doc(id);
    await assertSucceeds(ref.get()); // Read/cancel creates nothing.
    expect((await ref.get()).exists).toBe(false);
    await seedWorkout();
    await Promise.all([1, 2].map(() => assertSucceeds(db.runTransaction(async tx => {
      const existing = await tx.get(ref);
      if (!existing.exists) tx.set(ref, container());
    }))));
    expect((await db.collection('programs').where('ownerId', '==', ATHLETE).get()).size).toBe(1);
    await assertSucceeds(db.collection('workoutInstances').doc('single').set(assignment()));
    const batch = db.batch();
    for (let i = 0; i < 3; i++) {
      batch.set(db.collection('workoutInstances').doc(`recurring-${i}`), {
        ...assignment(), scheduledDate: `2099-01-0${i + 1}`,
        isRecurrenceRoot: i === 0,
        recurrenceRootId: i === 0 ? null : 'recurring-0',
      });
    }
    await assertSucceeds(batch.commit());
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .collection('programs').doc(id).get());
  });

  it('names are ordinary; marker conversion, foreign IDs and malformed containers fail', async () => {
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    for (const [index, name] of ['Self', 'Individual workouts'].entries()) {
      const ref = db.collection('programs').doc(`ordinary-${index}`);
      await assertSucceeds(ref.set({
        name, ownerId: ATHLETE, type: 'personal', status: 'draft',
        currentVersion: 0, createdBy: ATHLETE,
      }));
      await assertSucceeds(ref.update({ name: `${name} edited` }));
      await assertFails(ref.update({ systemKind: 'individualWorkouts' }));
    }
    await assertFails(db.collection('programs').doc('wrong-id').set(container()));
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .collection('programs').doc(id).set(container()));
    for (const overrides of [
      { type: 'assignable' }, { currentVersion: 1 }, { status: 'draft' },
      { folderId: 'shared' }, { clientAthleteId: STRANGER },
      { name: 'Self' }, { systemKind: 'unknown' },
    ]) {
      await assertFails(db.collection('programs').doc(id).set({ ...container(), ...overrides }));
    }
    await assertFails(db.collection('programs').doc(id).set({
      name: 'Self', ownerId: ATHLETE, type: 'personal', createdBy: ATHLETE,
    }));
  });

  it('enforces owner/published workout and self-assignment even with direct writes', async () => {
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(db.collection('programs').doc(id).set(container()));
    const ref = db.collection('workoutInstances').doc('single');
    for (const overrides of [
      { ownerId: STRANGER }, { currentVersion: 0 }, { deletedAt: new Date() },
    ]) {
      await seedWorkout(overrides);
      await assertFails(ref.set(assignment()));
    }
    for (const state of ['draft', 'deleting']) {
      await seedWorkout({}, { publishState: state });
      await assertFails(ref.set(assignment()));
    }
    await seedWorkout();
    for (const overrides of [
      { athleteId: STRANGER }, { workoutTemplateVersion: 2 },
      { workoutType: 'power' }, { programVersion: 1 },
      { programAssignmentId: 'whole' }, { programEntryId: 'entry' },
      { athleteProgramInstanceId: 'whole' },
    ]) {
      await assertFails(ref.set({ ...assignment(), ...overrides }));
    }
    await assertSucceeds(ref.set(assignment())); // Legacy createdBy fallback.
  });

  it('container cannot be edited, published, copied, deleted, enrolled or materialized', async () => {
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const ref = db.collection('programs').doc(id);
    await assertSucceeds(ref.set(container()));
    for (const overrides of [
      { name: 'Changed' }, { systemKind: deleteField() }, { type: 'assignable' },
      { deletedAt: serverTimestamp() }, { tags: ['changed'] },
    ]) await assertFails(ref.update(overrides));
    await assertFails(ref.delete());
    const publish = db.batch();
    publish.set(ref.collection('programVersions').doc('1'), {
      versionNumber: 1, entries: [], publishedAt: serverTimestamp(),
    });
    publish.update(ref, { currentVersion: 1 });
    await assertFails(publish.commit());
    await assertFails(db.collection('programs').doc('copy').set({
      name: 'Copy', ownerId: ATHLETE, createdBy: ATHLETE, type: 'personal',
      currentVersion: 0, provenance: {
        sourceTemplateId: id, sourceOwnerId: ATHLETE, sourceVersion: 0,
        copiedBy: ATHLETE, copiedAt: serverTimestamp(),
      },
    }));
    await assertFails(db.collection('enrollments').doc(`${id}_${ATHLETE}`).set({
      programId: id, athleteId: ATHLETE, addedBy: ATHLETE, status: 'active',
    }));
    await assertFails(db.collection('athleteProgramInstances').doc('whole').set({
      sourceProgramId: id, sourceProgramVersion: 1, athleteOwnerId: ATHLETE,
      assigningTrainerId: ATHLETE, relationshipMode: 'copied',
      startDate: '2099-01-01', expectedEndDate: '2099-01-02', workoutCount: 1,
      status: 'active', createdBy: ATHLETE, updatedBy: ATHLETE,
      createdAt: serverTimestamp(), updatedAt: serverTimestamp(),
      linkedAt: null, unlinkedAt: null, unlinkReason: null,
      deletedAt: null, deletedBy: null,
    }));
  });
});

describe('fifty exercise slots', () => {
  function manifest(count = 50) {
    const blocks = Array.from({length: count}, (_, i) => ({
      blockId: `block-${i}`, type: 'standardExercise', sortOrder: i,
      slotIds: [`slot-${i}`], slotStartOrder: i, slotCount: 1,
    }));
    const slots = Array.from({length: count}, (_, i) => ({
      slotId: `slot-${i}`, blockId: `block-${i}`, blockSortOrder: i,
      slotOrder: i, sortOrder: 0, exerciseId: 'exercise', exerciseVersion: 1,
      prescription: {mode: 'reps', reps: 1, weight: 0},
    }));
    return {
      versionNumber: 1, storageFormat: 'typedWorkoutBlocksV1',
      validationFormat: 'chainV1', publishState: 'draft', ownerId: OWNER,
      blockCount: count, slotCount: count,
      blockIds: blocks.map(b => b.blockId), slotIds: slots.map(s => s.slotId),
      climbingSlotIds: [], blocks, slots,
    };
  }

  async function authoring(data = manifest()) {
    await testEnv.withSecurityRulesDisabled(async ctx => {
      const db = ctx.firestore();
      await db.doc('workoutTemplates/fifty').set({ownerId: OWNER, createdBy: OWNER, currentVersion: 0});
      for (const id of new Set(data.slots.map(s => s.exerciseId))) {
        await db.doc(`exerciseTemplates/${id}`).set({ownerId: OWNER, currentVersion: 1});
        await db.doc(`exerciseTemplates/${id}/exerciseVersions/1`).set({versionNumber: 1});
      }
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.doc('workoutTemplates/fifty/workoutTemplateVersions/1');
    await assertSucceeds(ref.set(data));
    return {db, ref, data};
  }

  async function children(state, omitBlock = -1, omitSlot = -1) {
    for (let i = 0; i < state.data.slotCount; i++) {
      if (i !== omitBlock) await assertSucceeds(
        state.ref.collection('workoutBlocks').doc(`block-${i}`).set(state.data.blocks[i]));
      if (i !== omitSlot) await assertSucceeds(
        state.ref.collection('exerciseSlots').doc(`slot-${i}`).set(state.data.slots[i]));
    }
  }

  async function sealVersion(state) {
    const batch = state.db.batch();
    batch.update(state.ref, {publishState: 'published'});
    batch.update(state.db.doc('workoutTemplates/fifty'), {currentVersion: 1});
    return batch.commit();
  }

  async function seedRecording(data = manifest()) {
    await testEnv.withSecurityRulesDisabled(async ctx => {
      const db = ctx.firestore();
      await db.doc('workoutTemplates/fifty/workoutTemplateVersions/1')
        .set({...data, publishState: 'published'});
      await db.doc('workoutInstances/fifty-instance').set({
        athleteId: ATHLETE, status: 'scheduled', programOwnerId: OWNER,
        workoutTemplateId: 'fifty', workoutTemplateVersion: 1,
        actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: [],
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    return {db, instance: db.doc('workoutInstances/fifty-instance'), data};
  }

  async function snapshot(state, kind = 'completion', ids = state.data.slotIds) {
    const ref = state.instance.collection('validationSnapshots').doc('generation');
    await assertSucceeds(ref.set({
      kind, athleteId: ATHLETE, workoutTemplateId: 'fifty', workoutTemplateVersion: 1,
      slotCount: 50, slotIds: ids,
      ...(kind === 'draft' ? {revision: 1, clientId: 'client'} : {completionToken: null}),
    }));
    return ref;
  }

  const result = (i: number) => ({
    slotOrder: i, value: {exerciseId: 'exercise', slotOrder: i, mode: 'reps', reps: i + 1, weight: 0},
  });

  async function saveSnapshotRow(state, child, rowId, order, checkIndex = order) {
    const batch = state.db.batch();
    batch.set(child.collection('climbs').doc(rowId), {
      rowId, gradingSystem: 'vScale', grade: 'V2', attempts: '',
      sent: false, notes: '', order,
    });
    batch.set(child.collection('rowChecks').doc(`${checkIndex}`), {index: checkIndex, rowId});
    return batch.commit();
  }

  async function finish(state, ref) {
    return state.instance.update({
      status: 'completed', completedAt: serverTimestamp(), updatedAt: serverTimestamp(),
      rpe: 6, durationMinutes: 45, actualsStorageFormat: 'validatedSnapshotV1',
      actualSlotIds: state.data.slotIds, actualSnapshotId: ref.id,
    });
  }

  it('publishes fifty blocks with all pins checked, including the last', async () => {
    const data = manifest();
    data.slots.forEach((slot, i) => { slot.exerciseId = `exercise-${i}`; });
    const state = await authoring(data);
    await children(state);
    for (let i = 0; i < 50; i++) {
      await assertSucceeds(state.ref.collection('validationChecks').doc(`ready-${i}`).set({kind: 'ready', index: i}));
    }
    await assertSucceeds(sealVersion(state));
    await assertFails(state.ref.collection('exerciseSlots').doc('slot-49').update({exerciseId: 'wrong'}));
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .doc('workoutTemplates/fifty/workoutTemplateVersions/1/validationChecks/ready-49')
      .set({kind: 'ready', index: 49}));
  });

  it('caps numeric prescriptions at fifty sets per exercise independently of slots', async () => {
    const data = manifest();
    data.slots[49].prescription = {...data.slots[49].prescription, sets: 50};
    const state = await authoring(data);
    const last = state.ref.collection('exerciseSlots').doc('slot-49');
    await assertSucceeds(last.set(data.slots[49]));
    for (const sets of [51, 1000000000, 0, 1.5, '50']) {
      const slot = {...data.slots[49],
        prescription: {...data.slots[49].prescription, sets}};
      await testEnv.withSecurityRulesDisabled(async ctx => {
        const db = ctx.firestore();
        await db.doc(last.path).delete();
        await db.doc(state.ref.path).set({
          ...data, slots: [...data.slots.slice(0, 49), slot],
        });
      });
      await assertFails(last.set(slot));
    }
  });

  it('rejects fifty-one and invalid manifest content beyond slot nine', async () => {
    const state = await authoring();
    await assertFails(state.ref.collection('exerciseSlots').doc('slot-49')
      .set({...state.data.slots[49], exerciseVersion: 2}));
    await assertFails(state.ref.collection('workoutBlocks').doc('block-49')
      .set({...state.data.blocks[49], slotStartOrder: 48}));
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().doc('workoutTemplates/fifty/workoutTemplateVersions/1').delete();
    });

    await assertFails(state.ref.set(manifest(51)));
    const invalid = manifest();
    invalid.slots[49].exerciseId = 'foreign';
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().doc('exerciseTemplates/foreign').set({ownerId: STRANGER, currentVersion: 1});
      await ctx.firestore().doc('exerciseTemplates/foreign/exerciseVersions/1').set({versionNumber: 1});
    });
    await assertSucceeds(state.ref.set(invalid));
    await assertFails(state.ref.collection('exerciseSlots').doc('slot-49').set(invalid.slots[49]));
  });

  it('validates the last of fifty slots within one circuit block', async () => {
    const data = manifest();
    data.blocks = [{
      blockId: 'circuit', type: 'circuit', sortOrder: 0, slotStartOrder: 0,
      slotIds: data.slotIds, slotCount: 50, rounds: 2, restBetweenRoundsSeconds: 0,
    }];
    data.blockCount = 1;
    data.blockIds = ['circuit'];
    data.slots.forEach((s, i) => {
      s.blockId = 'circuit'; s.blockSortOrder = 0; s.sortOrder = i;
    });
    const state = await authoring(data);
    await assertSucceeds(state.ref.collection('workoutBlocks').doc('circuit').set(data.blocks[0]));
    for (let i = 0; i < 49; i++) {
      await assertSucceeds(state.ref.collection('exerciseSlots').doc(`slot-${i}`).set(data.slots[i]));
      await assertSucceeds(state.ref.collection('validationChecks').doc(`ready-${i}`).set({kind: 'ready', index: i}));
    }
    await assertFails(state.ref.collection('exerciseSlots').doc('slot-49').set({...data.slots[49], sortOrder: 48}));
    await assertFails(sealVersion(state));
    await assertSucceeds(state.ref.collection('exerciseSlots').doc('slot-49').set(data.slots[49]));
    await assertSucceeds(state.ref.collection('validationChecks').doc('ready-49').set({kind: 'ready', index: 49}));
    await assertSucceeds(sealVersion(state));
  });

  it('cannot publish missing children or skip receipt ten or fifty', async () => {
    const state = await authoring();
    await children(state, 49);
    await assertFails(state.ref.collection('validationChecks').doc('ready-9').set({kind: 'ready', index: 9}));
    for (let i = 0; i < 49; i++) {
      await assertSucceeds(state.ref.collection('validationChecks').doc(`ready-${i}`).set({kind: 'ready', index: i}));
    }
    await assertFails(state.ref.collection('validationChecks').doc('ready-49').set({kind: 'ready', index: 49}));
    await assertFails(sealVersion(state));
    await assertSucceeds(state.ref.collection('workoutBlocks').doc('block-49').set(state.data.blocks[49]));
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().doc('workoutTemplates/fifty/workoutTemplateVersions/1/exerciseSlots/slot-49').delete();
    });
    await assertFails(state.ref.collection('validationChecks').doc('ready-49').set({kind: 'ready', index: 49}));
  });

  it('completes fifty results without exceeding access budgets', async () => {
    const state = await seedRecording();
    const ref = await snapshot(state);
    for (let i = 0; i < 50; i++) {
      await assertSucceeds(ref.collection('inputs').doc(`slot-${i}`).set(result(i)));
      await assertSucceeds(ref.collection('checks').doc(`${i}`).set({index: i}));
    }
    await assertFails(state.instance.update({
      status: 'completed', completedAt: serverTimestamp(), updatedAt: serverTimestamp(),
      actualsStorageFormat: 'validatedSnapshotV1', actualSnapshotId: ref.id,
      actualSlotIds: [...state.data.slotIds, 'slot-50'],
    }));
    await assertSucceeds(finish(state, ref));
  });

  it('validates every recorded set at slot fifty without extra lookups', async () => {
    const state = await seedRecording();
    const ref = await snapshot(state);
    const last = ref.collection('inputs').doc('slot-49');
    const value = {exerciseId: 'exercise', slotOrder: 49, mode: 'reps'};
    await assertFails(last.set({slotOrder: 49, value: {...value,
      setResults: Array(51).fill('8:50').join('|')}}));
    for (const setResults of ['8:50|-1:55', '8:50|6:-1', '8:50|6:2.5',
      `${Array(30).fill('8:50').join('|')}|-1:55`,
      '8:50|6:55|', '8:50\n', '', ['8:50'], {reps: 8, weight: 50}]) {
      await assertFails(last.set({slotOrder: 49, value: {...value, setResults}}));
    }
    await assertFails(last.set({slotOrder: 49, value: {...value,
      setResults: '8:50|6:55', reps: 8}}));
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .doc(last.path).set({slotOrder: 49, value: {...value, setResults: '8:50'}}));
    for (let i = 0; i < 50; i++) {
      await assertSucceeds(ref.collection('inputs').doc(`slot-${i}`).set({
        slotOrder: i, value: {exerciseId: 'exercise', slotOrder: i,
          mode: 'reps', setResults: Array.from({length: 50}, (_, j) =>
            `${j === 49 ? 0 : 8 + j}:${50 + j}`).join('|')},
      }));
      await assertSucceeds(ref.collection('checks').doc(`${i}`).set({index: i}));
    }
    await assertSucceeds(finish(state, ref));
  });

  it('restores per-set raw draft input and rejects malformed final rows and timed pins', async () => {
    const state = await seedRecording();
    const ref = await snapshot(state, 'draft');
    const last = ref.collection('inputs').doc('slot-49');
    await assertSucceeds(ref.collection('inputs').doc('slot-48').set({slotOrder: 48, value: {
      setInputs: Array(50).fill(':').join('|'),
    }}));
    await assertFails(last.set({slotOrder: 49, value: {
      setInputs: Array(51).fill(':').join('|'),
    }}));
    for (const setInputs of ['8:50|6', '8:50|6:%ZZ', [{reps: '8', weight: '50'}]]) {
      await assertFails(last.set({slotOrder: 49, value: {setInputs}}));
    }
    await assertSucceeds(last.set({slotOrder: 49, value: {
      setInputs: '8:50|:6%3A%7C%25%20lb',
    }}));
    for (const type of ['timedInterval', 'amrap', 'climbingRoute', 'climbingCircuit', 'freeClimbing']) {
      await testEnv.withSecurityRulesDisabled(async ctx => {
        const data = manifest();
        data.blocks[47].type = type;
        await ctx.firestore().doc('workoutTemplates/fifty/workoutTemplateVersions/1')
          .set({...data, publishState: 'published'});
      });
      await assertFails(ref.collection('inputs').doc('slot-47')
        .set({slotOrder: 47, value: {setInputs: '8:50'}}));
    }
  });

  it('preserves legacy aggregate actuals exceeding fifty without fabricating sets', async () => {
    const state = await seedRecording();
    const ref = await snapshot(state);
    await assertSucceeds(ref.collection('inputs').doc('slot-49').set({
      slotOrder: 49, value: {exerciseId: 'exercise', slotOrder: 49,
        mode: 'reps', sets: 100, reps: 8, weight: 50},
    }));
  });

  it('cleans fifty draft children and receipts before a version number can be reused', async () => {
    const state = await authoring();
    await children(state);
    for (let i = 0; i < 50; i++) {
      await assertSucceeds(state.ref.collection('validationChecks').doc(`ready-${i}`).set({kind: 'ready', index: i}));
    }
    await assertSucceeds(state.ref.update({publishState: 'deleting'}));
    await assertFails(state.ref.update({blocksCleared: true}));
    for (let i = 0; i < 50; i++) {
      await assertSucceeds(state.ref.collection('workoutBlocks').doc(`block-${i}`).delete());
      await assertSucceeds(state.ref.collection('exerciseSlots').doc(`slot-${i}`).delete());
      await assertSucceeds(state.ref.collection('validationChecks').doc(`cleared-${i}`).set({kind: 'cleared', index: i}));
    }
    await assertSucceeds(state.ref.update({blocksCleared: true}));
    await assertSucceeds(state.ref.update({slotsCleared: true}));
    await assertFails(state.ref.delete());
    await assertFails(state.ref.collection('validationChecks').doc('ready-0').delete());
    for (const kind of ['ready', 'cleared']) {
      for (let i = 49; i >= 0; i--) {
        await assertSucceeds(state.ref.collection('validationChecks').doc(`${kind}-${i}`).delete());
      }
    }
    await assertSucceeds(state.ref.delete());
    await assertSucceeds(state.ref.set(manifest()));
    await assertFails(sealVersion(state));
  });

  it('rejects missing, wrong-type and wrong-pin last results and forged receipts', async () => {
    const state = await seedRecording();
    const ref = await snapshot(state);
    await assertFails(ref.collection('checks').doc('9').set({index: 9}));
    for (let i = 0; i < 49; i++) {
      await assertSucceeds(ref.collection('inputs').doc(`slot-${i}`).set(result(i)));
      await assertSucceeds(ref.collection('checks').doc(`${i}`).set({index: i}));
    }
    await assertFails(ref.collection('checks').doc('49').set({index: 49}));
    await assertFails(finish(state, ref));
    await assertFails(ref.collection('inputs').doc('slot-49').set({
      slotOrder: 49, value: {...result(49).value, exerciseId: 'wrong'},
    }));
    await assertFails(ref.collection('inputs').doc('slot-49').set({
      slotOrder: 49, value: {...result(49).value, climbingType: 'freeClimbing'},
    }));
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .doc('workoutInstances/fifty-instance/validationSnapshots/generation/inputs/slot-49').set(result(49)));
    await assertSucceeds(ref.collection('inputs').doc('slot-49').set(result(49)));
    await assertSucceeds(ref.collection('checks').doc('49').set({index: 49}));
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().doc('workoutInstances/fifty-instance').update({workoutTemplateVersion: 2});
    });
    await assertFails(finish(state, ref));
  });

  it('saves fifty inputs, forbids inline climbing at ten/fifty and seals only complete generations', async () => {
    const state = await seedRecording();
    const ref = await snapshot(state, 'draft');
    for (const i of [9, 49]) {
      await assertFails(ref.collection('inputs').doc(`slot-${i}`).set({
        slotOrder: i, value: {climbingType: 'freeClimbing', freeRows: []},
      }));
    }
    const draft = {
      schemaVersion: 1, instanceId: 'fifty-instance', athleteId: ATHLETE,
      rpe: 6, durationMinutes: 45, currentStep: 49, revision: 1, clientId: 'client',
      updatedAt: new Date(), serverUpdatedAt: serverTimestamp(),
      sourceRoute: '/athlete/workouts/fifty-instance', slotInputs: {},
      inputSnapshotId: ref.id, snapshotSlotIds: state.data.slotIds,
    };
    const current = state.instance.collection('completionDrafts').doc('current');
    await assertFails(current.set(draft));
    for (let i = 0; i < 50; i++) {
      await assertSucceeds(ref.collection('inputs').doc(`slot-${i}`).set({
        slotOrder: i, value: {reps: `${i + 1}`, weight: '0'},
      }));
      await assertSucceeds(ref.collection('checks').doc(`${i}`).set({index: i}));
    }
    await assertSucceeds(current.set(draft));
    await assertFails(current.update({revision: 2, serverUpdatedAt: serverTimestamp()}));
    await assertFails(ref.collection('inputs').doc('slot-49').update({value: {reps: 'wrong'}}));
  });

  it('restarts a discarded small climbing workout using a sealed fresh snapshot', async () => {
    const data = manifest(1);
    data.blocks[0].type = 'freeClimbing';
    const state = await seedRecording(data);
    const ref = state.instance.collection('validationSnapshots').doc('fresh');
    const head = {
      kind: 'draft', athleteId: ATHLETE, workoutTemplateId: 'fifty',
      workoutTemplateVersion: 1, slotCount: 1, slotIds: data.slotIds,
      revision: 1, clientId: 'fresh-client',
    };
    await assertFails(ref.set(head));
    await assertSucceeds(state.instance.update({draftEpoch: 1}));
    await assertSucceeds(ref.set(head));
    await assertSucceeds(ref.collection('inputs').doc('slot-0').set({
      slotOrder: 0,
      value: {climbingType: 'freeClimbing', notes: '', rpe: null,
        rowsStorageFormat: 'climbDocumentsV1', rowCount: 0},
    }));
    await assertSucceeds(ref.collection('checks').doc('0').set({index: 0}));
    await assertSucceeds(state.instance.collection('completionDrafts').doc('current').set({
      schemaVersion: 1, instanceId: 'fifty-instance', athleteId: ATHLETE,
      rpe: 5, durationMinutes: 45, currentStep: 0, revision: 1, draftEpoch: 1,
      clientId: 'fresh-client', updatedAt: new Date(),
      serverUpdatedAt: serverTimestamp(), sourceRoute: '/athlete/workouts/fifty-instance',
      slotInputs: {}, inputSnapshotId: ref.id, snapshotSlotIds: data.slotIds,
    }));
  });

  it('cannot legacy-complete fifty slots with the required reps result only at index 49', async () => {
    const data = manifest();
    for (let i = 0; i < 49; i++) data.slots[i].prescription = {mode: 'time', durationSeconds: 30} as any;
    const state = await seedRecording(data);
    await assertFails(state.instance.update({
      status: 'completed', completedAt: serverTimestamp(), updatedAt: serverTimestamp(),
      rpe: 6, durationMinutes: 45, actualsStorageFormat: 'slotResultsSubcollection',
      actualSlotIds: [],
    }));
    const ref = await snapshot(state, 'completion', ['slot-49']);
    for (let i = 0; i < 49; i++) {
      await assertSucceeds(ref.collection('checks').doc(`${i}`).set({index: i}));
    }
    await assertFails(ref.collection('checks').doc('49').set({index: 49}));
    await assertSucceeds(ref.collection('inputs').doc('slot-49').set(result(49)));
    await assertSucceeds(ref.collection('checks').doc('49').set({index: 49}));
    await assertSucceeds(state.instance.update({
      status: 'completed', completedAt: serverTimestamp(), updatedAt: serverTimestamp(),
      rpe: 6, durationMinutes: 45, actualsStorageFormat: 'validatedSnapshotV1',
      actualSlotIds: ['slot-49'], actualSnapshotId: ref.id,
    }));
  });

  it('retains legacy completion for a pinned workout with nine slots', async () => {
    const data = manifest(9);
    for (let i = 0; i < 9; i++) data.slots[i].prescription = {mode: 'time', durationSeconds: 30} as any;
    const state = await seedRecording(data);
    await assertSucceeds(state.instance.update({
      status: 'completed', completedAt: serverTimestamp(), updatedAt: serverTimestamp(),
      rpe: 6, durationMinutes: 45, actualsStorageFormat: 'slotResultsSubcollection',
      actualSlotIds: [],
    }));
  });

  it.each([1, 20])('checks all fifty climbing draft children and seals only %i complete ordered rows', async rowCount => {
    const data = manifest();
    data.climbingSlotIds = data.slotIds;
    data.blocks.forEach(b => { b.type = 'climbingCircuit'; b['rowIds'] = ['row']; });
    data.blocks[49].type = 'freeClimbing';
    const state = await seedRecording(data);
    const ref = await snapshot(state, 'draft');
    for (let i = 0; i < 49; i++) {
      await assertSucceeds(ref.collection('inputs').doc(`slot-${i}`).set({
        slotOrder: i, value: {
          climbingType: 'climbingCircuit', notes: '', rpe: null,
          rowIds: ['row'], circuitRows: [{rowId: 'row', completed: false, notes: '', rpe: null}],
        },
      }));
      await assertSucceeds(ref.collection('checks').doc(`${i}`).set({index: i}));
    }
    await assertFails(ref.collection('inputs').doc('slot-49').set({
      slotOrder: 49, value: {climbingType: 'climbingCircuit', notes: '', rowIds: ['row'],
        circuitRows: [{rowId: 'row', completed: false}]},
    }));
    await assertFails(ref.collection('checks').doc('49').set({index: 49}));
    const child = ref.collection('inputs').doc('slot-49');
    await assertSucceeds(child.set({slotOrder: 49, value: {
      climbingType: 'freeClimbing', notes: '', rpe: 6,
      rowsStorageFormat: 'climbDocumentsV1', rowCount,
    }}));
    await assertFails(ref.collection('checks').doc('49').set({index: 49}));
    await assertFails(child.collection('rowChecks').doc('0').set({index: 0, rowId: 'missing'}));
    await assertFails(saveSnapshotRow(state, child, 'out-of-order', 1));
    await assertFails(saveSnapshotRow(state, child, 'misordered', 1, 0));
    await assertSucceeds(saveSnapshotRow(state, child, 'climb-0', 0));
    await assertFails(saveSnapshotRow(state, child, 'duplicate-order', 0));
    await assertFails(child.collection('rowChecks').doc('1').set({index: 1, rowId: 'climb-0'}));
    if (rowCount > 1) await assertFails(ref.collection('checks').doc('49').set({index: 49}));
    for (let i = 1; i < rowCount; i++) {
      await assertSucceeds(saveSnapshotRow(state, child, `climb-${i}`, i));
    }
    await assertSucceeds(ref.collection('checks').doc('49').set({index: 49}));
    await assertFails(child.collection('climbs').doc('late-climb').set({
      rowId: 'late-climb', gradingSystem: 'vScale', grade: 'V2', attempts: '',
      sent: false, notes: '', order: 0,
    }));
    await assertSucceeds(state.instance.collection('completionDrafts').doc('current').set({
      schemaVersion: 1, instanceId: 'fifty-instance', athleteId: ATHLETE,
      rpe: 6, durationMinutes: 45, currentStep: 49, revision: 1, clientId: 'client',
      updatedAt: new Date(), serverUpdatedAt: serverTimestamp(),
      sourceRoute: '/athlete/workouts/fifty-instance', slotInputs: {},
      inputSnapshotId: ref.id, snapshotSlotIds: data.slotIds,
    }));
  });
});

describe('climbing circuit and free climbing', () => {
  const rows = [
    { rowId: 'row-v', gradingSystem: 'vScale', grade: 'V2', climbs: 3,
      maxAttemptsPerClimb: 2, notes: 'Technique' },
    { rowId: 'row-rope', gradingSystem: 'yds', grade: '5.13a', climbs: 1,
      maxAttemptsPerClimb: null, notes: null },
  ];
  const block = (type = 'climbingCircuit') => ({
    blockId: 'climbing-block', type, sortOrder: 0,
    slotIds: ['climbing-slot'], slotStartOrder: 0, slotCount: 1,
    notes: 'Trainer note', ...(type === 'climbingCircuit' ? { rows } : {}),
  });
  const slot = (type = 'climbingCircuit', linked = true) => ({
    slotId: 'climbing-slot', blockId: 'climbing-block', blockSortOrder: 0,
    slotOrder: 0, sortOrder: 0, exerciseVersion: 1,
    exerciseId: type === 'freeClimbing' ? 'builtin-free-climbing'
      : linked ? 'climb-exercise' : 'builtin-climbing-circuit',
    exerciseName: type === 'freeClimbing' ? 'Free Climbing'
      : linked ? 'Climbing' : 'Climbing Circuit',
    prescription: { mode: 'reps', sets: null, reps: null, durationSeconds: null,
      weight: null, restSeconds: null, notes: null },
  });
  const versionMap = (b, s) => ({
    versionNumber: 1, storageFormat: 'typedWorkoutBlocksV1', publishState: 'draft',
    ownerId: OWNER, blockCount: 1, slotCount: 1,
    blockIds: ['climbing-block'], slotIds: ['climbing-slot'],
    climbingSlotIds: ['climbingCircuit', 'freeClimbing'].includes(b.type) ? ['climbing-slot'] : [],
    blocks: [{ ...b, ...(b.rows ? { rowIds: b.rows.map(r => r.rowId) } : {}) }], slots: [s],
  });

  async function seedAuthoring() {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('workoutTemplates').doc('climbing-workout').set({
        ownerId: OWNER, createdBy: OWNER, currentVersion: 0,
      });
      await db.collection('exerciseTemplates').doc('climb-exercise').set({
        ownerId: OWNER, createdBy: OWNER, currentVersion: 1,
      });
      await db.collection('exerciseTemplates').doc('climb-exercise')
        .collection('exerciseVersions').doc('1').set({ versionNumber: 1 });
    });
  }

  async function publish(b, s, uid = OWNER) {
    b = { ...b, ...(b.rows ? { rowIds: b.rows.map(r => r.rowId) } : {}) };
    const db = testEnv.authenticatedContext(uid).firestore();
    const version = db.collection('workoutTemplates').doc('climbing-workout')
      .collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.set(version, versionMap(b, s));
    batch.set(version.collection('workoutBlocks').doc('climbing-block'), b);
    batch.set(version.collection('exerciseSlots').doc('climbing-slot'), s);
    return batch.commit();
  }

  async function seedCompletion(type = 'climbingCircuit', count = 2, slots = 1, linked = true) {
    await seedProgramWithEnrollment();
    await seedAuthoring();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      const version = db.collection('workoutTemplates').doc('climbing-workout')
        .collection('workoutTemplateVersions').doc('1');
      const b = block(type);
      if (type === 'climbingCircuit') {
        b.rows = Array.from({ length: count }, (_, i) => ({
          ...rows[i % rows.length], rowId: count === 2 ? rows[i].rowId : `row-${i}`,
        }));
      }
      const base = versionMap(b, slot(type, linked));
      const blocks = Array.from({ length: slots }, (_, i) => ({
        ...base.blocks[0], blockId: i === 0 ? 'climbing-block' : `climbing-block-${i}`,
        sortOrder: i, slotStartOrder: i,
        slotIds: [i === 0 ? 'climbing-slot' : `climbing-slot-${i}`],
      }));
      const exerciseSlots = blocks.map((block, i) => ({
        ...slot(type, linked), slotId: block.slotIds[0], blockId: block.blockId,
        blockSortOrder: i, slotOrder: i,
      }));
      await version.set({
        ...base, publishState: 'published', blocks, slots: exerciseSlots,
        blockCount: slots, slotCount: slots,
        blockIds: blocks.map(block => block.blockId),
        slotIds: exerciseSlots.map(slot => slot.slotId),
        climbingSlotIds: exerciseSlots.map(slot => slot.slotId),
      });
      await db.collection('workoutInstances').doc('climbing-instance').set({
        programId: PROGRAM_ID, athleteId: ATHLETE, assignedBy: OWNER,
        workoutTemplateId: 'climbing-workout', workoutTemplateVersion: 1,
        scheduledDate: '2026-10-31', status: 'scheduled',
        actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: [], actuals: [],
      });
    });
  }

  async function publishChunkedCircuits(count = 30, slotsCount = 1, lastRow = {}, linked = false, rests = true) {
    const blocks = Array.from({ length: slotsCount }, (_, i) => ({
      ...block(), blockId: `block-${i}`, sortOrder: i, slotStartOrder: i,
      slotIds: [`slot-${i}`], rowValidation: 'chunksV1',
      rows: Array.from({ length: count }, (_, j) => ({
        ...(rests && j % 2 ? { rowId: `row-${j}`, type: 'rest', durationSeconds: 15, notes: 'Rest' }
          : { ...rows[j % rows.length], rowId: `row-${j}`, workSeconds: 30, restSeconds: 15 }),
        ...(j === count - 1 ? lastRow : {}),
      })),
      rowIds: Array.from({ length: count }, (_, j) => `row-${j}`),
    }));
    const slots = blocks.map((b, i) => ({
      ...slot('climbingCircuit', linked), slotId: b.slotIds[0],
      blockId: b.blockId, blockSortOrder: i, slotOrder: i,
    }));
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('climbing-workout');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.set(version, {
      ...versionMap(blocks[0], slots[0]), blocks, slots,
      blockCount: slotsCount, slotCount: slotsCount,
      blockIds: blocks.map(b => b.blockId), slotIds: slots.map(s => s.slotId),
      climbingSlotIds: slots.map(s => s.slotId),
    });
    for (const b of blocks) batch.set(version.collection('workoutBlocks').doc(b.blockId), b);
    await batch.commit();
    for (const b of blocks) {
      for (let chunk = 0; chunk * 5 < count; chunk++) {
        await version.collection('workoutBlocks').doc(b.blockId).collection('rowChecks')
          .doc(`${chunk}`).set({ chunk, blockSortOrder: b.sortOrder });
      }
      await version.collection('exerciseSlots').doc(b.slotIds[0]).set(slots[b.sortOrder]);
    }
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await seal.commit();
    return version;
  }

  it.each([true, false])('publishes and seals nine 30-row circuits with rest without weakening validation: linked=%s', async linked => {
    await seedAuthoring();
    const version = await publishChunkedCircuits(30, 9, { notes: 'x'.repeat(4000) }, linked);
    expect((await version.get()).data().publishState).toBe('published');
    await assertFails(version.collection('workoutBlocks').doc('block-8')
      .collection('rowChecks').doc('5').update({ chunk: 4 }));
  });

  it('publishes thirty fully configured climbing rows, not just rest rows', async () => {
    await seedAuthoring();
    await assertSucceeds(publishChunkedCircuits(30, 9, { notes: 'x'.repeat(4000) }, true, false));
  });

  it.each([
    { grade: 'V18' }, { gradingSystem: 'colors' }, { climbs: 0 },
    { maxAttemptsPerClimb: 0 }, { workSeconds: 0 }, { restSeconds: '15' },
    { rowId: 'bad/id' }, { surprise: true },
  ])('rejects malformed thirtieth climbing prescriptions: %j', async invalid => {
    await seedAuthoring();
    await assertFails(publishChunkedCircuits(30, 1, invalid, true, false));
  });

  it.each([
    { durationSeconds: 0 }, { durationSeconds: -1 }, { durationSeconds: 1.5 },
    { durationSeconds: '15' }, { grade: 'V2' }, { climbs: 1 },
    { rowId: 'different' }, { notes: 'x'.repeat(4001) }, { notes: 1 },
    { type: 'unknown' }, { gradingSystem: 'vScale' },
  ])('rejects malformed thirtieth rest rows through required receipts: %j', async invalid => {
    await seedAuthoring();
    await assertFails(publishChunkedCircuits(30, 1, invalid));
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('climbing-workout');
    const version = header.collection('workoutTemplateVersions').doc('1');
    await assertFails(version.collection('exerciseSlots').doc('slot-0')
      .set({ ...slot('climbingCircuit', false), slotId: 'slot-0', blockId: 'block-0' }));
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertFails(seal.commit());
    await assertFails(version.collection('workoutBlocks').doc('block-0').collection('rowChecks')
      .doc('5').set({ chunk: 5, blockSortOrder: 0 }));
  });

  it('rejects 31 total circuit rows including rest', async () => {
    await seedAuthoring();
    await assertFails(publishChunkedCircuits(31));
  });

  it('requires every preceding receipt and permits only reverse cleanup', async () => {
    await seedAuthoring();
    await assertFails(publishChunkedCircuits(30, 1, { durationSeconds: 0 }));
    const version = testEnv.authenticatedContext(OWNER).firestore()
      .doc('workoutTemplates/climbing-workout/workoutTemplateVersions/1');
    const checks = version.collection('workoutBlocks').doc('block-0').collection('rowChecks');
    await assertFails(checks.doc('0').delete());
    await assertFails(checks.doc('6').set({ chunk: 6, blockSortOrder: 0 }));
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .doc('workoutTemplates/climbing-workout/workoutTemplateVersions/1/workoutBlocks/block-0/rowChecks/5')
      .set({ chunk: 5, blockSortOrder: 0 }));
    await version.update({ publishState: 'deleting' });
    for (let chunk = 4; chunk >= 0; chunk--) await assertSucceeds(checks.doc(`${chunk}`).delete());
    await assertSucceeds(version.collection('workoutBlocks').doc('block-0').delete());
  });

  it.each([false, true])('prevents receipt orphan reuse across deleted and recreated versions: immutable block=%s', async withBlock => {
    await seedAuthoring();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('climbing-workout');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const child = version.collection('workoutBlocks').doc('climbing-block');
    const checks = child.collection('rowChecks');
    const s = slot('climbingCircuit', false);
    const validRows = Array.from({ length: 30 }, (_, i) => ({
      ...rows[i % rows.length], rowId: `row-${i}`, workSeconds: 30, restSeconds: 15,
    }));
    const createDraft = async (prescribed, includeBlock) => {
      const b = {
        ...block(), rowValidation: 'chunksV1', rows: prescribed,
        rowIds: prescribed.map(r => r.rowId),
      };
      const batch = db.batch();
      batch.set(version, versionMap(b, s));
      if (includeBlock) batch.set(child, b);
      await assertSucceeds(batch.commit());
    };
    await createDraft(validRows, withBlock);
    // A bare manifest cannot mint receipts that escape block cleanup.
    for (let chunk = 0; chunk < 6; chunk++) {
      const write = checks.doc(`${chunk}`).set({ chunk, blockSortOrder: 0 });
      if (withBlock) await assertSucceeds(write);
      else await assertFails(write);
    }
    await assertSucceeds(version.update({ publishState: 'deleting' }));
    if (withBlock) {
      await assertFails(version.update({ blocksCleared: true }));
      await assertFails(child.delete());
      await assertFails(checks.doc('0').delete());
      for (let chunk = 5; chunk >= 0; chunk--) {
        await assertSucceeds(checks.doc(`${chunk}`).delete());
      }
      await assertSucceeds(child.delete());
    }
    await assertSucceeds(version.update({ blocksCleared: true }));
    await assertSucceeds(version.update({ slotsCleared: true }));
    await assertSucceeds(version.delete());

    // Reuse the exact version number and block ID, now with an invalid last
    // row. No old final receipt may authorize this different snapshot.
    const malformed = validRows.map((row, i) => ({
      ...row, ...(i === 29 ? { climbs: 0 } : {}),
    }));
    await createDraft(malformed, true);
    expect((await checks.get()).docs).toHaveLength(0);
    await assertFails(checks.doc('5').set({ chunk: 5, blockSortOrder: 0 }));
    for (let chunk = 0; chunk < 5; chunk++) {
      await assertSucceeds(checks.doc(`${chunk}`).set({ chunk, blockSortOrder: 0 }));
    }
    await assertFails(checks.doc('5').set({ chunk: 5, blockSortOrder: 0 }));
    await assertFails(version.collection('exerciseSlots').doc(s.slotId).set(s));
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertFails(seal.commit());
  });

  it.each(['draft', 'completed'])('validates all thirty result rows under the real expression budget: %s', async state => {
    await seedCompletion('climbingCircuit', 30, 9);
    const ids = Array.from({ length: 30 }, (_, i) => `row-${i}`);
    const input = { climbingType: 'climbingCircuit', notes: '', rpe: null, rowIds: ids,
      circuitRows: ids.map(() => 'L1' + 'x'.repeat(4000)) };
    if (state === 'draft') {
      const inputs = Object.fromEntries(Array.from({ length: 9 }, (_, i) =>
        [i === 0 ? 'climbing-slot' : `climbing-slot-${i}`, input]));
      await assertSucceeds(saveClimbingDraft(draftForInputs(inputs)));
    } else {
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const instance = db.collection('workoutInstances').doc('climbing-instance');
      const slotIds = Array.from({ length: 9 }, (_, i) => i === 0 ? 'climbing-slot' : `climbing-slot-${i}`);
      const batch = db.batch();
      batch.update(instance, {
        status: 'completed', rpe: 7, durationMinutes: 60,
        actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: slotIds,
        actuals: deleteField(), updatedAt: serverTimestamp(),
      });
      for (const [order, id] of slotIds.entries()) {
        batch.set(instance.collection('slotResults').doc(id), { ...result(), ...input, slotOrder: order });
      }
      await assertSucceeds(batch.commit());
    }
  });

  it.each(['M1', '-11', 'L2', 'L0extra', 'L1' + 'x'.repeat(4001), 21, null,
    { completed: 1 }, { rpe: 11 }, { rowId: 'forged' }, { climbs: 1 }])(
    'rejects malformed thirtieth draft and completion results: %j', async invalid => {
      await seedCompletion('climbingCircuit', 30);
      const ids = Array.from({ length: 30 }, (_, i) => `row-${i}`);
      const input = { climbingType: 'climbingCircuit', notes: '', rpe: null, rowIds: ids,
        circuitRows: ids.map((rowId, i) => i === 29 ? invalid : 'B1') };
      await assertFails(saveClimbingDraft(draftForInputs({ 'climbing-slot': input })));
      await assertFails(complete({ ...result(), ...input }));
    });

  it('free climbing can attach only an owned pinned shared instruction exercise', async () => {
    await seedAuthoring();
    const linked = { ...slot('freeClimbing'), exerciseId: 'climb-exercise', exerciseName: 'Climbing' };
    await assertSucceeds(publish(block('freeClimbing'), linked));
  });

  it('rules enforce instruction ownership for free climbing as well as circuits', async () => {
    await seedAuthoring();
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().doc('exerciseTemplates/foreign').set({
        ownerId: STRANGER, createdBy: STRANGER, currentVersion: 1,
      });
      await ctx.firestore().doc('exerciseTemplates/foreign/exerciseVersions/1').set({ versionNumber: 1 });
    });
    await assertFails(publish(block('freeClimbing'), {
      ...slot('freeClimbing'), exerciseId: 'foreign', exerciseName: 'Foreign instruction',
    }));
  });

  it.each([{ exerciseId: 'missing' }, { exerciseVersion: 2 }, { prescription: { mode: 'duration' } }])(
    'rejects invalid free climbing instruction linkage: %j', async invalid => {
      await seedAuthoring();
      await assertFails(publish(block('freeClimbing'),
        { ...slot('freeClimbing'), exerciseId: 'climb-exercise', ...invalid }));
    });

  function result(type = 'climbingCircuit', linked = true) {
    return {
      exerciseId: slot(type, linked).exerciseId, mode: 'reps', slotOrder: 0,
      climbingType: type, notes: 'Athlete note', rpe: type === 'freeClimbing' ? 7 : null,
      ...(type === 'climbingCircuit'
        ? { circuitRows: rows.map(r => ({ rowId: r.rowId, completed: true, rpe: 8, notes: 'Good' })) }
        : { freeRows: [] }),
    };
  }

  async function complete(data, uid = ATHLETE) {
    data = { ...data, rowIds: data.rowIds ?? (data.circuitRows ?? data.freeRows ?? []).map(r => r.rowId) };
    const db = testEnv.authenticatedContext(uid).firestore();
    const instance = db.collection('workoutInstances').doc('climbing-instance');
    const batch = db.batch();
    batch.update(instance, {
      status: 'completed', rpe: 7, durationMinutes: 60,
      actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: ['climbing-slot'],
      actuals: deleteField(), updatedAt: serverTimestamp(),
    });
    batch.set(instance.collection('slotResults').doc('climbing-slot'), data);
    return batch.commit();
  }

  async function saveClimbingDraft(data, uid = ATHLETE) {
    const db = testEnv.authenticatedContext(uid).firestore();
    const ref = db.collection('workoutInstances').doc('climbing-instance')
      .collection('completionDrafts').doc('current');
    const version = (await db.collection('workoutTemplates').doc('climbing-workout')
      .collection('workoutTemplateVersions').doc('1').get()).data();
    const climbing = Object.entries(data.slotInputs as Record<string, any>)
      .filter(([, input]) => input.climbingType);
    const batch = db.batch();
    batch.set(ref, {
      ...data, slotInputs: {}, climbingSlotIds: climbing.map(([id]) => id),
    });
    for (const [id, input] of climbing) {
      batch.set(ref.collection('climbingInputs').doc(id), {
        ...input, slotOrder: version.slotIds.indexOf(id),
        revision: data.revision, clientId: data.clientId,
        serverUpdatedAt: serverTimestamp(),
      });
    }
    return batch.commit();
  }

  function draftForInputs(slotInputs, revision = 1) {
    return {
      schemaVersion: 1, instanceId: 'climbing-instance', athleteId: ATHLETE,
      rpe: 5, durationMinutes: 40, athleteNotes: null, currentStep: 0,
      slotInputs, revision, clientId: 'client', updatedAt: new Date(),
      serverUpdatedAt: serverTimestamp(), sourceRoute: '/athlete/workouts/climbing-instance',
    };
  }

  function documentRow(i, revision = 1) {
    return {
      rowId: `climb-${i}`, order: i, gradingSystem: 'vScale', grade: 'V2',
      attempts: '1', sent: false, notes: '', revision, clientId: 'client',
    };
  }

  async function saveDocumentRows(count, revision, changedIds, override = {}, deletedIds = []) {
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const draft = db.collection('workoutInstances').doc('climbing-instance')
      .collection('completionDrafts').doc('current');
    const child = draft.collection('climbingInputs').doc('climbing-slot');
    const batch = db.batch();
    batch.set(draft, {
      ...draftForInputs({}, revision), climbingSlotIds: ['climbing-slot'],
      climbRowsStorageFormat: 'climbDocumentsV1',
    });
    batch.set(child, {
      climbingType: 'freeClimbing', notes: '', rpe: 7, slotOrder: 0,
      rowsStorageFormat: 'climbDocumentsV1', rowCount: count,
      revision, clientId: 'client', serverUpdatedAt: serverTimestamp(),
    });
    for (const i of changedIds) {
      batch.set(child.collection('climbs').doc(`climb-${i}`),
        {...documentRow(i, revision), ...override});
    }
    for (const i of deletedIds) {
      batch.delete(child.collection('climbs').doc(`climb-${i}`));
    }
    return batch.commit();
  }

  it('allows 100 climb documents and an incremental single-row update', async () => {
    await seedCompletion('freeClimbing');
    await assertSucceeds(saveDocumentRows(100, 1,
      Array.from({length: 100}, (_, i) => i)));
    await assertSucceeds(saveDocumentRows(100, 2, [0], {attempts: '3'}));
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const child = db.collection('workoutInstances').doc('climbing-instance')
      .collection('completionDrafts').doc('current')
      .collection('climbingInputs').doc('climbing-slot');
    expect((await child.collection('climbs').get()).size).toBe(100);
    expect((await child.collection('climbs').doc('climb-1').get()).data().revision).toBe(1);
    await assertFails(child.collection('climbs').doc('climb-0')
      .update({attempts: '4', revision: 3}));
    await assertFails(child.collection('climbs').doc('climb-99').delete());
    await assertSucceeds(saveDocumentRows(99, 3, [], {}, [99]));
    expect((await child.collection('climbs').get()).size).toBe(99);
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .doc('workoutInstances/climbing-instance/completionDrafts/current/climbingInputs/climbing-slot/climbs/climb-0').get());
  });

  it.each([
    {grade: 'purple'}, {gradingSystem: 'unknown'}, {sent: 'yes'},
    {attempts: 1}, {rowId: 'different'}, {extra: true}, {order: -1},
  ])('rejects malformed individual climb %j', async override => {
    await seedCompletion('freeClimbing');
    await assertFails(saveDocumentRows(20, 1, [0], override));
  });

  it('only completes sealed climbs matching the current draft revision', async () => {
    await seedCompletion('freeClimbing');
    await assertSucceeds(saveDocumentRows(20, 1, Array.from({length: 20}, (_, i) => i)));
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc('climbing-instance');
    const completeSealed = () => {
      const batch = db.batch();
      batch.update(instance, {
        status: 'completed', rpe: 7, durationMinutes: 60,
        actualsStorageFormat: 'slotResultsSubcollection',
        actualSlotIds: ['climbing-slot'], actuals: deleteField(),
        updatedAt: serverTimestamp(),
      });
      batch.delete(instance.collection('completionDrafts').doc('current'));
      return batch.commit();
    };
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().doc('workoutInstances/climbing-instance').update({
        freeClimbingSeal: {revision: 0, clientId: 'client', slotIds: ['climbing-slot']},
      });
      await ctx.firestore().doc('workoutInstances/climbing-instance/slotResults/climbing-slot').set({
        rowsStorageFormat: 'climbDocumentsV1', draftRevision: 0,
        draftClientId: 'client', rowCount: 20,
      });
    });
    await assertFails(completeSealed());
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().doc('workoutInstances/climbing-instance').update({
        freeClimbingSeal: {revision: 1, clientId: 'client', slotIds: ['climbing-slot']},
      });
      await ctx.firestore().doc('workoutInstances/climbing-instance/slotResults/climbing-slot')
        .update({draftRevision: 1});
    });
    await assertSucceeds(completeSealed());
    await assertFails(instance.collection('slotResults').doc('climbing-slot')
      .collection('climbs').doc('climb-0').set(documentRow(0)));
  });

  it.each(['climbingCircuit', 'freeClimbing'])(
    'allows nine climbing slots with nine recovery rows per slot: %s', async type => {
      await seedCompletion(type, 9, 9);
      const rowIds = Array.from({ length: 9 }, (_, i) => `row-${i}`);
      const input = {
        climbingType: type, notes: '', rpe: null, rowIds,
        ...(type === 'climbingCircuit'
          ? { circuitRows: rowIds.map(rowId => ({ rowId, completed: true, rpe: 10, notes: 'Controlled' })) }
          : { freeRows: rowIds.map(rowId => ({ rowId, gradingSystem: 'yds', grade: '5.13a', attempts: '', sent: false, notes: 'Controlled' })) }),
      };
      await assertSucceeds(saveClimbingDraft(draftForInputs(Object.fromEntries(
        Array.from({ length: 9 }, (_, i) => [i === 0 ? 'climbing-slot' : `climbing-slot-${i}`, input]),
      ))));
    },
  );

  it.each(['climbingCircuit', 'freeClimbing'])(
    'allows completing nine climbing slots with nine result rows per slot: %s', async type => {
      await seedCompletion(type, 9, 9);
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const instance = db.collection('workoutInstances').doc('climbing-instance');
      const batch = db.batch();
      const ids = Array.from({ length: 9 }, (_, i) => i === 0 ? 'climbing-slot' : `climbing-slot-${i}`);
      const rowIds = Array.from({ length: 9 }, (_, i) => `row-${i}`);
      batch.update(instance, {
        status: 'completed', rpe: 7, durationMinutes: 60,
        actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: ids,
        actuals: deleteField(), updatedAt: serverTimestamp(),
      });
      for (const [order, id] of ids.entries()) {
        batch.set(instance.collection('slotResults').doc(id), {
          ...result(type), slotOrder: order, rowIds,
          ...(type === 'climbingCircuit'
            ? { circuitRows: rowIds.map(rowId => ({ rowId, completed: true, rpe: 10, notes: 'Controlled' })) }
            : { freeRows: rowIds.map(rowId => ({ rowId, gradingSystem: 'yds', grade: '5.13a', attempts: 2, sent: true, notes: 'Controlled' })) }),
        });
      }
      await assertSucceeds(batch.commit());
    },
  );

  it('bounds climbing recovery notes and count text without requiring a finished count', async () => {
    await seedCompletion('freeClimbing');
    const row = {
      rowId: 'row-a', gradingSystem: 'vScale', grade: 'V2',
      attempts: '\n', sent: false, notes: 'x'.repeat(3999) + '\n',
    };
    const input = { climbingType: 'freeClimbing', notes: '', rpe: 10, rowIds: ['row-a'], freeRows: [row] };
    await assertSucceeds(saveClimbingDraft(draftForInputs({ 'climbing-slot': input })));
    for (const invalid of [
      { notes: 'x'.repeat(4001) }, { notes: 1 }, { notes: [] },
      { attempts: '1'.repeat(21) }, { attempts: 2 }, { sent: null },
    ]) {
      await assertFails(saveClimbingDraft(draftForInputs({
        'climbing-slot': { ...input, freeRows: [{ ...row, ...invalid }] },
      }, 2)));
    }
  });

  it('rejects standalone child rewrites and incomplete climbing draft generations', async () => {
    await seedCompletion('freeClimbing', 2, 9);
    const inputs = Object.fromEntries(Array.from({ length: 9 }, (_, i) => [
      i === 0 ? 'climbing-slot' : `climbing-slot-${i}`,
      { climbingType: 'freeClimbing', notes: '', rpe: null, rowIds: [], freeRows: [] },
    ]));
    await assertSucceeds(saveClimbingDraft(draftForInputs(inputs)));
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const ref = db.collection('workoutInstances').doc('climbing-instance')
      .collection('completionDrafts').doc('current');
    await assertFails(ref.collection('climbingInputs').doc('climbing-slot').update({ notes: 'Unversioned' }));
    await assertFails(ref.collection('climbingInputs').doc('climbing-slot-8').delete());
    const incomplete = db.batch();
    incomplete.set(ref, { ...draftForInputs({}), climbingSlotIds: Object.keys(inputs), revision: 2 });
    for (let i = 0; i < 8; i++) {
      const id = i === 0 ? 'climbing-slot' : `climbing-slot-${i}`;
      incomplete.set(ref.collection('climbingInputs').doc(id), {
        ...inputs[id], slotOrder: i, revision: 2, clientId: 'client', serverUpdatedAt: serverTimestamp(),
      });
    }
    await assertFails(incomplete.commit());
    await assertFails(testEnv.authenticatedContext(STRANGER).firestore()
      .collection('workoutInstances').doc('climbing-instance').collection('completionDrafts')
      .doc('current').collection('climbingInputs').doc('climbing-slot').get());
  });

  it.each([true, false])('publishes nine timed circuit rows within the expression budget: linked=%s', async linked => {
    await seedAuthoring();
    const b = { ...block(), rows: Array.from({ length: 9 }, (_, i) => ({
      ...rows[i % rows.length], rowId: `timed-${i}`, workSeconds: 30, restSeconds: 15,
    })) };
    await assertSucceeds(publish(b, slot('climbingCircuit', linked)));
    await assertFails(publish(b, slot('climbingCircuit', linked), ATHLETE));
  });

  it('publishes optional overall free climbing countdowns', async () => {
    await seedAuthoring();
    await assertSucceeds(publish(
      { ...block('freeClimbing'), workSeconds: 30, restSeconds: 15 }, slot('freeClimbing')));
  });

  it.each([true, false])('publishes and seals editor-shaped free climbing followed by circuit: linked=%s', async linked => {
    await seedAuthoring();
    const blocks = ['freeClimbing', 'climbingCircuit'].map((type, i) => ({
      ...block(type), blockId: `block-${i}`, sortOrder: i, slotStartOrder: i,
      slotIds: [`slot-${i}`], title: null, notes: null,
      ...(type === 'climbingCircuit'
        ? { rowIds: rows.map(r => r.rowId) }
        : { workSeconds: 30, restSeconds: 15 }),
    }));
    const slots = blocks.map((b, i) => ({
      ...slot(b.type, linked), slotId: b.slotIds[0], blockId: b.blockId,
      blockSortOrder: i, slotOrder: i,
    }));
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('climbing-workout');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.set(version, {
      ...versionMap(blocks[0], slots[0]), publishedAt: new Date(), childWorkouts: [],
      blocks, slots, blockCount: 2, slotCount: 2,
      blockIds: blocks.map(b => b.blockId), slotIds: slots.map(s => s.slotId),
      climbingSlotIds: slots.map(s => s.slotId),
    });
    for (const b of blocks) batch.set(version.collection('workoutBlocks').doc(b.blockId), b);
    for (const s of slots) batch.set(version.collection('exerciseSlots').doc(s.slotId), s);
    await assertSucceeds(batch.commit());
    await assertSucceeds(db.runTransaction(async transaction => {
      await transaction.get(header);
      await transaction.get(version);
      transaction.update(version, { publishState: 'published' });
      transaction.update(header, { currentVersion: 1, updatedBy: OWNER });
    }));
  });

  it.each([true, false])('publishes nine timed circuits with nine rows each and seals: linked=%s', async linked => {
    await seedAuthoring();
    const blocks = Array.from({ length: 9 }, (_, i) => ({
      ...block(), blockId: `block-${i}`, sortOrder: i, slotStartOrder: i,
      slotIds: [`slot-${i}`],
      rows: Array.from({ length: 9 }, (_, j) => ({
        ...rows[j % rows.length], rowId: `row-${j}`,
        workSeconds: 30, restSeconds: 15,
      })),
      rowIds: Array.from({ length: 9 }, (_, j) => `row-${j}`),
    }));
    const slots = blocks.map((b, i) => ({
      ...slot('climbingCircuit', linked), slotId: b.slotIds[0],
      blockId: b.blockId, blockSortOrder: i, slotOrder: i,
    }));
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('climbing-workout');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.set(version, {
      ...versionMap(blocks[0], slots[0]), blocks, slots,
      blockCount: 9, slotCount: 9, blockIds: blocks.map(b => b.blockId),
      slotIds: slots.map(s => s.slotId), climbingSlotIds: slots.map(s => s.slotId),
    });
    for (const b of blocks) batch.set(version.collection('workoutBlocks').doc(b.blockId), b);
    for (const s of slots) batch.set(version.collection('exerciseSlots').doc(s.slotId), s);
    await assertSucceeds(batch.commit());
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertSucceeds(seal.commit());
  });

  it.each(['workSeconds', 'restSeconds'])('rejects invalid prescribed %s in every circuit row and free climbing', async field => {
    await seedAuthoring();
    for (const invalid of [0, -1, 1.5, '30']) {
      for (const index of Array.from({ length: 9 }, (_, i) => i)) {
        const timedRows = Array.from({ length: 9 }, (_, i) => ({
          ...rows[i % rows.length], rowId: `timed-${i}`, [field]: i === index ? invalid : 30,
        }));
        await assertFails(publish({ ...block(), rows: timedRows }, slot('climbingCircuit', false)));
      }
      await assertFails(publish({ ...block('freeClimbing'), [field]: invalid }, slot('freeClimbing')));
    }
  });

  it('rejects malformed or misplaced reserved result slots', async () => {
    await seedAuthoring();
    const s = slot('climbingCircuit', false);
    for (const invalid of [
      { ...s, exerciseName: 'Climbing' },
      { ...s, exerciseVersion: 2 },
      { ...s, sortOrder: 1 },
      { ...s, prescription: { ...s.prescription, reps: 3 } },
      { ...s, exerciseId: 'builtin-free-climbing', exerciseName: 'Free Climbing' },
    ]) {
      await assertFails(publish(block(), invalid));
    }
    await assertFails(publish(block('standardExercise'), s));
    await assertFails(publish(block('freeClimbing'), s));
  });

  it.each([null, 0, 2])('preserves owned pinned-version bounds with currentVersion=%s', async current => {
    await seedAuthoring();
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().collection('exerciseTemplates').doc('climb-exercise')
        .update({ currentVersion: current === null ? deleteField() : current });
    });
    for (const version of [0, (current ?? 1) + 1]) {
      await assertFails(publish(block(), { ...slot(), exerciseVersion: version }));
    }
    if (current === 0) await assertFails(publish(block(), slot()));
    else await assertSucceeds(publish(block(), slot()));
  });

  it('accepts unlinked circuit completion without timing actuals', async () => {
    await seedCompletion('climbingCircuit', 2, 1, false);
    for (const field of ['workSeconds', 'restSeconds']) {
      const actual = result('climbingCircuit', false);
      actual.circuitRows[0][field] = 30;
      await assertFails(complete(actual));
    }
    await assertSucceeds(complete(result('climbingCircuit', false)));
  });

  it.each(['climbingCircuit', 'freeClimbing'])('allows owner publish and immutable seal: %s', async type => {
    await seedAuthoring();
    await assertSucceeds(publish({
      ...block(type), videoUrl: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ',
    }, slot(type)));
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('climbing-workout');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertSucceeds(seal.commit());
    await assertFails(version.collection('workoutBlocks').doc('climbing-block').update({ notes: 'Changed' }));
    await assertFails(version.collection('workoutBlocks').doc('climbing-block').update({
      videoUrl: 'https://example.test/replaced-drill.mp4',
    }));
    await assertFails(version.collection('exerciseSlots').doc('climbing-slot').delete());
  });

  it.each(['climbingCircuit', 'freeClimbing'])('rejects invalid drill video URLs: %s', async type => {
    await seedAuthoring();
    for (const videoUrl of [
      123, 'javascript:alert(1)', 'http://example.test/drill.mp4', 'https://',
      'https://youtu.be/dQw4w9WgXcQ', 'https://user:password@example.test/drill.mp4',
      `https://example.test/${'x'.repeat(2048)}`,
    ]) {
      await assertFails(publish({ ...block(type), videoUrl }, slot(type)));
    }
  });

  it.each([
    { rows: [{ ...rows[0], climbs: 0 }] },
    { rows: [{ ...rows[0], maxAttemptsPerClimb: 0 }] },
    { rows: [{ ...rows[0], grade: 'Red' }] },
    { rows: [{ ...rows[0], gradingSystem: 'yds' }] },
    { rows: [{ ...rows[0], grade: 'V2 ' }] },
    { rows: [{ ...rows[0], rowId: '' }] },
    { rows: [rows[0], rows[0]] },
    { rows: [] },
    { rows: Array.from({ length: 10 }, (_, i) => ({ ...rows[0], rowId: `r${i}` })) },
    { rows: [{ ...rows[0], actualAttempts: 3 }] },
  ])('denies invalid climbing circuit authoring %j', async invalid => {
    await seedAuthoring();
    await assertFails(publish({ ...block(), ...invalid }, slot()));
  });

  it.each([1, 2, 3, 4, 5, 6, 7, 8, 9])('allows %s climbing rows without multiplying exercise slots', async count => {
    await seedAuthoring();
    await assertSucceeds(publish({
      ...block(), videoUrl: 'https://example.test/circuit-drill.mp4',
      rows: Array.from({ length: count }, (_, i) => ({ ...rows[0], rowId: `r${i}` })),
    }, slot()));
  });

  it('denies climbing circuit foreign exercise and non-owner authoring', async () => {
    await seedAuthoring();
    await assertFails(publish(block(), slot(), STRANGER));
    await assertFails(publish(block(), { ...slot(), exerciseId: 'missing-exercise' }));
  });

  it('denies invalid rows in the circuit tail guarded by the mandatory slot child', async () => {
    await seedAuthoring();
    const nine = Array.from({ length: 9 }, (_, i) => ({ ...rows[0], rowId: `r${i}` }));
    nine[8].climbs = 0;
    await assertFails(publish({ ...block(), rows: nine }, slot()));
  });

  it('free climbing built-in exemption cannot authorize another block or a prescription', async () => {
    await seedAuthoring();
    await assertFails(publish({ ...block('freeClimbing'), grade: 'V2' }, slot('freeClimbing')));
    await assertFails(publish(block('freeClimbing'), {
      ...slot('freeClimbing'), prescription: { mode: 'reps', sets: 3 },
    }));
    await assertFails(publish(block(), slot('freeClimbing')));
    await assertFails(publish(block('freeClimbing'), slot('freeClimbing'), STRANGER));
  });

  it('allows canonical no-color single-route authoring and preserves old color protections', async () => {
    await seedAuthoring();
    await assertFails(publish({
      ...block('climbingRoute'), grade: 'gym grade', color: '',
    }, slot()));
    await assertFails(publish({
      ...block('climbingRoute'), grade: 'V2', color: 'Red', gradingSystem: 'vScale',
    }, slot()));
    await assertSucceeds(publish({
      ...block('climbingRoute'), grade: '5.13a', color: '', gradingSystem: 'yds',
    }, slot()));
  });

  it('allows unchanged legacy arbitrary grade and color', async () => {
    await seedAuthoring();
    await assertSucceeds(publish({
      ...block('climbingRoute'), grade: 'gym 6b+', color: 'Purple',
    }, slot()));
  });

  it('publishes and seals a route without attached instructions', async () => {
    await seedAuthoring();
    const b = {
      ...block('climbingRoute'), grade: 'V3', color: '', gradingSystem: 'vScale',
      targetAttempts: 3,
    };
    const s = {
      ...slot(), exerciseId: 'builtin-climbing-route', exerciseName: 'Climbing Route',
    };
    await assertFails(publish(b, s, STRANGER));
    for (const invalid of [
      { ...s, exerciseName: 'Wrong name' },
      { ...s, exerciseVersion: 2 },
      { ...s, sortOrder: 1 },
      { ...s, prescription: { ...s.prescription, mode: 'time' } },
      { ...s, prescription: { ...s.prescription, reps: 3 } },
    ]) await assertFails(publish(b, invalid));
    for (const type of ['standardExercise', 'freeClimbing', 'climbingCircuit']) {
      await assertFails(publish(block(type), s));
    }
    await assertSucceeds(publish(b, s));
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('climbing-workout');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.update(version, { publishState: 'published' });
    batch.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertSucceeds(batch.commit());
  });

  it('completes an unlinked route and preserves immutable history', async () => {
    await seedCompletion();
    await testEnv.withSecurityRulesDisabled(async ctx => {
      const b = {
        ...block('climbingRoute'), grade: 'V3', color: '', gradingSystem: 'vScale',
        targetAttempts: 3,
      };
      const s = {
        ...slot(), exerciseId: 'builtin-climbing-route', exerciseName: 'Climbing Route',
      };
      await ctx.firestore().doc('workoutTemplates/climbing-workout/workoutTemplateVersions/1')
        .set({ ...versionMap(b, s), publishState: 'published' });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc('climbing-instance');
    const saved = instance.collection('slotResults').doc('climbing-slot');
    const batch = db.batch();
    batch.update(instance, {
      status: 'completed', rpe: 7, durationMinutes: 30,
      actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: ['climbing-slot'],
      actuals: deleteField(), updatedAt: serverTimestamp(),
    });
    batch.set(saved, {
      exerciseId: 'builtin-climbing-route', mode: 'reps', slotOrder: 0,
      attempts: 2, sent: true,
    });
    await assertSucceeds(batch.commit());
    await assertSucceeds(saved.get());
    await assertFails(saved.update({ attempts: 4 }));
    await assertFails(saved.delete());
  });

  it.each(['climbingCircuit', 'freeClimbing'])('allows athlete completion and denies history mutation: %s', async type => {
    await seedCompletion(type);
    await assertSucceeds(complete(result(type)));
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const saved = athleteDb.collection('workoutInstances').doc('climbing-instance')
      .collection('slotResults').doc('climbing-slot');
    await assertSucceeds(saved.get());
    await assertFails(saved.update({ notes: 'Changed' }));
    await assertFails(saved.delete());
  });

  it('allows free climbing actual grade rows including YDS and no max attempts', async () => {
    await seedCompletion('freeClimbing');
    await assertSucceeds(complete({
      ...result('freeClimbing'),
      freeRows: [{ rowId: 'actual-row', gradingSystem: 'yds', grade: '5.13a', attempts: 2, sent: true, notes: 'Clean' }],
    }));
  });

  it('allows all nine optional free climbing actual rows', async () => {
    await seedCompletion('freeClimbing');
    await assertSucceeds(complete({
      ...result('freeClimbing'),
      freeRows: Array.from({ length: 9 }, (_, i) => ({
        rowId: `actual-${i}`, gradingSystem: 'yds', grade: '5.13a', attempts: 2, sent: false, notes: null,
      })),
    }));
  });

  it('allows all nine prescribed circuit result rows', async () => {
    await seedCompletion('climbingCircuit', 9);
    await assertSucceeds(complete({
      ...result(),
      circuitRows: Array.from({ length: 9 }, (_, i) => ({
        rowId: `row-${i}`, completed: i % 2 === 0, rpe: 8, notes: null,
      })),
    }));
  });

  it.each([
    { circuitRows: [{ rowId: 'wrong', completed: true }] },
    { circuitRows: rows.map(r => ({ rowId: r.rowId, completed: true, rpe: 11 })) },
    { circuitRows: rows.map(r => ({ rowId: r.rowId, completed: true, attempts: 1 })) },
    { attempts: 1 },
    { rpe: 6 },
    { freeRows: [] },
    { climbingType: 'freeClimbing' },
  ])('denies invalid climbing circuit completion %j', async invalid => {
    await seedCompletion();
    await assertFails(complete({ ...result(), ...invalid }));
  });

  it.each([
    { rpe: 0 },
    { freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'V2', attempts: 0, sent: false }] },
    { freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'V2', attempts: -1, sent: true }] },
    { freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'V2', attempts: 1.5, sent: true }] },
    { freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'V2', attempts: 1 }] },
    { freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'V2', attempts: 1, sent: 'true' }] },
    { freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'V2', climbs: 2 }] },
    { freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'Red', attempts: 2, sent: false }] },
    { freeRows: [{ rowId: 'a', gradingSystem: 'yds', grade: '5.13a', attempts: 2, sent: true, maxAttemptsPerClimb: 3 }] },
    { freeRows: [0, 1].map(() => ({ rowId: 'duplicate', gradingSystem: 'vScale', grade: 'V2', attempts: 1, sent: false })) },
    { freeRows: Array.from({ length: 10 }, (_, i) => ({ rowId: `a${i}`, gradingSystem: 'vScale', grade: 'V2', attempts: 1, sent: true })) },
  ])('denies invalid free climbing completion %j', async invalid => {
    await seedCompletion('freeClimbing');
    await assertFails(complete({ ...result('freeClimbing'), ...invalid }));
  });

  it.each([OWNER, STRANGER])('denies another identity completing climbing: %s', async uid => {
    await seedCompletion();
    await assertFails(complete(result(), uid));
  });

  it('cannot omit all climbing results while completing a workout', async () => {
    await seedCompletion();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(db.collection('workoutInstances').doc('climbing-instance').update({
      status: 'completed', rpe: 7, durationMinutes: 60,
    }));
  });

  it('validates climbing recovery draft row shapes and immutable IDs', async () => {
    await seedCompletion();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const draftRef = db.collection('workoutInstances').doc('climbing-instance')
      .collection('completionDrafts').doc('current');
    const draft = {
      schemaVersion: 1, instanceId: 'climbing-instance', athleteId: ATHLETE,
      rpe: 5, durationMinutes: 40, athleteNotes: null, currentStep: 0,
      slotInputs: {
        'climbing-slot': {
          climbingType: 'climbingCircuit', notes: '', rpe: null,
          circuitRows: result().circuitRows,
          rowIds: rows.map(r => r.rowId),
        },
      },
      revision: 1, clientId: 'client', updatedAt: new Date(), serverUpdatedAt: serverTimestamp(),
      sourceRoute: '/athlete/workouts/climbing-instance',
    };
    await assertSucceeds(saveClimbingDraft(draft));
    await assertFails(saveClimbingDraft({
      ...draft, revision: 2,
      slotInputs: { 'climbing-slot': { ...draft.slotInputs['climbing-slot'], circuitRows: [{ rowId: 'wrong', completed: true }] } },
    }));
  });

  it('allows unfinished free climbing recovery input but rejects color grades', async () => {
    await seedCompletion('freeClimbing');
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const draftRef = db.collection('workoutInstances').doc('climbing-instance')
      .collection('completionDrafts').doc('current');
    const input = { climbingType: 'freeClimbing', notes: '', rpe: 6, rowIds: ['a'],
      freeRows: [{ rowId: 'a', gradingSystem: 'vScale', grade: 'V2', attempts: '', sent: false, notes: '' }] };
    const draft = {
      schemaVersion: 1, instanceId: 'climbing-instance', athleteId: ATHLETE,
      rpe: 5, durationMinutes: 40, athleteNotes: null, currentStep: 0,
      slotInputs: { 'climbing-slot': input },
      revision: 1, clientId: 'client', updatedAt: new Date(), serverUpdatedAt: serverTimestamp(),
      sourceRoute: '/athlete/workouts/climbing-instance',
    };
    await assertSucceeds(saveClimbingDraft(draft));
    await assertFails(saveClimbingDraft({
      ...draft, revision: 2,
      slotInputs: { 'climbing-slot': { ...input, freeRows: [{ ...input.freeRows[0], grade: 'Red' }] } },
    }));
  });

  it.each(['climbingCircuit', 'freeClimbing'])('allows nine climbing recovery rows: %s', async type => {
    await seedCompletion(type, 9);
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const rowIds = Array.from({ length: 9 }, (_, i) => `row-${i}`);
    const input = {
      climbingType: type, notes: '', rpe: null, rowIds,
      ...(type === 'climbingCircuit'
        ? { circuitRows: rowIds.map(rowId => ({ rowId, completed: false, rpe: null, notes: '' })) }
        : { freeRows: rowIds.map(rowId => ({ rowId, gradingSystem: 'yds', grade: '5.13a', attempts: '', sent: false, notes: '' })) }),
    };
    await assertSucceeds(saveClimbingDraft({
        schemaVersion: 1, instanceId: 'climbing-instance', athleteId: ATHLETE,
        rpe: 5, durationMinutes: 40, athleteNotes: null, currentStep: 0,
        slotInputs: { 'climbing-slot': input }, revision: 1, clientId: 'client',
        updatedAt: new Date(), serverUpdatedAt: serverTimestamp(),
        sourceRoute: '/athlete/workouts/climbing-instance',
      }));
  });
});

// ─── Anonymous access denied ───

describe('anonymous access', () => {
  it('denies all reads to unauthenticated users', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('users').doc('u1').set({ name: 'A' });
    });
    const db = testEnv.unauthenticatedContext().firestore();
    await assertFails(db.collection('users').doc('u1').get());
  });

  it('denies writes to unauthenticated users', async () => {
    const db = testEnv.unauthenticatedContext().firestore();
    await assertFails(db.collection('users').doc('u1').set({ name: 'A' }));
  });
});

// ─── Users collection ───

describe('users', () => {
  it('allows any signed-in user to read any profile', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('users').doc(OWNER).set({ name: 'Owner' });
    });
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertSucceeds(db.collection('users').doc(OWNER).get());
  });

  it('allows user to write own profile', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(db.collection('users').doc(OWNER).set({ name: 'Me' }));
  });

  it('denies writing another user profile', async () => {
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(db.collection('users').doc(OWNER).set({ name: 'Hacked' }));
  });
});

describe('YouTube channel catalogues', () => {
  const CHANNEL_ID = 'UCaaaaaaaaaaaaaaaaaaaaaa';

  beforeEach(async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const manifest = ctx.firestore()
        .collection('youtubeChannelCatalogs')
        .doc(CHANNEL_ID);
      await manifest.set({
        title: 'Public Training',
        status: 'ready',
        activeGeneration: 'generation-1',
      });
      await manifest.collection('pages').doc('generation-1-000000').set({
        generation: 'generation-1',
        pageIndex: 0,
        videos: [{id: 'videoId0001', title: 'Squat'}],
      });
    });
  });

  it('allows authenticated reads of manifests and pages', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const manifest = db.collection('youtubeChannelCatalogs').doc(CHANNEL_ID);
    await assertSucceeds(manifest.get());
    await assertSucceeds(manifest.collection('pages').get());
  });

  it('denies unauthenticated reads', async () => {
    const db = testEnv.unauthenticatedContext().firestore();
    const manifest = db.collection('youtubeChannelCatalogs').doc(CHANNEL_ID);
    await assertFails(manifest.get());
    await assertFails(manifest.collection('pages').get());
  });

  it('denies client create, update, and delete for manifests and pages',
      async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const manifest = db.collection('youtubeChannelCatalogs').doc(CHANNEL_ID);
    const page = manifest.collection('pages').doc('generation-1-000000');
    await assertFails(
      db.collection('youtubeChannelCatalogs').doc('UCbbbbbbbbbbbbbbbbbbbbbb')
        .set({status: 'ready'})
    );
    await assertFails(manifest.update({status: 'error'}));
    await assertFails(manifest.delete());
    await assertFails(page.set({videos: []}));
    await assertFails(page.update({pageIndex: 1}));
    await assertFails(page.delete());
  });
});

// ─── Trainer-client relationships ───

describe('trainerClientRelationships', () => {
  function activeRelationship(trainerId = OWNER, athleteId = ATHLETE) {
    return {
      trainerId,
      athleteId,
      status: 'active',
      startedAt: serverTimestamp(),
      endedAt: null,
      createdAt: serverTimestamp(),
      createdBy: trainerId,
      updatedAt: serverTimestamp(),
      updatedBy: trainerId,
      deletedAt: null,
      deletedBy: null,
    };
  }

  it('allows a trainer to create their relationship', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID)
        .set(activeRelationship())
    );
  });

  it('allows an owner to read a legacy enrollment and backfill its relationship',
      async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('enrollments').doc(ENROLLMENT_ID).set({
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        addedBy: OWNER,
        status: 'active',
      });
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const enrollments = await assertSucceeds(
      db.collection('enrollments')
        .where('addedBy', '==', OWNER)
        .where('status', '==', 'active')
        .get()
    );
    expect(enrollments.docs).toHaveLength(1);
    await assertSucceeds(
      db.runTransaction(async (transaction) => {
        const relationship = db.collection('trainerClientRelationships')
          .doc(RELATIONSHIP_ID);
        const enrollment = db.collection('enrollments').doc(ENROLLMENT_ID);
        const existing = await transaction.get(relationship);
        expect(existing.exists).toBe(false);
        expect((await transaction.get(enrollment)).exists).toBe(true);
        transaction.set(relationship, activeRelationship());
      })
    );
  });

  it('denies athlete-created and self relationships', async () => {
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      athleteDb.collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID)
        .set(activeRelationship())
    );

    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      ownerDb.collection('trainerClientRelationships')
        .doc(`${OWNER}_${OWNER}`)
        .set(activeRelationship(OWNER, OWNER))
    );
  });

  it('allows only participants to read a relationship', async () => {
    await seedActiveRelationship();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const strangerDb = testEnv.authenticatedContext(STRANGER).firestore();
    const ref = (db) => db.collection('trainerClientRelationships')
      .doc(RELATIONSHIP_ID);

    await assertSucceeds(ref(ownerDb).get());
    await assertSucceeds(ref(athleteDb).get());
    await assertFails(ref(strangerDb).get());
  });

  it('allows participants to query only their relationships', async () => {
    await seedActiveRelationship();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const strangerDb = testEnv.authenticatedContext(STRANGER).firestore();

    await assertSucceeds(
      ownerDb.collection('trainerClientRelationships')
        .where('trainerId', '==', OWNER)
        .where('status', '==', 'active')
        .get()
    );
    await assertSucceeds(
      athleteDb.collection('trainerClientRelationships')
        .where('athleteId', '==', ATHLETE)
        .where('status', '==', 'active')
        .get()
    );
    await assertFails(
      strangerDb.collection('trainerClientRelationships')
        .where('trainerId', '==', OWNER)
        .where('status', '==', 'active')
        .get()
    );
  });

  it('allows the trainer to end but not reassign a relationship', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await db.collection('trainerClientRelationships')
      .doc(RELATIONSHIP_ID)
      .set(activeRelationship());
    const ref = db.collection('trainerClientRelationships').doc(RELATIONSHIP_ID);

    await assertSucceeds(ref.update({
      status: 'ending',
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
    await assertSucceeds(ref.update({
      status: 'ended',
      endedAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
    await assertFails(ref.update({
      athleteId: STRANGER,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
  });

  it('denies athlete lifecycle updates and all hard deletes', async () => {
    await seedActiveRelationship();
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      athleteDb.collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID)
        .update({
          status: 'ended',
          endedAt: serverTimestamp(),
          updatedAt: serverTimestamp(),
          updatedBy: ATHLETE,
        })
    );

    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      ownerDb.collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID)
        .delete()
    );
  });
});

// ─── Feedback (authenticated create, client write-only) ───

describe('feedback', () => {
  function validFeedback(userId = OWNER) {
    return {
      userId,
      type: 'bug',
      body: 'The calendar did not advance.',
      appVersion: '0.1.0',
      platform: 'web',
      deviceModel: 'web-browser',
      screenName: 'HomeScreen',
      status: 'new',
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
    };
  }

  it('allows an authenticated user to submit feedback for self', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('feedback').doc('feedback-1').set(validFeedback())
    );
  });

  it('denies anonymous feedback', async () => {
    const db = testEnv.unauthenticatedContext().firestore();
    await assertFails(
      db.collection('feedback').doc('feedback-1').set(validFeedback())
    );
  });

  it('denies submitting feedback for another user', async () => {
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('feedback').doc('feedback-1').set(validFeedback(OWNER))
    );
  });

  it('denies client reads, updates, and deletes', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('feedback').doc('feedback-1')
        .set({ ...validFeedback(), createdAt: new Date(), updatedAt: new Date() });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('feedback').doc('feedback-1');
    await assertFails(ref.get());
    await assertFails(ref.update({ status: 'reviewed' }));
    await assertFails(ref.delete());
  });

  it('denies malformed feedback', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('feedback').doc('feedback-1').set({
        ...validFeedback(),
        type: 'other',
      })
    );
    await assertFails(
      db.collection('feedback').doc('feedback-2').set({
        ...validFeedback(),
        extraField: 'unexpected',
      })
    );
  });
});

// ─── Exercise notes (private subcollection) ───

describe('exerciseNotes', () => {
  it('allows user to read/write own notes', async () => {
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const ref = db.collection('users').doc(ATHLETE)
      .collection('exerciseNotes').doc('squat-1');
    await assertSucceeds(ref.set({ note: 'Keep back straight' }));
    await assertSucceeds(ref.get());
  });

  it('denies reading another user notes', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('users').doc(ATHLETE)
        .collection('exerciseNotes').doc('squat-1')
        .set({ note: 'Private' });
    });
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('users').doc(ATHLETE)
        .collection('exerciseNotes').doc('squat-1').get()
    );
  });

  it('denies writing another user notes', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('users').doc(ATHLETE)
        .collection('exerciseNotes').doc('squat-1')
        .set({ note: 'Coach override' })
    );
  });
});

// ─── Usernames ───

describe('usernames', () => {
  it('allows creating a username for self', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('usernames').doc('myname').set({ uid: OWNER })
    );
  });

  it('denies creating a username for another user', async () => {
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('usernames').doc('stolen').set({ uid: OWNER })
    );
  });

  it('denies updating an existing username', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('usernames').doc('taken').set({ uid: OWNER });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('usernames').doc('taken').update({ uid: STRANGER })
    );
  });

  it('denies deleting a username', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('usernames').doc('perm').set({ uid: OWNER });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(db.collection('usernames').doc('perm').delete());
  });
});

// ─── Exercise Templates ───

describe('exerciseTemplates', () => {
  function canonicalAppYoutubeMetadata() {
    return {
      videoId: 'videoId0001',
      title: 'Squat tutorial',
      thumbnailUrl: 'https://i.ytimg.com/vi/videoId0001/hqdefault.jpg',
      thumbnailWidth: 480,
      thumbnailHeight: 360,
      channelId: 'UCaaaaaaaaaaaaaaaaaaaaaa',
      channelTitle: 'Public Trainer',
      canonicalUrl: 'https://www.youtube.com/watch?v=videoId0001',
    };
  }

  function canonicalAppExerciseVersion(
    versionNumber: number,
    overrides: Record<string, unknown> = {}
  ) {
    return {
      versionNumber,
      name: versionNumber == 1 ? 'Squat' : 'Front Squat',
      description: 'Barbell squat',
      instructions: 'Brace and squat',
      videoUrl: 'https://www.youtube.com/watch?v=videoId0001',
      youtubeMetadata: canonicalAppYoutubeMetadata(),
      mediaUrls: [],
      exerciseType: 'strength',
      measurementConfiguration: {
        primary: 'weight',
        secondary: ['repetitions'],
      },
      gradingConfiguration: null,
      publishedAt: serverTimestamp(),
      publishedBy: OWNER,
      ...overrides,
    };
  }

  async function seedVersionedExercise() {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('exerciseTemplates').doc('e1').set({
        ownerId: OWNER, currentVersion: 1, createdBy: OWNER,
        createdAt: new Date(), updatedAt: new Date(), updatedBy: OWNER,
        deletedAt: null, deletedBy: null,
      });
      await db.collection('exerciseTemplates').doc('e1')
        .collection('exerciseVersions').doc('1').set({
          versionNumber: 1,
          name: 'Squat',
          description: 'Barbell squat',
          instructions: 'Brace and squat',
          videoUrl: null,
          mediaUrls: [],
          exerciseType: 'strength',
          measurementConfiguration: {
            primary: 'weight',
            secondary: ['repetitions'],
          },
          gradingConfiguration: null,
          publishedAt: new Date(),
          publishedBy: OWNER,
        });
    });
  }

  async function seedLegacyExercise() {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('exerciseTemplates').doc('legacy').set({
        name: 'Legacy Squat',
        description: 'Legacy description',
        instructions: 'Legacy instructions',
        ownerId: OWNER,
        createdBy: OWNER,
        createdAt: new Date(),
        updatedAt: new Date(),
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      });
    });
  }

  it('allows signed-in reads during the Stage 4 compatibility window', async () => {
    await seedVersionedExercise();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    const strangerDb = testEnv.authenticatedContext(STRANGER).firestore();
    await assertSucceeds(ownerDb.collection('exerciseTemplates').doc('e1').get());
    await assertSucceeds(
      strangerDb.collection('exerciseTemplates').doc('e1').get()
    );
    await assertSucceeds(
      strangerDb.collection('exerciseTemplates').doc('e1')
        .collection('exerciseVersions').doc('1').get()
    );
  });

  it('allows atomically creating an owned header and version 1', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('exerciseTemplates').doc('e2');
    const batch = db.batch();
    batch.set(header, {
      ownerId: OWNER,
      currentVersion: 1,
      createdBy: OWNER,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      deletedAt: null,
      deletedBy: null,
    });
    batch.set(header.collection('exerciseVersions').doc('1'), {
      versionNumber: 1,
      name: 'Bench',
      description: 'Flat bench',
      instructions: 'Press the bar',
      videoUrl: null,
      mediaUrls: [],
      exerciseType: 'strength',
      measurementConfiguration: {
        primary: 'weight',
        secondary: ['repetitions'],
      },
      gradingConfiguration: null,
      publishedAt: serverTimestamp(),
      publishedBy: OWNER,
    });
    await assertSucceeds(batch.commit());
  });

  it('allows bounded canonical YouTube metadata and denies malformed metadata',
      async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const validHeader = db.collection('exerciseTemplates').doc('youtube');
    const valid = db.batch();
    valid.set(validHeader, {
      ownerId: OWNER,
      currentVersion: 1,
      createdBy: OWNER,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      deletedAt: null,
      deletedBy: null,
    });
    valid.set(validHeader.collection('exerciseVersions').doc('1'), {
      versionNumber: 1,
      name: 'Squat',
      description: 'Public video',
      instructions: 'Brace and squat',
      videoUrl: 'https://www.youtube.com/watch?v=videoId0001',
      youtubeMetadata: {
        videoId: 'videoId0001',
        title: 'Squat tutorial',
        thumbnailUrl: 'https://i.ytimg.com/vi/videoId0001/hqdefault.jpg',
        channelId: 'UCaaaaaaaaaaaaaaaaaaaaaa',
        channelTitle: 'Public Trainer',
        canonicalUrl: 'https://www.youtube.com/watch?v=videoId0001',
      },
      mediaUrls: [],
      exerciseType: 'strength',
      measurementConfiguration: {
        primary: 'weight',
        secondary: ['repetitions'],
      },
      gradingConfiguration: null,
      publishedAt: serverTimestamp(),
      publishedBy: OWNER,
    });
    await assertSucceeds(valid.commit());
    const immutableVersion = validHeader
      .collection('exerciseVersions').doc('1');
    await assertFails(immutableVersion.update({
      'youtubeMetadata.title': 'Mutated historical title',
    }));
    await assertFails(immutableVersion.delete());

    const invalidHeader = db.collection('exerciseTemplates').doc('bad-youtube');
    const invalid = db.batch();
    invalid.set(invalidHeader, {
      ownerId: OWNER,
      currentVersion: 1,
      createdBy: OWNER,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      deletedAt: null,
      deletedBy: null,
    });
    invalid.set(invalidHeader.collection('exerciseVersions').doc('1'), {
      versionNumber: 1,
      name: 'Squat',
      description: 'Bad video',
      instructions: 'Brace and squat',
      videoUrl: 'https://example.com/proxy',
      youtubeMetadata: {
        videoId: 'videoId0001',
        title: 'Squat tutorial',
        thumbnailUrl: '',
        channelId: 'UCaaaaaaaaaaaaaaaaaaaaaa',
        channelTitle: 'Public Trainer',
        canonicalUrl: 'https://www.youtube.com/watch?v=videoId0001',
      },
      mediaUrls: [],
      exerciseType: 'strength',
      measurementConfiguration: {
        primary: 'weight',
        secondary: [],
      },
      gradingConfiguration: null,
      publishedAt: serverTimestamp(),
      publishedBy: OWNER,
    });
    await assertFails(invalid.commit());
  });

  it('regression: owning trainer atomically saves canonical app exercise payload',
      async () => {
    await seedVersionedExercise();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('exerciseTemplates').doc('e1');
    const batch = db.batch();
    batch.set(
      header.collection('exerciseVersions').doc('2'),
      canonicalAppExerciseVersion(2)
    );
    batch.update(header, {
      ownerId: OWNER,
      currentVersion: 2,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    });

    await assertSucceeds(batch.commit());
    const [savedHeader, originalVersion, editedVersion] = await Promise.all([
      header.get(),
      header.collection('exerciseVersions').doc('1').get(),
      header.collection('exerciseVersions').doc('2').get(),
    ]);
    expect(savedHeader.data()?.currentVersion).toBe(2);
    expect(originalVersion.data()?.name).toBe('Squat');
    expect(editedVersion.data()?.youtubeMetadata)
      .toEqual(canonicalAppYoutubeMetadata());
  });

  it('denies malformed, extra-field, and non-atomic version publishes',
      async () => {
    await seedVersionedExercise();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('exerciseTemplates').doc('e1');

    const malformed = db.batch();
    malformed.set(
      header.collection('exerciseVersions').doc('2'),
      canonicalAppExerciseVersion(2, {
        youtubeMetadata: {
          ...canonicalAppYoutubeMetadata(),
          thumbnailWidth: -1,
        },
      })
    );
    malformed.update(header, {
      currentVersion: 2,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    });
    await assertFails(malformed.commit());

    for (const youtubeMetadata of [
      {
        ...canonicalAppYoutubeMetadata(),
        thumbnailHeight: null,
      },
      {
        ...canonicalAppYoutubeMetadata(),
        thumbnailWidth: 4097,
      },
    ]) {
      const invalidDimensions = db.batch();
      invalidDimensions.set(
        header.collection('exerciseVersions').doc('2'),
        canonicalAppExerciseVersion(2, { youtubeMetadata })
      );
      invalidDimensions.update(header, {
        currentVersion: 2,
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
      });
      await assertFails(invalidDimensions.commit());
    }

    const extraField = db.batch();
    extraField.set(
      header.collection('exerciseVersions').doc('2'),
      canonicalAppExerciseVersion(2, { unexpected: true })
    );
    extraField.update(header, {
      currentVersion: 2,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    });
    await assertFails(extraField.commit());

    await assertFails(header.update({
      currentVersion: 2,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
    await assertFails(
      header.collection('exerciseVersions').doc('2')
        .set(canonicalAppExerciseVersion(2))
    );

    const stale = db.batch();
    stale.set(
      header.collection('exerciseVersions').doc('3'),
      canonicalAppExerciseVersion(3)
    );
    stale.update(header, {
      currentVersion: 3,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    });
    await assertFails(stale.commit());
  });

  it('denies the valid edit transaction to non-owners and unauthenticated users',
      async () => {
    await seedVersionedExercise();
    const contexts = [
      [testEnv.authenticatedContext(STRANGER).firestore(), STRANGER],
      [testEnv.authenticatedContext(ATHLETE).firestore(), ATHLETE],
      [testEnv.unauthenticatedContext().firestore(), OWNER],
    ];

    for (const [db, actor] of contexts) {
      const header = db.collection('exerciseTemplates').doc('e1');
      const batch = db.batch();
      batch.set(
        header.collection('exerciseVersions').doc('2'),
        canonicalAppExerciseVersion(2, { publishedBy: actor })
      );
      batch.update(header, {
        ownerId: actor,
        currentVersion: 2,
        updatedAt: serverTimestamp(),
        updatedBy: actor,
      });
      await assertFails(batch.commit());
    }
  });

  it('denies creating without version 1 or with someone else as owner', async () => {
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('exerciseTemplates').doc('e3').set({
        ownerId: OWNER,
        currentVersion: 1,
        createdBy: STRANGER,
      })
    );
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      ownerDb.collection('exerciseTemplates').doc('missing-version').set({
        ownerId: OWNER,
        currentVersion: 1,
        tags: [],
        folderId: null,
        provenance: null,
        createdBy: OWNER,
        updatedBy: OWNER,
      })
    );
  });

  it('denies header and version mutations by a non-owner', async () => {
    await seedVersionedExercise();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('exerciseTemplates').doc('e1').update({
        updatedBy: STRANGER,
        deletedAt: serverTimestamp(),
      })
    );
    await assertFails(
      db.collection('exerciseTemplates').doc('e1')
        .collection('exerciseVersions').doc('2').set({
          versionNumber: 2,
          name: 'Hacked',
          publishedBy: STRANGER,
        })
    );
  });

  it('allows owner organization updates with an owned typed folder', async () => {
    await seedVersionedExercise();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programFolders').doc('exercise-folder').set({
        ownerId: OWNER, itemType: 'exercise', name: 'Strength',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('exerciseTemplates').doc('e1').update({
        tags: ['Strength'],
        folderId: 'exercise-folder',
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
      })
    );
  });

  it('denies foreign, wrong-type, and provenance-changing exercise updates', async () => {
    await seedVersionedExercise();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('programFolders').doc('foreign').set({
        ownerId: STRANGER, itemType: 'exercise', name: 'Foreign',
      });
      await db.collection('programFolders').doc('wrong-type').set({
        ownerId: OWNER, itemType: 'workout', name: 'Workout',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    for (const folderId of ['foreign', 'wrong-type']) {
      await assertFails(
        db.collection('exerciseTemplates').doc('e1').update({
          folderId,
          updatedAt: serverTimestamp(),
          updatedBy: OWNER,
        })
      );
    }
    await assertFails(
      db.collection('exerciseTemplates').doc('e1').update({
        provenance: {
          sourceTemplateId: 'source',
          sourceOwnerId: OWNER,
          sourceVersion: 1,
          copiedAt: serverTimestamp(),
          copiedBy: OWNER,
        },
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
      })
    );
  });

  it('allows owner soft-delete but preserves logical ownership', async () => {
    await seedVersionedExercise();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('exerciseTemplates').doc('e1');
    await assertSucceeds(ref.update({
      deletedAt: serverTimestamp(),
      deletedBy: OWNER,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
    await assertFails(ref.update({ ownerId: STRANGER }));
    await assertFails(ref.delete());
  });

  it('allows owner to atomically backfill legacy content as version 1', async () => {
    await seedLegacyExercise();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('exerciseTemplates').doc('legacy');
    const batch = db.batch();
    batch.update(header, {
      currentVersion: 1,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      name: deleteField(),
      description: deleteField(),
      instructions: deleteField(),
    });
    batch.set(header.collection('exerciseVersions').doc('1'), {
      versionNumber: 1,
      name: 'Legacy Squat',
      description: 'Legacy description',
      instructions: 'Legacy instructions',
      videoUrl: null,
      mediaUrls: [],
      exerciseType: 'other',
      measurementConfiguration: {
        primary: 'repetitions',
        secondary: [],
      },
      gradingConfiguration: null,
      publishedAt: new Date(),
      publishedBy: OWNER,
    });
    await assertSucceeds(batch.commit());
  });

  it('denies changing legacy execution content without publishing versions', async () => {
    await seedLegacyExercise();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('exerciseTemplates').doc('legacy').update({
        name: 'Destructive rename',
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
      })
    );
  });

  it('denies backfill that rewrites the legacy version 1 payload', async () => {
    await seedLegacyExercise();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('exerciseTemplates').doc('legacy');
    const batch = db.batch();
    batch.update(header, {
      currentVersion: 1,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      name: deleteField(),
      description: deleteField(),
      instructions: deleteField(),
    });
    batch.set(header.collection('exerciseVersions').doc('1'), {
      versionNumber: 1,
      name: 'Rewritten history',
      description: 'Legacy description',
      instructions: 'Legacy instructions',
      videoUrl: null,
      mediaUrls: [],
      exerciseType: 'other',
      measurementConfiguration: {
        primary: 'repetitions',
        secondary: [],
      },
      gradingConfiguration: null,
      publishedAt: new Date(),
      publishedBy: OWNER,
    });
    await assertFails(batch.commit());
  });

  it('prevents immutable exercise versions from update or delete', async () => {
    await seedVersionedExercise();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const version = db.collection('exerciseTemplates').doc('e1')
      .collection('exerciseVersions').doc('1');
    await assertFails(version.update({ name: 'Changed in place' }));
    await assertFails(version.delete());
  });
});

// ─── Workout Templates ───

describe('workoutTemplates', () => {
  it('allows signed-in reads during the Stage 4 compatibility window', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('w1').set({
        name: 'Full Body', ownerId: OWNER, createdBy: OWNER,
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(db.collection('workoutTemplates').doc('w1').get());
  });

  it('limits client-scoped workout reads and writes to an active relationship', async () => {
    await seedActiveRelationship();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    const ref = ownerDb.collection('workoutTemplates').doc('client-workout');
    await assertSucceeds(ref.set({
      name: 'Client workout',
      workoutType: 'fullBody',
      currentVersion: 0,
      ownerId: OWNER,
      tags: ['Specific'],
      folderId: null,
      clientAthleteId: ATHLETE,
      provenance: null,
      createdBy: OWNER,
      updatedBy: OWNER,
    }));
    await assertSucceeds(
      testEnv.authenticatedContext(ATHLETE).firestore()
        .collection('workoutTemplates').doc('client-workout').get()
    );
    await assertFails(
      testEnv.authenticatedContext(STRANGER).firestore()
        .collection('workoutTemplates').doc('client-workout').get()
    );

    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID).update({ status: 'ended', endedAt: new Date() });
    });
    await assertSucceeds(ref.update({
      clientAthleteId: null,
      updatedBy: OWNER,
    }));
    await assertFails(ref.update({
      clientAthleteId: ATHLETE,
      updatedBy: OWNER,
    }));
  });

  it('allows reading workout template versions by any signed-in user', async () => {
    await seedActiveRelationship();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('workoutTemplates').doc('w1').set({
        name: 'Full Body', ownerId: OWNER, createdBy: OWNER,
      });
      await db.collection('workoutTemplates').doc('w1')
        .collection('workoutTemplateVersions').doc('1').set({
          exercises: [], publishedAt: new Date(),
        });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutTemplates').doc('w1')
        .collection('workoutTemplateVersions').doc('1').get()
    );
  });

  it('allows the owner to atomically publish a pinned workout version', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('publish').set({
        name: 'Full Body',
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      await adminDb.collection('exerciseTemplates').doc('e1').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 1,
      });
      await adminDb.collection('exerciseTemplates').doc('e1')
        .collection('exerciseVersions').doc('1').set({
          versionNumber: 1,
        });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('publish');
    const batch = db.batch();
    batch.update(header, { currentVersion: 1, updatedBy: OWNER });
    batch.set(
      header.collection('workoutTemplateVersions').doc('1'),
      {
        versionNumber: 1,
        storageFormat: 'exercisePrescriptionSubcollection',
        prescriptionCount: 1,
      }
    );
    batch.set(
      header.collection('workoutTemplateVersions').doc('1')
        .collection('exercisePrescriptions').doc('0'),
      {
        exerciseId: 'e1',
        exerciseVersion: 1,
        sortOrder: 0,
        exerciseName: 'Squat',
        prescription: { mode: 'reps' },
      }
    );
    await assertSucceeds(batch.commit());
  });

  it('allows the owner to atomically publish typed blocks and stable slots', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('typed').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      for (const exerciseId of ['e1', 'e2']) {
        await adminDb.collection('exerciseTemplates').doc(exerciseId).set({
          ownerId: OWNER,
          createdBy: OWNER,
          currentVersion: 1,
        });
        await adminDb.collection('exerciseTemplates').doc(exerciseId)
          .collection('exerciseVersions').doc('1').set({ versionNumber: 1 });
      }
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('typed');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    const block = {
      blockId: 'circuit-1',
      type: 'circuit',
      sortOrder: 0,
      slotIds: ['slot-1', 'slot-2'],
      slotStartOrder: 0,
      slotCount: 2,
      rounds: 4,
      restBetweenRoundsSeconds: 60,
    };
    const slots = [{
      slotId: 'slot-1',
      blockId: 'circuit-1',
      blockSortOrder: 0,
      slotOrder: 0,
      exerciseId: 'e1',
      exerciseVersion: 1,
      sortOrder: 0,
      exerciseName: 'Squat',
      prescription: { mode: 'reps', sets: 5, reps: 5 },
    }, {
      slotId: 'slot-2',
      blockId: 'circuit-1',
      blockSortOrder: 0,
      slotOrder: 1,
      exerciseId: 'e2',
      exerciseVersion: 1,
      sortOrder: 1,
      exerciseName: 'Pull-up',
      prescription: { mode: 'amrap' },
    }];
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 1,
      slotCount: 2,
      blockIds: ['circuit-1'],
      slotIds: ['slot-1', 'slot-2'],
      blocks: [block],
      slots,
    });
    batch.set(version.collection('workoutBlocks').doc('circuit-1'), block);
    batch.set(version.collection('exerciseSlots').doc('slot-1'), slots[0]);
    batch.set(version.collection('exerciseSlots').doc('slot-2'), slots[1]);
    await assertSucceeds(batch.commit());
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertSucceeds(seal.commit());
  });

  it('allows the owner to atomically publish an AMRAP block', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('amrap-typed').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      await adminDb.collection('exerciseTemplates').doc('e1').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 1,
      });
      await adminDb.collection('exerciseTemplates').doc('e1')
        .collection('exerciseVersions').doc('1').set({ versionNumber: 1 });
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('amrap-typed');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    const block = {
      blockId: 'amrap-1',
      type: 'amrap',
      sortOrder: 0,
      slotIds: ['slot-1'],
      slotStartOrder: 0,
      slotCount: 1,
      timeCapSeconds: 600,
    };
    const slot = {
      slotId: 'slot-1',
      blockId: 'amrap-1',
      blockSortOrder: 0,
      slotOrder: 0,
      exerciseId: 'e1',
      exerciseVersion: 1,
      sortOrder: 0,
      exerciseName: 'Burpee',
      prescription: { mode: 'amrap' },
    };
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 1,
      slotCount: 1,
      blockIds: ['amrap-1'],
      slotIds: ['slot-1'],
      blocks: [block],
      slots: [slot],
    });
    batch.set(version.collection('workoutBlocks').doc('amrap-1'), block);
    batch.set(version.collection('exerciseSlots').doc('slot-1'), slot);
    await assertSucceeds(batch.commit());
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertSucceeds(seal.commit());
  });

  it('denies an AMRAP block missing timeCapSeconds', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('amrap-invalid').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      await adminDb.collection('exerciseTemplates').doc('e1').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 1,
      });
      await adminDb.collection('exerciseTemplates').doc('e1')
        .collection('exerciseVersions').doc('1').set({ versionNumber: 1 });
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('amrap-invalid');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    const block = {
      blockId: 'amrap-1',
      type: 'amrap',
      sortOrder: 0,
      slotIds: ['slot-1'],
      slotStartOrder: 0,
      slotCount: 1,
    };
    const slot = {
      slotId: 'slot-1',
      blockId: 'amrap-1',
      blockSortOrder: 0,
      slotOrder: 0,
      exerciseId: 'e1',
      exerciseVersion: 1,
      sortOrder: 0,
      exerciseName: 'Burpee',
      prescription: { mode: 'amrap' },
    };
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 1,
      slotCount: 1,
      blockIds: ['amrap-1'],
      slotIds: ['slot-1'],
      blocks: [block],
      slots: [slot],
    });
    batch.set(version.collection('workoutBlocks').doc('amrap-1'), block);
    batch.set(version.collection('exerciseSlots').doc('slot-1'), slot);
    await assertFails(batch.commit());
  });

  it('allows the owner to read a not-yet-existing draft version before first publish', async () => {
    // Regression test: WorkoutTemplateRepository.publishVersion() reads
    // workoutTemplateVersions/{nextVersion} with a plain .get() to check
    // whether a draft already exists, BEFORE that document has ever been
    // created. The read rule used to dereference resource.data
    // unconditionally, which throws a null-value evaluation error (and
    // therefore "Missing or insufficient permissions") for any document
    // that doesn't exist yet -- i.e. every very first publish of a brand
    // new workout. The rule must tolerate resource == null.
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('never-published').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const version = db.collection('workoutTemplates').doc('never-published')
      .collection('workoutTemplateVersions').doc('1');
    const snapshot = await assertSucceeds(version.get());
    expect(snapshot.exists).toBe(false);
  });

  it('denies a non-owner from reading a not-yet-existing draft version', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('never-published-2').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
        clientAthleteId: ATHLETE,
      });
    });

    const db = testEnv.authenticatedContext(STRANGER).firestore();
    const version = db.collection('workoutTemplates').doc('never-published-2')
      .collection('workoutTemplateVersions').doc('1');
    await assertFails(version.get());
  });

  it('allows nine typed slots with distinct blocks and exercises', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('typed-nine').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      for (let index = 0; index < 9; index++) {
        const exercise = adminDb.collection('exerciseTemplates')
          .doc(`typed-exercise-${index}`);
        await exercise.set({
          ownerId: OWNER,
          createdBy: OWNER,
          currentVersion: 1,
        });
        await exercise.collection('exerciseVersions').doc('1').set({
          versionNumber: 1,
        });
      }
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('typed-nine');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    const blocks = Array.from({ length: 9 }, (_, index) => ({
      blockId: `block-${index}`,
      type: 'standardExercise',
      sortOrder: index,
      slotIds: [`slot-${index}`],
      slotStartOrder: index,
      slotCount: 1,
    }));
    const slots = Array.from({ length: 9 }, (_, index) => ({
      slotId: `slot-${index}`,
      blockId: `block-${index}`,
      blockSortOrder: index,
      slotOrder: index,
      exerciseId: `typed-exercise-${index}`,
      exerciseVersion: 1,
      sortOrder: 0,
      prescription: { mode: 'reps' },
    }));
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 9,
      slotCount: 9,
      blockIds: blocks.map((block) => block.blockId),
      slotIds: slots.map((slot) => slot.slotId),
      blocks,
      slots,
    });
    for (let index = 0; index < 9; index++) {
      batch.set(
        version.collection('workoutBlocks').doc(`block-${index}`),
        blocks[index]
      );
      batch.set(
        version.collection('exerciseSlots').doc(`slot-${index}`),
        slots[index]
      );
    }
    await assertSucceeds(batch.commit());
    const seal = db.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertSucceeds(seal.commit());
  });

  it('denies a valid typed block with a foreign exercise slot', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('invalid-typed').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      await adminDb.collection('exerciseTemplates').doc('foreign-typed').set({
        ownerId: STRANGER,
        createdBy: STRANGER,
        currentVersion: 1,
      });
      await adminDb.collection('exerciseTemplates').doc('foreign-typed')
        .collection('exerciseVersions').doc('1').set({ versionNumber: 1 });
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('invalid-typed');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    const block = {
      blockId: 'interval',
      type: 'timedInterval',
      sortOrder: 0,
      slotIds: ['slot-foreign'],
      slotStartOrder: 0,
      slotCount: 1,
      rounds: 5,
      workSeconds: 30,
      restSeconds: 30,
    };
    const slot = {
      slotId: 'slot-foreign',
      blockId: 'interval',
      blockSortOrder: 0,
      slotOrder: 0,
      exerciseId: 'foreign-typed',
      exerciseVersion: 1,
      sortOrder: 0,
      prescription: { mode: 'time' },
    };
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 1,
      slotCount: 1,
      blockIds: ['interval'],
      slotIds: ['slot-foreign'],
      blocks: [block],
      slots: [slot],
    });
    batch.set(version.collection('workoutBlocks').doc('interval'), block);
    batch.set(version.collection('exerciseSlots').doc('slot-foreign'), slot);
    await assertFails(batch.commit());
  });

  it('denies a typed manifest with a nonexistent exercise pin', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('missing-pin')
        .set({ ownerId: OWNER, createdBy: OWNER, currentVersion: 0 });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('missing-pin');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const block = {
      blockId: 'standard',
      type: 'standardExercise',
      sortOrder: 0,
      slotIds: ['missing-slot'],
      slotStartOrder: 0,
      slotCount: 1,
    };
    const slot = {
      slotId: 'missing-slot',
      blockId: 'standard',
      blockSortOrder: 0,
      slotOrder: 0,
      exerciseId: 'does-not-exist',
      exerciseVersion: 1,
      sortOrder: 0,
      prescription: { mode: 'reps' },
    };
    const batch = db.batch();
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 1,
      slotCount: 1,
      blockIds: ['standard'],
      slotIds: ['missing-slot'],
      blocks: [block],
      slots: [slot],
    });
    batch.set(version.collection('workoutBlocks').doc('standard'), block);
    batch.set(version.collection('exerciseSlots').doc('missing-slot'), slot);
    await assertFails(batch.commit());
  });

  it('denies duplicate stable IDs in a typed workout manifest', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('duplicates')
        .set({ ownerId: OWNER, createdBy: OWNER, currentVersion: 0 });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('duplicates');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 2,
      slotCount: 2,
      blockIds: ['duplicate-block', 'duplicate-block'],
      slotIds: ['duplicate-slot', 'duplicate-slot'],
      blocks: [{}, {}],
      slots: [{}, {}],
    });
    await assertFails(batch.commit());
  });

  it('keeps incomplete typed drafts private and prevents sealing', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('incomplete')
        .set({ ownerId: OWNER, createdBy: OWNER, currentVersion: 0 });
    });
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    const header = ownerDb.collection('workoutTemplates').doc('incomplete');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const block = {
      blockId: 'standard',
      type: 'standardExercise',
      sortOrder: 0,
      slotIds: ['slot-1'],
      slotStartOrder: 0,
      slotCount: 1,
    };
    const slot = {
      slotId: 'slot-1',
      blockId: 'standard',
      blockSortOrder: 0,
      slotOrder: 0,
      exerciseId: 'e1',
      exerciseVersion: 1,
      sortOrder: 0,
      prescription: { mode: 'reps' },
    };
    const draft = ownerDb.batch();
    draft.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 1,
      slotCount: 1,
      blockIds: ['standard'],
      slotIds: ['slot-1'],
      blocks: [block],
      slots: [slot],
    });
    draft.set(version.collection('workoutBlocks').doc('standard'), block);
    await assertSucceeds(draft.commit());
    await assertSucceeds(version.get());
    const strangerVersion = testEnv.authenticatedContext(STRANGER)
      .firestore().collection('workoutTemplates').doc('incomplete')
      .collection('workoutTemplateVersions').doc('1');
    await assertFails(strangerVersion.get());
    await assertFails(
      strangerVersion.collection('workoutBlocks').doc('standard').get()
    );
    await assertFails(
      strangerVersion.collection('workoutBlocks').doc('standard').delete()
    );

    const seal = ownerDb.batch();
    seal.update(version, { publishState: 'published' });
    seal.update(header, { currentVersion: 1, updatedBy: OWNER });
    await assertFails(seal.commit());

    await assertFails(
      version.collection('workoutBlocks').doc('standard').delete()
    );
    await assertFails(version.delete());
    await assertSucceeds(version.update({ publishState: 'deleting' }));
    await assertSucceeds(
      version.collection('workoutBlocks').doc('standard').delete()
    );
    await assertSucceeds(version.update({ blocksCleared: true }));
    await assertSucceeds(version.update({ slotsCleared: true }));
    await assertSucceeds(version.delete());
  });

  it('denies overlapping block slot ranges in a typed draft', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('overlap')
        .set({ ownerId: OWNER, createdBy: OWNER, currentVersion: 0 });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const version = db.collection('workoutTemplates').doc('overlap')
      .collection('workoutTemplateVersions').doc('1');
    const firstBlock = {
      blockId: 'first',
      type: 'standardExercise',
      sortOrder: 0,
      slotIds: ['slot-1'],
      slotStartOrder: 0,
      slotCount: 1,
    };
    const secondBlock = {
      blockId: 'second',
      type: 'standardExercise',
      sortOrder: 1,
      slotIds: ['slot-1'],
      slotStartOrder: 0,
      slotCount: 1,
    };
    const slot = {
      slotId: 'slot-1',
      blockId: 'first',
      blockSortOrder: 0,
      slotOrder: 0,
      exerciseId: 'e1',
      exerciseVersion: 1,
      sortOrder: 0,
      prescription: { mode: 'reps' },
    };
    const batch = db.batch();
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'typedWorkoutBlocksV1',
      publishState: 'draft',
      ownerId: OWNER,
      blockCount: 2,
      slotCount: 1,
      blockIds: ['first', 'second'],
      slotIds: ['slot-1'],
      blocks: [firstBlock, secondBlock],
      slots: [slot],
    });
    batch.set(version.collection('workoutBlocks').doc('first'), firstBlock);
    batch.set(version.collection('workoutBlocks').doc('second'), secondBlock);
    batch.set(version.collection('exerciseSlots').doc('slot-1'), slot);
    await assertFails(batch.commit());
  });

  it('denies implicit version 1 for an explicit zero-version exercise', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('exerciseTemplates').doc('zero-version').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      await adminDb.collection('workoutTemplates').doc('zero-pin').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('zero-pin');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.update(header, { currentVersion: 1, updatedBy: OWNER });
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'exercisePrescriptionSubcollection',
      prescriptionCount: 1,
    });
    batch.set(version.collection('exercisePrescriptions').doc('0'), {
      exerciseId: 'zero-version',
      exerciseVersion: 1,
      sortOrder: 0,
      prescription: { mode: 'reps' },
    });
    await assertFails(batch.commit());
  });

  it('prevents typed workout blocks and slots from update or delete', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const version = ctx.firestore().collection('workoutTemplates')
        .doc('immutable-typed').collection('workoutTemplateVersions').doc('1');
      await version.collection('workoutBlocks').doc('block-1').set({
        blockId: 'block-1', type: 'standardExercise', sortOrder: 0,
      });
      await version.collection('exerciseSlots').doc('slot-1').set({
        slotId: 'slot-1', blockId: 'block-1', exerciseId: 'e1',
        exerciseVersion: 1, sortOrder: 0, prescription: { mode: 'reps' },
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const version = db.collection('workoutTemplates').doc('immutable-typed')
      .collection('workoutTemplateVersions').doc('1');
    await assertFails(
      version.collection('workoutBlocks').doc('block-1').update({ rounds: 2 })
    );
    await assertFails(
      version.collection('exerciseSlots').doc('slot-1').delete()
    );
  });

  it('allows nine exercise pins on a foldered workout', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('programFolders').doc('workout-folder').set({
        ownerId: OWNER,
        itemType: 'workout',
        deletedAt: null,
      });
      await adminDb.collection('workoutTemplates').doc('foldered-nine').set({
        name: 'Nine',
        ownerId: OWNER,
        createdBy: OWNER,
        updatedBy: OWNER,
        currentVersion: 0,
        tags: [],
        folderId: 'workout-folder',
        provenance: null,
      });
      for (let index = 0; index < 9; index++) {
        const exerciseId = `limit-exercise-${index}`;
        const exercise = adminDb.collection('exerciseTemplates').doc(exerciseId);
        await exercise.set({
          ownerId: OWNER,
          createdBy: OWNER,
          currentVersion: 1,
        });
        await exercise.collection('exerciseVersions').doc('1').set({
          versionNumber: 1,
        });
      }
    });

    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('foldered-nine');
    const version = header.collection('workoutTemplateVersions').doc('1');
    const batch = db.batch();
    batch.update(header, { currentVersion: 1, updatedBy: OWNER });
    batch.set(version, {
      versionNumber: 1,
      storageFormat: 'exercisePrescriptionSubcollection',
      prescriptionCount: 9,
    });
    for (let index = 0; index < 9; index++) {
      batch.set(version.collection('exercisePrescriptions').doc(`${index}`), {
        exerciseId: `limit-exercise-${index}`,
        exerciseVersion: 1,
        sortOrder: index,
        exerciseName: `Exercise ${index}`,
        prescription: { mode: 'reps' },
      });
    }
    await assertSucceeds(batch.commit());
  });

  it('denies publishing a foreign exercise pin', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const adminDb = ctx.firestore();
      await adminDb.collection('workoutTemplates').doc('foreign-pin').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
      await adminDb.collection('exerciseTemplates').doc('foreign').set({
        ownerId: STRANGER,
        createdBy: STRANGER,
        currentVersion: 1,
      });
      await adminDb.collection('exerciseTemplates').doc('foreign')
        .collection('exerciseVersions').doc('1').set({ versionNumber: 1 });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('foreign-pin');
    const batch = db.batch();
    batch.update(header, { currentVersion: 1, updatedBy: OWNER });
    batch.set(header.collection('workoutTemplateVersions').doc('1'), {
      versionNumber: 1,
      storageFormat: 'exercisePrescriptionSubcollection',
      prescriptionCount: 1,
    });
    batch.set(
      header.collection('workoutTemplateVersions').doc('1')
        .collection('exercisePrescriptions').doc('0'),
      {
        exerciseId: 'foreign',
        exerciseVersion: 1,
        sortOrder: 0,
        exerciseName: 'Foreign',
        prescription: { mode: 'reps' },
      }
    );
    await assertFails(batch.commit());
  });

  it('denies workout versions above the rule-supported prescription limit', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('too-many').set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 0,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('workoutTemplates').doc('too-many');
    const batch = db.batch();
    batch.update(header, { currentVersion: 1, updatedBy: OWNER });
    batch.set(header.collection('workoutTemplateVersions').doc('1'), {
      versionNumber: 1,
      storageFormat: 'exercisePrescriptionSubcollection',
      prescriptionCount: 10,
    });
    await assertFails(batch.commit());
  });

  it('denies update by non-creator', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('w2').set({
        name: 'Upper', ownerId: OWNER, createdBy: OWNER,
      });
    });
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('workoutTemplates').doc('w2').update({ name: 'Hacked' })
    );
  });

  it('denies version write by non-creator', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('w3').set({
        name: 'Lower', ownerId: OWNER, createdBy: OWNER,
      });
    });
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('workoutTemplates').doc('w3')
        .collection('workoutTemplateVersions').doc('1')
        .set({ versionNumber: 1, exercises: [] })
    );
  });

  it('prevents published workout versions from update or delete', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('workoutTemplates').doc('immutable').set({
        name: 'Upper', ownerId: OWNER, createdBy: OWNER,
      });
      await db.collection('workoutTemplates').doc('immutable')
        .collection('workoutTemplateVersions').doc('1').set({
          versionNumber: 1,
          exercises: [{
            exerciseId: 'e1',
            exerciseVersion: 1,
            sortOrder: 0,
          }],
        });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const version = db.collection('workoutTemplates').doc('immutable')
      .collection('workoutTemplateVersions').doc('1');
    await assertFails(version.update({ exercises: [] }));
    await assertFails(version.delete());
  });

  it('allows the owner to update without changing ownership', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutTemplates').doc('w4').set({
        name: 'Upper', ownerId: OWNER, createdBy: OWNER,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('workoutTemplates').doc('w4');
    await assertSucceeds(
      ref.update({ name: 'Upper Strength', updatedBy: OWNER })
    );
    await assertFails(ref.update({ ownerId: STRANGER }));
  });

  it('allows workout metadata at create and rejects later provenance changes', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const source = ctx.firestore()
        .collection('workoutTemplates').doc('source');
      await source.set({
        ownerId: OWNER,
        createdBy: OWNER,
        currentVersion: 2,
      });
      await source.collection('workoutTemplateVersions').doc('2').set({
        versionNumber: 2,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('workoutTemplates').doc('copied-workout');
    await assertSucceeds(ref.set({
      name: 'Copy',
      workoutType: 'pull',
      currentVersion: 0,
      ownerId: OWNER,
      tags: ['Pull'],
      folderId: null,
      provenance: {
        sourceTemplateId: 'source',
        sourceOwnerId: OWNER,
        sourceVersion: 2,
        copiedAt: serverTimestamp(),
        copiedBy: OWNER,
      },
      createdBy: OWNER,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      deletedAt: null,
      deletedBy: null,
    }));
    await assertFails(ref.update({
      provenance: null,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
  });

  it('rejects forged copy provenance', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('workoutTemplates').doc('forged-copy').set({
        name: 'Forged',
        workoutType: 'pull',
        currentVersion: 0,
        ownerId: OWNER,
        tags: [],
        folderId: null,
        provenance: {
          sourceTemplateId: 'missing-source',
          sourceOwnerId: OWNER,
          sourceVersion: 1,
          copiedAt: serverTimestamp(),
          copiedBy: OWNER,
        },
        createdBy: OWNER,
        createdAt: serverTimestamp(),
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      })
    );
  });
});

// ─── Programs ───

describe('programs', () => {
  it('allows owner to read own program', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(db.collection('programs').doc(PROGRAM_ID).get());
  });

  it('allows enrolled athlete to read program', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(db.collection('programs').doc(PROGRAM_ID).get());
  });

  it('denies stranger from reading program', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(db.collection('programs').doc(PROGRAM_ID).get());
  });

  it('allows creating program with own ownerId', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('programs').doc('p-new').set({
        ownerId: OWNER,
        name: 'New',
        type: 'personal',
        tags: [],
        folderId: null,
        provenance: null,
        createdBy: OWNER,
        updatedBy: OWNER,
      })
    );
  });

  it('allows active client scope and denies ended or unrelated scope', async () => {
    await seedActiveRelationship();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    const active = ownerDb.collection('programs').doc('active-client-program');
    await assertSucceeds(active.set({
      ownerId: OWNER,
      name: 'Client plan',
      type: 'assignable',
      tags: ['Strength'],
      folderId: null,
      clientAthleteId: ATHLETE,
      provenance: null,
      createdBy: OWNER,
      updatedBy: OWNER,
    }));
    await assertSucceeds(
      testEnv.authenticatedContext(ATHLETE).firestore()
        .collection('programs').doc('active-client-program').get()
    );
    await assertFails(
      testEnv.authenticatedContext(STRANGER).firestore()
        .collection('programs').doc('active-client-program').get()
    );

    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID).update({ status: 'ended', endedAt: new Date() });
    });
    await assertFails(
      ownerDb.collection('programs').doc('ended-client-program').set({
        ownerId: OWNER,
        name: 'Ended',
        type: 'assignable',
        tags: [],
        folderId: null,
        clientAthleteId: ATHLETE,
        provenance: null,
        createdBy: OWNER,
        updatedBy: OWNER,
      })
    );
    await assertFails(
      ownerDb.collection('programs').doc('unrelated-client-program').set({
        ownerId: OWNER,
        name: 'Unrelated',
        type: 'assignable',
        tags: [],
        folderId: null,
        clientAthleteId: STRANGER,
        provenance: null,
        createdBy: OWNER,
        updatedBy: OWNER,
      })
    );
  });

  it('keeps Stage 4 program create and update shapes compatible', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('programs').doc('legacy-program-write');
    await assertSucceeds(ref.set({
      ownerId: OWNER,
      name: 'Legacy',
      type: 'personal',
      status: 'draft',
      currentVersion: 0,
      folderId: null,
      createdBy: OWNER,
      createdAt: serverTimestamp(),
      updatedAt: serverTimestamp(),
      deletedAt: null,
      deletedBy: null,
    }));
    await assertSucceeds(ref.update({
      name: 'Legacy Updated',
      updatedAt: serverTimestamp(),
    }));
  });

  it('denies creating program with someone else as owner', async () => {
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('programs').doc('p-fake').set({
        ownerId: OWNER, name: 'Fake',
      })
    );
  });

  it('denies update by non-owner', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('programs').doc(PROGRAM_ID).update({ name: 'Hacked' })
    );
  });

  it('rejects foreign folders and provenance changes on programs', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('programs').doc('organized').set({
        ownerId: OWNER,
        name: 'Organized',
        type: 'personal',
        tags: [],
        folderId: null,
        provenance: null,
        createdBy: OWNER,
        updatedBy: OWNER,
      });
      await db.collection('programFolders').doc('foreign-program-folder').set({
        ownerId: STRANGER,
        itemType: 'program',
        name: 'Foreign',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('programs').doc('organized');
    await assertFails(ref.update({
      folderId: 'foreign-program-folder',
      updatedBy: OWNER,
    }));
    await assertFails(ref.update({
      provenance: {
        sourceTemplateId: 'source',
        sourceOwnerId: OWNER,
        sourceVersion: 1,
        copiedAt: serverTimestamp(),
        copiedBy: OWNER,
      },
      updatedBy: OWNER,
    }));
  });

  it('denies advancing a program header without its next version', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc('version-gap').set({
        ownerId: OWNER,
        createdBy: OWNER,
        updatedBy: OWNER,
        currentVersion: 0,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('programs').doc('version-gap').update({
        currentVersion: 2,
        updatedBy: OWNER,
      })
    );
  });

  it('allows enrolled athlete to read program versions', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc(PROGRAM_ID)
        .collection('programVersions').doc('1').set({ workouts: [] });
    });

    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('programs').doc(PROGRAM_ID)
        .collection('programVersions').doc('1').get()
    );
  });

  it('allows sequential program version creation and keeps it immutable', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc('versioned-program').set({
        ownerId: OWNER,
        createdBy: OWNER,
        updatedBy: OWNER,
        currentVersion: 0,
        tags: [],
        folderId: null,
        provenance: null,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('programs').doc('versioned-program');
    const version = header.collection('programVersions').doc('1');
    const batch = db.batch();
    batch.set(version, {
      versionNumber: 1,
      publishedAt: serverTimestamp(),
      entries: [],
      changeNote: null,
      propagationState: 'pending',
      propagationRequestedAt: serverTimestamp(),
      propagationAttempt: 0,
      propagationStartedAt: null,
      propagationCompletedAt: null,
      propagationFailedAt: null,
      propagationError: null,
    });
    batch.update(header, {
      currentVersion: 1,
      updatedBy: OWNER,
    });
    await assertSucceeds(batch.commit());
    await assertFails(version.update({ changeNote: 'rewritten' }));
    await assertFails(version.delete());
  });

  it('denies client-forged completed propagation state', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc('versioned-program').set({
        ownerId: OWNER,
        createdBy: OWNER,
        updatedBy: OWNER,
        currentVersion: 0,
        tags: [],
        folderId: null,
        provenance: null,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('programs').doc('versioned-program');
    const batch = db.batch();
    batch.set(header.collection('programVersions').doc('1'), {
      versionNumber: 1,
      publishedAt: serverTimestamp(),
      entries: [],
      changeNote: null,
      propagationState: 'complete',
      propagationRequestedAt: serverTimestamp(),
      propagationAttempt: 0,
      propagationStartedAt: null,
      propagationCompletedAt: serverTimestamp(),
      propagationFailedAt: null,
      propagationError: null,
    });
    batch.update(header, {
      currentVersion: 1,
      updatedBy: OWNER,
    });
    await assertFails(batch.commit());
  });

  it.each([false, true])('requires server time when publishing a recurring program: serverTimestamp=%s', async useServerTime => {
    await testEnv.withSecurityRulesDisabled(async ctx => {
      await ctx.firestore().collection('programs').doc('recurring-program').set({
        ownerId: OWNER, createdBy: OWNER, currentVersion: 0,
        type: 'assignable', status: 'draft', tags: [], folderId: null,
        provenance: null,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const header = db.collection('programs').doc('recurring-program');
    const version = header.collection('programVersions').doc('1');
    const write = db.runTransaction(async transaction => {
      await transaction.get(header);
      transaction.set(version, {
        versionNumber: 1, publishedAt: new Date(), changeNote: null,
        entries: [0, 7, 14, 21].map((dayOffset, i) => ({
          entryId: `entry-${i}`, workoutTemplateId: 'climbing-workout',
          workoutTemplateVersion: 1, dayOffset, sortOrder: i,
          workoutName: 'Sunday Climbing',
        })),
        propagationState: 'pending',
        propagationRequestedAt: useServerTime
          ? serverTimestamp() : new Date('2026-01-01T00:00:00Z'),
        propagationAttempt: 0, propagationStartedAt: null,
        propagationCompletedAt: null, propagationFailedAt: null,
        propagationError: null,
      });
      transaction.update(header, {
        currentVersion: 1, status: 'published', updatedBy: OWNER,
      });
    });
    if (useServerTime) {
      await assertSucceeds(write);
      const saved = await version.get();
      expect(saved.data().propagationRequestedAt).toBeTruthy();
      expect(saved.data().entries.map(e => e.dayOffset)).toEqual([0, 7, 14, 21]);
    } else {
      await assertFails(write);
      expect((await header.get()).data().currentVersion).toBe(0);
    }
  });

  it('denies stranger from reading program versions', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc(PROGRAM_ID)
        .collection('programVersions').doc('1').set({ workouts: [] });
    });
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('programs').doc(PROGRAM_ID)
        .collection('programVersions').doc('1').get()
    );
  });
});

// ─── Program Folders ───

describe('programFolders', () => {
  async function seedFolder() {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programFolders').doc(FOLDER_ID).set({
        ownerId: OWNER,
        name: 'Strength',
        createdBy: OWNER,
      });
    });
  }

  it('allows owner to create folder with own ownerId', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('programFolders').doc('f-new').set({
        ownerId: OWNER,
        itemType: 'program',
        name: 'New Folder',
        createdBy: OWNER,
        updatedBy: OWNER,
      })
    );
  });

  it('keeps untyped Stage 4 folder writes compatible', async () => {
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('programFolders').doc('legacy-folder-write');
    await assertSucceeds(ref.set({
      ownerId: OWNER,
      name: 'Legacy',
      createdBy: OWNER,
      createdAt: serverTimestamp(),
      updatedBy: OWNER,
      updatedAt: serverTimestamp(),
    }));
    await assertSucceeds(ref.update({
      name: 'Legacy Updated',
      updatedBy: OWNER,
      updatedAt: serverTimestamp(),
    }));
  });

  it('denies creating folder with someone else as owner', async () => {
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('programFolders').doc('f-fake').set({
        ownerId: OWNER, name: 'Fake',
      })
    );
  });

  it('allows owner to read own folder', async () => {
    await seedFolder();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(db.collection('programFolders').doc(FOLDER_ID).get());
  });

  it('denies stranger from reading folder', async () => {
    await seedFolder();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(db.collection('programFolders').doc(FOLDER_ID).get());
  });

  it('allows owner to rename own folder', async () => {
    await seedFolder();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('programFolders').doc(FOLDER_ID).update({
        itemType: 'program',
        name: 'Power',
        updatedBy: OWNER,
      })
    );
  });

  it('denies non-owner from updating folder', async () => {
    await seedFolder();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('programFolders').doc(FOLDER_ID).update({ name: 'Hacked' })
    );
  });

  it('allows owner to delete own folder', async () => {
    await seedFolder();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('programFolders').doc(FOLDER_ID).delete()
    );
  });

  it('requires typed folders to be tombstoned before hard deletion', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programFolders').doc('typed-folder').set({
        ownerId: OWNER,
        itemType: 'exercise',
        name: 'Exercises',
        createdBy: OWNER,
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('programFolders').doc('typed-folder');
    await assertFails(ref.delete());
    await assertSucceeds(ref.update({
      deletedAt: serverTimestamp(),
      deletedBy: OWNER,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
    await assertSucceeds(ref.delete());
  });

  it('denies non-owner from deleting folder', async () => {
    await seedFolder();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('programFolders').doc(FOLDER_ID).delete()
    );
  });

  it('denies assigning a tombstoned folder', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('programFolders').doc('deleted-folder').set({
        ownerId: OWNER,
        itemType: 'program',
        name: 'Deleted',
        deletedAt: new Date(),
        deletedBy: OWNER,
      });
      await db.collection('programs').doc('folder-target').set({
        ownerId: OWNER,
        createdBy: OWNER,
        updatedBy: OWNER,
        folderId: null,
        tags: [],
        provenance: null,
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('programs').doc('folder-target').update({
        folderId: 'deleted-folder',
        updatedBy: OWNER,
      })
    );
  });
});

// ─── Enrollments ───

describe('enrollments', () => {
  it('allows program owner to create enrollment', async () => {
    await seedActiveRelationship();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc(PROGRAM_ID).set({
        ownerId: OWNER, type: 'assignable',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('enrollments').doc(ENROLLMENT_ID).set({
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        addedBy: OWNER,
        status: 'active',
      })
    );
  });

  it('denies enrollment without an active relationship', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc(PROGRAM_ID).set({
        ownerId: OWNER, type: 'assignable',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('enrollments').doc(ENROLLMENT_ID).set({
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        addedBy: OWNER,
        status: 'active',
      })
    );
  });

  it('denies enrollment in a personal program', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc(PROGRAM_ID).set({
        ownerId: OWNER, type: 'personal',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('enrollments').doc(`${PROGRAM_ID}_${OWNER}`).set({
        programId: PROGRAM_ID,
        athleteId: OWNER,
        addedBy: OWNER,
        status: 'active',
      })
    );
  });

  it('denies athlete from creating enrollment', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc(PROGRAM_ID).set({
        ownerId: OWNER, type: 'assignable',
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('enrollments').doc(ENROLLMENT_ID).set({
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        addedBy: ATHLETE,
        status: 'active',
      })
    );
  });

  it('allows athlete to read own enrollment', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('enrollments').doc(ENROLLMENT_ID).get()
    );
  });

  it('allows owner to read enrollment', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('enrollments').doc(ENROLLMENT_ID).get()
    );
  });

  it('allows get of a non-existent enrollment (isEnrolled check)', async () => {
    // No seed: the enrollment doc does not exist. A get() must return
    // "not found" rather than permission-denied so that searching for a
    // not-yet-enrolled athlete works.
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('enrollments').doc(`${PROGRAM_ID}_${STRANGER}`).get()
    );
  });

  it('denies stranger from reading enrollment', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('enrollments').doc(ENROLLMENT_ID).get()
    );
  });

  it('allows owner to query enrollments by programId', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('enrollments')
        .where('programId', '==', PROGRAM_ID)
        .where('addedBy', '==', OWNER)
        .where('status', '==', 'active')
        .get()
    );
  });

  it('allows athlete to query own enrollments', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('enrollments')
        .where('athleteId', '==', ATHLETE)
        .where('status', '==', 'active')
        .get()
    );
  });

  it('denies athlete from querying all enrollments for a program', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('enrollments')
        .where('programId', '==', PROGRAM_ID)
        .where('status', '==', 'active')
        .get()
    );
  });

  it('allows owner to update enrollment (remove athlete)', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('enrollments').doc(ENROLLMENT_ID).update({
        status: 'removed',
      })
    );
  });

  it('denies athlete from updating enrollment', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('enrollments').doc(ENROLLMENT_ID).update({
        status: 'removed',
      })
    );
  });

  it('denies changing enrollment ownership fields', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const ref = db.collection('enrollments').doc(ENROLLMENT_ID);
    await assertFails(ref.update({ athleteId: STRANGER }));
    await assertFails(ref.update({ programId: 'another-program' }));
    await assertFails(ref.update({ addedBy: STRANGER }));
  });

  it('denies reactivating an enrollment after the relationship ends', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('enrollments').doc(ENROLLMENT_ID).update({
        status: 'removed',
      });
      await db.collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID).update({ status: 'ended' });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('enrollments').doc(ENROLLMENT_ID).update({
        status: 'active',
      })
    );
  });

  it('removed athlete cannot read program', async () => {
    await seedProgramWithEnrollment();
    // Remove the enrollment
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('enrollments').doc(ENROLLMENT_ID).update({
        status: 'removed',
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(db.collection('programs').doc(PROGRAM_ID).get());
  });
});

// ─── Athlete Program Instances ───

describe('athleteProgramInstances', () => {
  const INSTANCE_ID = 'athlete-program-1';

  function instanceData(mode = 'subscribed') {
    return {
      athleteOwnerId: ATHLETE,
      assigningTrainerId: OWNER,
      sourceProgramId: PROGRAM_ID,
      sourceProgramVersion: 1,
      relationshipMode: mode,
      startDate: '2027-01-01',
      expectedEndDate: '2027-02-01',
      workoutCount: 1,
      status: 'active',
      linkedAt: mode === 'subscribed' ? serverTimestamp() : null,
      unlinkedAt: null,
      unlinkReason: null,
      materializationKey: 'request-1',
      propagationState: 'complete',
      propagationTargetVersion: 1,
      propagationAttempt: 0,
      propagationStartedAt: null,
      propagationCompletedAt: serverTimestamp(),
      propagationFailedAt: null,
      propagationError: null,
      createdAt: serverTimestamp(),
      createdBy: OWNER,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      deletedAt: null,
      deletedBy: null,
    };
  }

  it('allows trainer to create subscribed or copied athlete instances', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('athleteProgramInstances').doc(INSTANCE_ID)
        .set(instanceData())
    );
    await assertSucceeds(
      db.collection('athleteProgramInstances').doc('athlete-program-copy')
        .set(instanceData('copied'))
    );
  });

  it('allows get of a non-existent athlete program instance ' +
      '(pre-assignment idempotency check)', async () => {
    // No seed: WorkoutInstanceRepository.assignProgram() calls
    // instanceRef.get() on a brand-new (not-yet-created) document ID before
    // writing anything, to check for a prior idempotent assignment. The
    // document never exists on a first-time assignment, so resource is
    // null here; the rule must not dereference resource.data in that case.
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('athleteProgramInstances').doc(INSTANCE_ID).get()
    );
  });

  it('denies a stranger from creating or reading an athlete instance', async () => {
    await seedProgramWithEnrollment();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    await ownerDb.collection('athleteProgramInstances').doc(INSTANCE_ID)
      .set(instanceData());
    const strangerDb = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      strangerDb.collection('athleteProgramInstances').doc('forged')
        .set({ ...instanceData(), createdBy: STRANGER, updatedBy: STRANGER })
    );
    await assertFails(
      strangerDb.collection('athleteProgramInstances').doc(INSTANCE_ID).get()
    );
  });

  it('allows only the athlete-scoped program instance list query', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const collection = ctx.firestore().collection('athleteProgramInstances');
      await collection.doc('modern-own').set(instanceData());
      await collection.doc('legacy-own').set({
        athleteOwnerId: ATHLETE,
        assigningTrainerId: OWNER,
        sourceProgramId: PROGRAM_ID,
        sourceProgramVersion: 1,
        relationshipMode: 'copied',
        startDate: '2026-01-01',
        expectedEndDate: '2026-02-01',
        workoutCount: 1,
        status: 'completed',
        createdAt: new Date('2026-01-01T00:00:00Z'),
        createdBy: ATHLETE,
        updatedAt: new Date('2026-01-01T00:00:00Z'),
        updatedBy: ATHLETE,
      });
      await collection.doc('other-athlete').set({
        ...instanceData(),
        athleteOwnerId: STRANGER,
        startDate: '2026-06-01',
      });
    });
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const ownPrograms = await assertSucceeds(
      athleteDb.collection('athleteProgramInstances')
        .where('athleteOwnerId', '==', ATHLETE)
        .orderBy('startDate', 'desc')
        .get()
    );
    expect(ownPrograms.docs.map((doc) => doc.id))
      .toEqual(['modern-own', 'legacy-own']);
    await assertFails(
      athleteDb.collection('athleteProgramInstances')
        .where('athleteOwnerId', '==', STRANGER)
        .orderBy('startDate', 'desc')
        .get()
    );
  });

  it('allows athlete-confirmed subscription conversion but not identity edits', async () => {
    await seedProgramWithEnrollment();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    await ownerDb.collection('athleteProgramInstances').doc(INSTANCE_ID)
      .set(instanceData());
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      athleteDb.collection('athleteProgramInstances').doc(INSTANCE_ID).update({
        relationshipMode: 'copied',
        unlinkedAt: serverTimestamp(),
        unlinkReason: 'structuralCustomization',
        updatedAt: serverTimestamp(),
        updatedBy: ATHLETE,
      })
    );
    await assertFails(
      athleteDb.collection('athleteProgramInstances').doc(INSTANCE_ID).update({
        sourceProgramVersion: 99,
        updatedAt: serverTimestamp(),
        updatedBy: ATHLETE,
      })
    );
    await assertFails(
      athleteDb.collection('athleteProgramInstances').doc(INSTANCE_ID).update({
        propagationState: 'complete',
        propagationTargetVersion: 99,
        updatedAt: serverTimestamp(),
        updatedBy: ATHLETE,
      })
    );
  });

  it('allows only one-way athlete program lifecycle transitions', async () => {
    await seedProgramWithEnrollment();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    await ownerDb.collection('athleteProgramInstances').doc(INSTANCE_ID)
      .set(instanceData());
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance =
      athleteDb.collection('athleteProgramInstances').doc(INSTANCE_ID);
    await assertSucceeds(instance.update({
      status: 'completed',
      updatedAt: serverTimestamp(),
      updatedBy: ATHLETE,
    }));
    await assertFails(instance.update({
      status: 'active',
      updatedAt: serverTimestamp(),
      updatedBy: ATHLETE,
    }));
  });

  it('allows recoverable relationship ending to unlink children and parent', async () => {
    await seedProgramWithEnrollment();
    await seedActiveRelationship();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const instance = db.collection('athleteProgramInstances').doc(INSTANCE_ID);
    await instance.set(instanceData());
    const workout = db.collection('workoutInstances').doc('unlink-workout');
    await workout.set({
      programId: PROGRAM_ID,
      programOwnerId: OWNER,
      programVersion: 1,
      athleteProgramInstanceId: INSTANCE_ID,
      programAssignmentId: INSTANCE_ID,
      relationshipMode: 'subscribed',
      athleteId: ATHLETE,
      assignedBy: OWNER,
      status: 'scheduled',
      scheduledDate: '2099-01-01',
      scheduledAt: new Date('2099-01-01T00:00:00Z'),
    });
    await db.collection('trainerClientRelationships').doc(RELATIONSHIP_ID).update({
      status: 'ending',
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    });
    await assertSucceeds(
      db.collection('workoutInstances')
        .where('athleteProgramInstanceId', '==', INSTANCE_ID)
        .where('athleteId', '==', ATHLETE)
        .where('programOwnerId', '==', OWNER)
        .get()
    );
    await assertSucceeds(workout.update({
      relationshipMode: 'copied',
      updatedAt: serverTimestamp(),
    }));
    await assertSucceeds(instance.update({
      relationshipMode: 'copied',
      unlinkedAt: serverTimestamp(),
      unlinkReason: 'relationshipEnded',
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
    }));
    await assertSucceeds(
      db.collection('trainerClientRelationships').doc(RELATIONSHIP_ID).update({
        status: 'ended',
        endedAt: serverTimestamp(),
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
      })
    );
  });

  it('allows athlete to backfill a copied legacy assignment without owner field',
      async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      await db.collection('enrollments').doc(ENROLLMENT_ID)
        .update({ status: 'removed' });
      await db.collection('workoutInstances').doc('legacy-workout').set({
        programId: PROGRAM_ID,
        programVersion: 1,
        programAssignmentId: 'legacy-assignment',
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'completed',
        scheduledDate: '2025-01-01',
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const batch = db.batch();
    batch.set(
      db.collection('athleteProgramInstances').doc('legacy-assignment'),
      {
        athleteOwnerId: ATHLETE,
        assigningTrainerId: OWNER,
        sourceProgramId: PROGRAM_ID,
        sourceProgramVersion: 1,
        relationshipMode: 'copied',
        startDate: '2025-01-01',
        expectedEndDate: '2025-01-01',
        workoutCount: 1,
        status: 'completed',
        linkedAt: null,
        unlinkedAt: null,
        unlinkReason: null,
        materializationKey: null,
        propagationState: 'complete',
        propagationTargetVersion: 1,
        propagationAttempt: 0,
        propagationStartedAt: null,
        propagationCompletedAt: serverTimestamp(),
        propagationFailedAt: null,
        propagationError: null,
        createdAt: serverTimestamp(),
        createdBy: ATHLETE,
        updatedAt: serverTimestamp(),
        updatedBy: ATHLETE,
        deletedAt: null,
        deletedBy: null,
      }
    );
    batch.update(db.collection('workoutInstances').doc('legacy-workout'), {
      athleteProgramInstanceId: 'legacy-assignment',
      relationshipMode: 'copied',
    });
    await assertSucceeds(batch.commit());
  });
});

// ─── Workout Instances ───

describe('workoutInstances', () => {
  const INSTANCE_ID = 'instance-1';

  it('bounds progress completions to the authenticated athlete and protects result children',
      async () => {
    const start = new Date('2026-11-01T00:00:00Z');
    const end = new Date('2026-12-01T00:00:00Z');
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const db = ctx.firestore();
      for (const athleteId of [ATHLETE, STRANGER]) {
        const instance = db.collection('workoutInstances').doc(`progress-${athleteId}`);
        await instance.set({
          athleteId, programId: PROGRAM_ID, programOwnerId: OWNER, assignedBy: OWNER,
          status: 'completed', completedAt: new Date('2026-11-07T12:00:00Z'),
          workoutTemplateId: 'w1', workoutTemplateVersion: 1,
          actualSlotIds: ['climb'], actualsStorageFormat: 'slotResultsSubcollection',
        });
        await instance.collection('slotResults').doc('climb').set({
          exerciseId: 'climb-exercise', mode: 'reps', sent: true, attempts: 2,
        });
      }
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    function progressQuery(athleteId) {
      return db.collection('workoutInstances')
        .where('athleteId', '==', athleteId)
        .where('status', '==', 'completed')
        .where('completedAt', '>=', start)
        .where('completedAt', '<', end)
        .orderBy('completedAt', 'desc').limit(100);
    }
    const own = await assertSucceeds(progressQuery(ATHLETE).get());
    expect(own.docs.map((doc) => doc.id)).toEqual([`progress-${ATHLETE}`]);
    await assertFails(progressQuery(STRANGER).get());
    await assertFails(db.collection('workoutInstances')
      .where('status', '==', 'completed').get());
    await assertSucceeds(db.collection('workoutInstances').doc(`progress-${ATHLETE}`)
      .collection('slotResults').doc('climb').get());
    await assertFails(db.collection('workoutInstances').doc(`progress-${STRANGER}`)
      .collection('slotResults').doc('climb').get());
  });

  async function seedInstance() {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID).set({
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'scheduled',
        scheduledDate: '2026-06-15',
        scheduledAt: new Date('2099-06-15T00:00:00Z'),
        workoutTemplateId: 'w1',
        workoutTemplateVersion: 1,
      });
    });
  }

  function validCompletionDraft(overrides = {}) {
    return {
      schemaVersion: 1,
      instanceId: INSTANCE_ID,
      athleteId: ATHLETE,
      rpe: 7,
      durationMinutes: 50,
      athleteNotes: 'Private in-progress notes',
      currentStep: 0,
      slotInputs: {},
      revision: 1,
      clientId: 'browser-tab-a',
      updatedAt: new Date(),
      serverUpdatedAt: serverTimestamp(),
      sourceRoute: `/athlete/workouts/${INSTANCE_ID}`,
      ...overrides,
    };
  }

  describe('completion drafts', () => {
    it('discards atomically, fences stale saves, and permits fresh progress', async () => {
      await seedInstance();
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
      const draft = instance.collection('completionDrafts').doc('current');
      await assertSucceeds(draft.set(validCompletionDraft()));
      await assertFails(instance.update({ draftEpoch: 1 }));
      for (const uid of [OWNER, STRANGER]) {
        const other = testEnv.authenticatedContext(uid).firestore();
        await assertFails(other.collection('workoutInstances').doc(INSTANCE_ID)
          .update({ draftEpoch: 1 }));
      }
      const discard = db.batch();
      discard.delete(draft);
      discard.update(instance, { draftEpoch: 1 });
      await assertSucceeds(discard.commit());
      expect((await instance.get()).data()!.status).toBe('scheduled');
      await assertFails(draft.set(validCompletionDraft({ revision: 99 })));
      await assertSucceeds(draft.set(validCompletionDraft({ draftEpoch: 1 })));
      await assertFails(draft.update({
        draftEpoch: 0, revision: 100, serverUpdatedAt: serverTimestamp(),
      }));
      await assertFails(instance.update({ draftEpoch: 0 }));
    });

    it('validates and retains the optional source workout version pin', async () => {
      await seedInstance();
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const draft = db.collection('workoutInstances').doc(INSTANCE_ID)
        .collection('completionDrafts').doc('current');
      for (const pin of [
        { workoutTemplateId: 'w1', workoutTemplateVersion: 2 },
        { workoutTemplateId: 'other', workoutTemplateVersion: 1 },
        { workoutTemplateId: 'w1' },
        { workoutTemplateVersion: 1 },
      ]) {
        await assertFails(draft.set(validCompletionDraft(pin)));
      }
      await assertSucceeds(draft.set(validCompletionDraft({
        workoutTemplateId: 'w1', workoutTemplateVersion: 1,
      })));
      await assertSucceeds(draft.update({
        revision: 2, serverUpdatedAt: serverTimestamp(),
      }));
      await assertFails(draft.set(validCompletionDraft({ revision: 3 })));
    });

    it('allows only the assigned athlete to create and read a valid draft',
        async () => {
      await seedInstance();
      const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
      const draft = athleteDb.collection('workoutInstances').doc(INSTANCE_ID)
        .collection('completionDrafts').doc('current');
      await assertSucceeds(draft.set(validCompletionDraft()));
      await assertSucceeds(draft.get());

      for (const userId of [OWNER, STRANGER]) {
        const db = testEnv.authenticatedContext(userId).firestore();
        const otherDraft = db.collection('workoutInstances').doc(INSTANCE_ID)
          .collection('completionDrafts').doc('current');
        await assertFails(otherDraft.get());
        await assertFails(otherDraft.set(validCompletionDraft({
          clientId: userId,
        })));
      }
    });

    it('requires monotonic revisions and immutable identity', async () => {
      await seedInstance();
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const draft = db.collection('workoutInstances').doc(INSTANCE_ID)
        .collection('completionDrafts').doc('current');
      await draft.set(validCompletionDraft({ revision: 2 }));
      await assertFails(draft.update({
        revision: 2,
        rpe: 8,
        serverUpdatedAt: serverTimestamp(),
      }));
      await assertFails(draft.update({
        revision: 3,
        athleteId: STRANGER,
        serverUpdatedAt: serverTimestamp(),
      }));
      await assertSucceeds(draft.update({
        revision: 3,
        rpe: 8,
        updatedAt: new Date(),
        serverUpdatedAt: serverTimestamp(),
      }));
    });

    it('rejects invalid fields, types, size, route, and document ID',
        async () => {
      await seedInstance();
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const drafts = db.collection('workoutInstances').doc(INSTANCE_ID)
        .collection('completionDrafts');
      await assertFails(drafts.doc('current').set(
        validCompletionDraft({ schemaVersion: 2 })
      ));
      await assertFails(drafts.doc('current').set(
        validCompletionDraft({ rpe: 11 })
      ));
      await assertFails(drafts.doc('current').set(
        validCompletionDraft({ athleteNotes: 'x'.repeat(4001) })
      ));
      await assertFails(drafts.doc('current').set(
        validCompletionDraft({ sourceRoute: '/forged' })
      ));
      await assertFails(drafts.doc('current').set(
        validCompletionDraft({ unexpected: true })
      ));
      await assertFails(drafts.doc('other').set(validCompletionDraft()));
    });

    it('rejects draft writes for completed instances', async () => {
      await seedInstance();
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
          .update({ status: 'completed' });
      });
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      await assertFails(
        db.collection('workoutInstances').doc(INSTANCE_ID)
          .collection('completionDrafts').doc('current')
          .set(validCompletionDraft())
      );
    });

    it('requires completion and draft cleanup in the same atomic write',
        async () => {
      await seedInstance();
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
      const draft = instance.collection('completionDrafts').doc('current');
      await draft.set(validCompletionDraft());

      await assertFails(instance.update({
        status: 'completed',
        rpe: 7,
        durationMinutes: 50,
      }));

      const batch = db.batch();
      batch.delete(draft);
      batch.update(instance, {
        status: 'completed',
        rpe: 7,
        durationMinutes: 50,
      });
      await assertSucceeds(batch.commit());
      expect((await draft.get()).exists).toBe(false);
    });

    it('allows completion when no draft was ever created', async () => {
      await seedInstance();
      const db = testEnv.authenticatedContext(ATHLETE).firestore();
      const instance = db.collection('workoutInstances').doc(INSTANCE_ID);

      await assertSucceeds(instance.update({
        status: 'completed',
        rpe: 5,
        durationMinutes: 45,
      }));
    });
  });

    // ─── Stage 5 Trainer Dashboard ───

    describe('Stage 5 trainer dashboard activity', () => {
      const WORKOUT_ID = 'completed-workout-1';
      const OTHER_ATHLETE = 'other-athlete-uid';
      const COMPLETED_AT = new Date('2026-09-18T18:00:00Z');

      async function seedCompletedActivity(relationshipStatus = 'active') {
        await testEnv.withSecurityRulesDisabled(async (ctx) => {
          const db = ctx.firestore();
          await db.collection('trainerClientRelationships')
            .doc(RELATIONSHIP_ID).set({
              trainerId: OWNER,
              athleteId: ATHLETE,
              status: relationshipStatus,
            });
          await db.collection('workoutInstances').doc(WORKOUT_ID).set({
            programId: PROGRAM_ID,
            programOwnerId: OWNER,
            athleteId: ATHLETE,
            assignedBy: OWNER,
            status: 'completed',
            completedAt: COMPLETED_AT,
            scheduledDate: '2026-09-18',
          });
          const thread = db.collection('workoutDiscussionThreads').doc(WORKOUT_ID);
          await thread.set({
            workoutInstanceId: WORKOUT_ID,
            athleteId: ATHLETE,
            trainerId: OWNER,
            completedAt: COMPLETED_AT,
            createdAt: COMPLETED_AT,
            createdBy: ATHLETE,
            lastActivityAt: COMPLETED_AT,
          });
          const message =
            thread.collection('threadMessages').doc('athlete-message');
          await message.set({
            authorId: ATHLETE,
            body: 'Workout complete.',
            createdAt: COMPLETED_AT,
          });
          await message.collection('reactions').doc(ATHLETE).set({
            actorId: ATHLETE,
            reactionId: 'strong',
            createdAt: COMPLETED_AT,
          });
        });
      }

      it('allows the active program trainer to read activity and add discussion',
          async () => {
        await seedCompletedActivity();
        const db = testEnv.authenticatedContext(OWNER).firestore();
        const workout = db.collection('workoutInstances').doc(WORKOUT_ID);
        const thread = db.collection('workoutDiscussionThreads').doc(WORKOUT_ID);

        await assertSucceeds(workout.get());
        await assertSucceeds(thread.get());
        await assertSucceeds(
          thread.collection('threadMessages').doc('athlete-message').get()
        );
        await assertSucceeds(
          thread.collection('threadMessages').doc('athlete-message')
            .collection('reactions').doc(ATHLETE).get()
        );
        await assertSucceeds(
          db.runTransaction(async (transaction) => {
            transaction.update(thread, {
              lastActivityAt: serverTimestamp(),
            });
            transaction.set(
              thread.collection('threadMessages').doc('trainer-message'),
              {
                authorId: OWNER,
                body: 'Strong session.',
                createdAt: serverTimestamp(),
              }
            );
          })
        );
        const ownReaction = thread.collection('threadMessages')
          .doc('athlete-message').collection('reactions').doc(OWNER);
        await assertSucceeds(
          db.runTransaction(async (transaction) => {
            transaction.update(thread, {
              lastActivityAt: serverTimestamp(),
            });
            transaction.set(ownReaction, {
              actorId: OWNER,
              reactionId: 'support',
              createdAt: serverTimestamp(),
            });
          })
        );
        await assertSucceeds(ownReaction.delete());
      });

      it('allows the athlete to participate in their completed workout thread',
          async () => {
        await seedCompletedActivity();
        const db = testEnv.authenticatedContext(ATHLETE).firestore();
        const thread = db.collection('workoutDiscussionThreads').doc(WORKOUT_ID);
        await assertSucceeds(thread.get());
        await assertSucceeds(
          db.runTransaction(async (transaction) => {
            transaction.update(thread, {
              lastActivityAt: serverTimestamp(),
            });
            transaction.set(
              thread.collection('threadMessages').doc('athlete-follow-up'),
              {
                authorId: ATHLETE,
                body: 'Thanks!',
                createdAt: serverTimestamp(),
              }
            );
          })
        );
        await assertSucceeds(
          thread.collection('threadMessages').doc('athlete-message')
            .collection('reactions').doc(ATHLETE).delete()
        );
      });

      it('denies unrelated trainers and athletes', async () => {
        await seedCompletedActivity();
        for (const userId of [STRANGER, OTHER_ATHLETE]) {
          const db = testEnv.authenticatedContext(userId).firestore();
          const thread = db.collection('workoutDiscussionThreads').doc(WORKOUT_ID);
          await assertFails(thread.get());
          await assertFails(
            thread.collection('threadMessages').doc(`${userId}-message`).set({
              authorId: userId,
              body: 'Not a participant.',
              createdAt: serverTimestamp(),
            })
          );
          await assertFails(
            thread.collection('threadMessages').doc('athlete-message')
              .collection('reactions').doc(userId).set({
              actorId: userId,
              reactionId: 'support',
              createdAt: serverTimestamp(),
            })
          );
        }
      });

      it('denies the trainer after the relationship ends', async () => {
        await seedCompletedActivity('ended');
        const db = testEnv.authenticatedContext(OWNER).firestore();
        const thread = db.collection('workoutDiscussionThreads').doc(WORKOUT_ID);
        await assertFails(
          db.collection('workoutInstances').doc(WORKOUT_ID).get()
        );
        await assertFails(thread.get());
        await assertFails(
          thread.collection('threadMessages').doc('ended-message').set({
            authorId: OWNER,
            body: 'No longer authorized.',
            createdAt: serverTimestamp(),
          })
        );
        await assertFails(
          thread.collection('threadMessages').doc('athlete-message')
            .collection('reactions').doc(OWNER).set({
            actorId: OWNER,
            reactionId: 'support',
            createdAt: serverTimestamp(),
          })
        );

        const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
        await assertSucceeds(
          athleteDb.collection('workoutDiscussionThreads').doc(WORKOUT_ID).get()
        );
      });

      it('keeps the completed workout and discussion messages immutable',
          async () => {
        await seedCompletedActivity();
        const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
        const trainerDb = testEnv.authenticatedContext(OWNER).firestore();
        await assertFails(
          athleteDb.collection('workoutInstances').doc(WORKOUT_ID)
            .update({ rpe: 10 })
        );
        await assertFails(
          trainerDb.collection('workoutInstances').doc(WORKOUT_ID)
            .update({ scheduledDate: '2026-09-20' })
        );
        await assertFails(
          trainerDb.collection('workoutDiscussionThreads').doc(WORKOUT_ID)
            .update({ createdBy: OWNER })
        );
        await assertFails(
          athleteDb.collection('workoutDiscussionThreads').doc(WORKOUT_ID)
            .collection('threadMessages').doc('athlete-message')
            .update({ body: 'Edited' })
        );
      });

      it('allows only authorized monotonic thread recency projection updates',
          async () => {
        await seedCompletedActivity();
        const trainerDb = testEnv.authenticatedContext(OWNER).firestore();
        const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
        const strangerDb = testEnv.authenticatedContext(STRANGER).firestore();
        const trainerThread =
          trainerDb.collection('workoutDiscussionThreads').doc(WORKOUT_ID);

        await assertSucceeds(
          trainerThread.update({ lastActivityAt: serverTimestamp() })
        );
        await assertSucceeds(
          athleteDb.collection('workoutDiscussionThreads').doc(WORKOUT_ID)
            .update({ lastActivityAt: serverTimestamp() })
        );
        await testEnv.withSecurityRulesDisabled(async (ctx) => {
          await ctx.firestore().collection('workoutDiscussionThreads')
            .doc(WORKOUT_ID).update({ lastActivityAt: deleteField() });
        });
        await assertSucceeds(
          trainerThread.update({ lastActivityAt: serverTimestamp() })
        );
        await assertFails(
          strangerDb.collection('workoutDiscussionThreads').doc(WORKOUT_ID)
            .update({ lastActivityAt: serverTimestamp() })
        );
        await assertFails(
          trainerThread.update({
            athleteId: STRANGER,
            lastActivityAt: serverTimestamp(),
          })
        );

        await testEnv.withSecurityRulesDisabled(async (ctx) => {
          await ctx.firestore().collection('workoutDiscussionThreads')
            .doc(WORKOUT_ID)
            .update({ lastActivityAt: new Date('2099-01-01T00:00:00Z') });
        });
        await assertFails(
          trainerThread.update({ lastActivityAt: serverTimestamp() })
        );
      });

      it('requires completion and deterministic own reaction IDs', async () => {
        await seedCompletedActivity();
        await testEnv.withSecurityRulesDisabled(async (ctx) => {
          await ctx.firestore().collection('workoutInstances').doc('scheduled')
            .set({
              programOwnerId: OWNER,
              athleteId: ATHLETE,
              assignedBy: OWNER,
              status: 'scheduled',
              completedAt: COMPLETED_AT,
            });
        });
        const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
        await assertFails(
          athleteDb.collection('workoutDiscussionThreads').doc('scheduled').set({
            workoutInstanceId: 'scheduled',
            athleteId: ATHLETE,
            trainerId: OWNER,
            completedAt: COMPLETED_AT,
            createdAt: serverTimestamp(),
            createdBy: ATHLETE,
            lastActivityAt: serverTimestamp(),
          })
        );
        const thread =
          athleteDb.collection('workoutDiscussionThreads').doc(WORKOUT_ID);
        await assertFails(
          thread.collection('threadMessages').doc('athlete-message')
            .collection('reactions').doc('not-the-actor').set({
            actorId: ATHLETE,
            reactionId: 'strong',
            createdAt: serverTimestamp(),
          })
        );
        await assertFails(
          thread.collection('threadMessages').doc('athlete-message')
            .collection('reactions').doc(ATHLETE)
            .update({ reactionId: 'support' })
        );
      });

      it('allows atomically creating an immutable thread and first message',
          async () => {
        await seedCompletedActivity();
        await testEnv.withSecurityRulesDisabled(async (ctx) => {
          const db = ctx.firestore();
          await db.collection('workoutInstances').doc('completed-without-thread')
            .set({
              programOwnerId: OWNER,
              athleteId: ATHLETE,
              assignedBy: OWNER,
              status: 'completed',
              completedAt: COMPLETED_AT,
            });
        });
        const db = testEnv.authenticatedContext(OWNER).firestore();
        const thread = db.collection('workoutDiscussionThreads')
          .doc('completed-without-thread');
        await assertFails(thread.set({
          workoutInstanceId: 'completed-without-thread',
          athleteId: ATHLETE,
          trainerId: OWNER,
          completedAt: COMPLETED_AT,
          createdAt: serverTimestamp(),
          createdBy: OWNER,
        }));
        const batch = db.batch();
        batch.set(thread, {
          workoutInstanceId: 'completed-without-thread',
          athleteId: ATHLETE,
          trainerId: OWNER,
          completedAt: COMPLETED_AT,
          createdAt: serverTimestamp(),
          createdBy: OWNER,
          lastActivityAt: serverTimestamp(),
        });
        batch.set(thread.collection('threadMessages').doc('first-message'), {
          authorId: OWNER,
          body: 'First comment.',
          createdAt: serverTimestamp(),
        });
        await assertSucceeds(batch.commit());
      });

      it('requires new activity to advance the thread projection atomically',
          async () => {
        await seedCompletedActivity();
        const db = testEnv.authenticatedContext(OWNER).firestore();
        const thread =
          db.collection('workoutDiscussionThreads').doc(WORKOUT_ID);
        await assertFails(
          thread.collection('threadMessages').doc('unprojected').set({
            authorId: OWNER,
            body: 'Missing recency projection.',
            createdAt: serverTimestamp(),
          })
        );
        await assertFails(
          thread.collection('threadMessages').doc('athlete-message')
            .collection('reactions').doc(OWNER).set({
              actorId: OWNER,
              reactionId: 'celebrate',
              createdAt: serverTimestamp(),
            })
        );
      });

      it('allows bounded current and completedAt legacy activity feed queries',
          async () => {
        await seedCompletedActivity();
        await testEnv.withSecurityRulesDisabled(async (ctx) => {
          await ctx.firestore().collection('workoutDiscussionThreads')
            .doc('legacy-thread').set({
              workoutInstanceId: 'legacy-workout',
              athleteId: ATHLETE,
              trainerId: OWNER,
              completedAt: new Date('2026-09-17T18:00:00Z'),
              createdAt: new Date('2026-09-17T18:00:00Z'),
              createdBy: ATHLETE,
            });
        });
        const db = testEnv.authenticatedContext(OWNER).firestore();
        const completions = await assertSucceeds(
          db.collection('workoutInstances')
            .where('programOwnerId', '==', OWNER)
            .where('athleteId', '==', ATHLETE)
            .where('status', '==', 'completed')
            .orderBy('completedAt', 'desc')
            .limit(50)
            .get()
        );
        expect(completions.docs.map((doc) => doc.id)).toEqual([WORKOUT_ID]);
        await assertFails(
          db.collection('workoutInstances')
            .where('programOwnerId', '==', OWNER)
            .where('status', '==', 'completed')
            .orderBy('completedAt', 'desc')
            .limit(50)
            .get()
        );

        const threads = db.collection('workoutDiscussionThreads');
        const feed = await assertSucceeds(
          threads
            .where('trainerId', '==', OWNER)
            .where('athleteId', '==', ATHLETE)
            .orderBy('lastActivityAt', 'desc')
            .limit(50)
            .get()
        );
        expect(feed.docs.map((doc) => doc.id)).toEqual([WORKOUT_ID]);
        const legacyFallback = await assertSucceeds(
          threads
            .where('trainerId', '==', OWNER)
            .where('athleteId', '==', ATHLETE)
            .orderBy('completedAt', 'desc')
            .limit(50)
            .get()
        );
        expect(legacyFallback.docs.map((doc) => doc.id))
          .toEqual([WORKOUT_ID, 'legacy-thread']);
        await assertFails(
          threads
            .where('trainerId', '==', OWNER)
            .where('athleteId', '==', ATHLETE)
            .orderBy('completedAt', 'desc')
            .get()
        );
        await assertFails(
          threads
            .where('trainerId', '==', OWNER)
            .orderBy('lastActivityAt', 'desc')
            .limit(50)
            .get()
        );
        await assertFails(
          threads
            .where('trainerId', '==', OWNER)
            .where('athleteId', '==', ATHLETE)
            .orderBy('lastActivityAt', 'desc')
            .get()
        );
      });
    });

    describe('Stage 5 programs ending soon', () => {
      const TODAY = '2026-09-19';
      const THROUGH = '2026-09-26';

      function endingInstance(expectedEndDate, status = 'active') {
        return {
          athleteOwnerId: ATHLETE,
          assigningTrainerId: OWNER,
          sourceProgramId: PROGRAM_ID,
          status,
          expectedEndDate,
        };
      }

      async function seedEndingPrograms(relationshipStatus = 'active') {
        await testEnv.withSecurityRulesDisabled(async (ctx) => {
          const db = ctx.firestore();
          await db.collection('trainerClientRelationships')
            .doc(RELATIONSHIP_ID).set({
              trainerId: OWNER,
              athleteId: ATHLETE,
              status: relationshipStatus,
            });
          const programs = db.collection('athleteProgramInstances');
          await programs.doc('ending-today').set(endingInstance(TODAY));
          await programs.doc('ending-boundary').set(endingInstance(THROUGH));
          await programs.doc('ending-later').set(endingInstance('2026-09-27'));
          await programs.doc('already-completed')
            .set(endingInstance('2026-09-23', 'completed'));
        });
      }

      function endingSoonQuery(
        db,
        trainerId = OWNER,
        athleteId = ATHLETE
      ) {
        return db.collection('athleteProgramInstances')
          .where('assigningTrainerId', '==', trainerId)
          .where('athleteOwnerId', '==', athleteId)
          .where('status', '==', 'active')
          .where('expectedEndDate', '>=', TODAY)
          .where('expectedEndDate', '<=', THROUGH)
          .orderBy('expectedEndDate')
          .limit(50);
      }

      it('allows the exact scoped inclusive seven-day query', async () => {
        await seedEndingPrograms();
        const db = testEnv.authenticatedContext(OWNER).firestore();
        const result = await assertSucceeds(endingSoonQuery(db).get());
        expect(result.docs.map((doc) => doc.id))
          .toEqual(['ending-today', 'ending-boundary']);
      });

      it('allows the Clients Programs query only with its required bound',
          async () => {
        await seedEndingPrograms();
        const db = testEnv.authenticatedContext(OWNER).firestore();
        const query = db.collection('athleteProgramInstances')
          .where('assigningTrainerId', '==', OWNER)
          .where('athleteOwnerId', '==', ATHLETE)
          .where('status', '==', 'active');

        const result = await assertSucceeds(query.limit(50).get());
        expect(result.docs).toHaveLength(3);
        await assertFails(query.get());
        await assertFails(query.limit(51).get());
      });

      it('denies unrelated trainers and an unscoped query', async () => {
        await seedEndingPrograms();
        const strangerDb = testEnv.authenticatedContext(STRANGER).firestore();
        await assertFails(endingSoonQuery(strangerDb).get());

        const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
        await assertFails(
          ownerDb.collection('athleteProgramInstances')
            .where('status', '==', 'active')
            .where('expectedEndDate', '>=', TODAY)
            .where('expectedEndDate', '<=', THROUGH)
            .orderBy('expectedEndDate')
            .limit(50)
            .get()
        );
      });

      it('denies the query after the trainer relationship ends', async () => {
        await seedEndingPrograms('ended');
        const db = testEnv.authenticatedContext(OWNER).firestore();
        await assertFails(endingSoonQuery(db).get());
      });
    });

  it('allows owner to create workout instance', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc('inst-new').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'scheduled',
      })
    );
    await assertFails(
      db.collection('workoutInstances').doc('inst-with-results').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'scheduled',
        actualSlotIds: ['forged-slot'],
      })
    );
  });

  it('allows atomic materialization against a first-class program instance',
      async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    const programInstance =
      db.collection('athleteProgramInstances').doc('materialized-1');
    const workout = db.collection('workoutInstances').doc('materialized-w1');
    const batch = db.batch();
    batch.set(programInstance, {
      athleteOwnerId: ATHLETE,
      assigningTrainerId: OWNER,
      sourceProgramId: PROGRAM_ID,
      sourceProgramVersion: 1,
      relationshipMode: 'subscribed',
      startDate: '2027-01-01',
      expectedEndDate: '2027-01-01',
      workoutCount: 1,
      status: 'active',
      linkedAt: serverTimestamp(),
      unlinkedAt: null,
      unlinkReason: null,
      materializationKey: 'atomic-1',
      propagationState: 'complete',
      propagationTargetVersion: 1,
      propagationAttempt: 0,
      propagationStartedAt: null,
      propagationCompletedAt: serverTimestamp(),
      propagationFailedAt: null,
      propagationError: null,
      createdAt: serverTimestamp(),
      createdBy: OWNER,
      updatedAt: serverTimestamp(),
      updatedBy: OWNER,
      deletedAt: null,
      deletedBy: null,
    });
    batch.set(workout, {
      programId: PROGRAM_ID,
      programOwnerId: OWNER,
      programVersion: 1,
      athleteProgramInstanceId: 'materialized-1',
      programAssignmentId: 'materialized-1',
      relationshipMode: 'subscribed',
      athleteId: ATHLETE,
      assignedBy: OWNER,
      status: 'scheduled',
      scheduledAt: new Date('2027-01-01T00:00:00Z'),
    });
    await assertSucceeds(batch.commit());
  });

  it('denies a mismatched first-class program reference', async () => {
    await seedProgramWithEnrollment();
    const ownerDb = testEnv.authenticatedContext(OWNER).firestore();
    await ownerDb.collection('athleteProgramInstances').doc('materialized-1')
      .set({
        athleteOwnerId: ATHLETE,
        assigningTrainerId: OWNER,
        sourceProgramId: PROGRAM_ID,
        sourceProgramVersion: 1,
        relationshipMode: 'copied',
        startDate: '2027-01-01',
        expectedEndDate: '2027-01-01',
        workoutCount: 1,
        status: 'active',
        linkedAt: null,
        unlinkedAt: null,
        unlinkReason: null,
        materializationKey: null,
        propagationState: 'complete',
        propagationTargetVersion: 1,
        propagationAttempt: 0,
        propagationStartedAt: null,
        propagationCompletedAt: serverTimestamp(),
        propagationFailedAt: null,
        propagationError: null,
        createdAt: serverTimestamp(),
        createdBy: OWNER,
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      });
    await assertFails(
      ownerDb.collection('workoutInstances').doc('mismatch').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        programVersion: 1,
        athleteProgramInstanceId: 'materialized-1',
        programAssignmentId: 'different-id',
        relationshipMode: 'copied',
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'scheduled',
        scheduledAt: new Date('2027-01-01T00:00:00Z'),
      })
    );
  });

  it('allows an enrolled athlete to assign a workout to themselves', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc('inst-self-enrolled').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
      })
    );
  });

  it('denies an unenrolled athlete from assigning a workout to themselves', async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc(PROGRAM_ID).set({
        ownerId: OWNER,
        name: 'Test Program',
        type: 'assignable',
        status: 'published',
        currentVersion: 1,
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('workoutInstances').doc('inst-unenrolled').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
      })
    );
  });

  it('denies an enrolled athlete from assigning to another athlete', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('workoutInstances').doc('inst-other-athlete').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: STRANGER,
        assignedBy: ATHLETE,
        status: 'scheduled',
      })
    );
  });

  it('allows owner self-assignment of an assignable program without enrollment',
      async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc('owned-assignable').set({
        ownerId: ATHLETE,
        type: 'assignable',
        status: 'published',
        currentVersion: 1,
        folderId: 'folder-1',
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc('inst-owner-self').set({
        programId: 'owned-assignable',
        programOwnerId: ATHLETE,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
      })
    );
  });

  it('allows self-assignment for personal programs', async () => {
    // Athlete owns their own personal program
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('programs').doc('personal-1').set({
        ownerId: ATHLETE, type: 'personal',
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc('inst-self').set({
        programId: 'personal-1',
        programOwnerId: ATHLETE,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
      })
    );
  });

  it('allows athlete to read own instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).get()
    );
  });

  it('allows owner to read instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).get()
    );
  });

  it('allows program owner to read an athlete self-assigned instance', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc('self-new').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
        scheduledDate: '2026-06-16',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc('self-new').get()
    );
  });

  it('allows owner to query self-assigned workouts by programOwnerId', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc('self-new').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
        scheduledDate: '2026-06-16',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances')
        .where('programOwnerId', '==', OWNER)
        .where('athleteId', '==', ATHLETE)
        .where('scheduledDate', '>=', '2026-06-01')
        .where('scheduledDate', '<=', '2026-06-30')
        .orderBy('scheduledDate')
        .get()
    );
  });

  it('allows owner to query a program assignment by immutable owner', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc('assignment-owned').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        programAssignmentId: 'assignment-1',
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances')
        .where('programAssignmentId', '==', 'assignment-1')
        .where('athleteId', '==', ATHLETE)
        .where('programOwnerId', '==', OWNER)
        .get()
    );
  });

  it('allows an owner-scoped program and athlete query', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc('program-owned').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'scheduled',
        scheduledDate: '2026-06-16',
      });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances')
        .where('programId', '==', PROGRAM_ID)
        .where('athleteId', '==', ATHLETE)
        .where('programOwnerId', '==', OWNER)
        .orderBy('scheduledDate', 'desc')
        .get()
    );
  });

  it('denies creating an instance with the wrong programOwnerId', async () => {
    await seedProgramWithEnrollment();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('workoutInstances').doc('wrong-owner').set({
        programId: PROGRAM_ID,
        programOwnerId: STRANGER,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
      })
    );
  });

  it('denies stranger from reading instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).get()
    );
  });

  it('allows owner to query an athletes calendar by assignedBy', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances')
        .where('assignedBy', '==', OWNER)
        .where('athleteId', '==', ATHLETE)
        .where('scheduledDate', '>=', '2026-06-01')
        .where('scheduledDate', '<=', '2026-06-30')
        .orderBy('scheduledDate')
        .get()
    );
  });

  it('allows athlete to query own calendar by athleteId', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances')
        .where('athleteId', '==', ATHLETE)
        .get()
    );
  });

  it('allows only the athlete-scoped calendar range query', async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const collection = ctx.firestore().collection('workoutInstances');
      await collection.doc('legacy-own').set({
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'completed',
        scheduledDate: '2026-06-14',
      });
      await collection.doc('other').set({
        programId: PROGRAM_ID,
        athleteId: STRANGER,
        assignedBy: OWNER,
        status: 'scheduled',
        scheduledDate: '2026-06-16',
      });
    });
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const ownCalendar = await assertSucceeds(
      athleteDb.collection('workoutInstances')
        .where('athleteId', '==', ATHLETE)
        .where('scheduledDate', '>=', '2026-06-01')
        .where('scheduledDate', '<=', '2026-06-30')
        .orderBy('scheduledDate')
        .get()
    );
    expect(ownCalendar.docs.map((doc) => doc.id))
      .toEqual(['legacy-own', INSTANCE_ID]);
    await assertFails(
      athleteDb.collection('workoutInstances')
        .where('athleteId', '==', STRANGER)
        .where('scheduledDate', '>=', '2026-06-01')
        .where('scheduledDate', '<=', '2026-06-30')
        .orderBy('scheduledDate')
        .get()
    );
  });

  it('allows only the athlete-scoped legacy assignment backfill query',
      async () => {
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const collection = ctx.firestore().collection('workoutInstances');
      await collection.doc('legacy-own').set({
        programId: PROGRAM_ID,
        programAssignmentId: 'legacy-assignment',
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'completed',
        scheduledDate: '2025-06-14',
      });
      await collection.doc('legacy-other').set({
        programId: PROGRAM_ID,
        programAssignmentId: 'other-assignment',
        athleteId: STRANGER,
        assignedBy: OWNER,
        status: 'completed',
        scheduledDate: '2025-06-14',
      });
    });
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const ownAssignments = await assertSucceeds(
      athleteDb.collection('workoutInstances')
        .where('athleteId', '==', ATHLETE)
        .get()
    );
    expect(ownAssignments.docs.map((doc) => doc.id)).toEqual(['legacy-own']);
    await assertFails(
      athleteDb.collection('workoutInstances')
        .where('athleteId', '==', STRANGER)
        .get()
    );
  });

  it('allows only the athlete-scoped workout history query', async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const collection = ctx.firestore().collection('workoutInstances');
      await collection.doc('legacy-history').set({
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        assignedBy: OWNER,
        status: 'completed',
        scheduledDate: '2025-06-14',
      });
      await collection.doc('other-history').set({
        programId: PROGRAM_ID,
        athleteId: STRANGER,
        assignedBy: OWNER,
        status: 'completed',
        scheduledDate: '2025-06-14',
      });
    });
    const athleteDb = testEnv.authenticatedContext(ATHLETE).firestore();
    const ownHistory = await assertSucceeds(
      athleteDb.collection('workoutInstances')
        .where('athleteId', '==', ATHLETE)
        .orderBy('scheduledDate', 'desc')
        .get()
    );
    expect(ownHistory.docs.map((doc) => doc.id))
      .toEqual([INSTANCE_ID, 'legacy-history']);
    await assertFails(
      athleteDb.collection('workoutInstances')
        .where('athleteId', '==', STRANGER)
        .orderBy('scheduledDate', 'desc')
        .get()
    );
  });

  it('denies stranger from querying an athletes calendar', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('workoutInstances')
        .where('athleteId', '==', ATHLETE)
        .get()
    );
  });

  it('allows athlete to complete own instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        status: 'completed', rpe: 7, durationMinutes: 60,
      })
    );
  });

  it('allows a Stage 4 client to complete a newly shaped instance', async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
        .update({
          actualsStorageFormat: 'slotResultsSubcollection',
          actualSlotIds: [],
          actuals: [],
        });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        status: 'completed',
        rpe: 7,
        durationMinutes: 60,
        actuals: [{
          exerciseId: 'e1',
          mode: 'reps',
          sets: 5,
          reps: '5',
        }],
      })
    );
  });

  it.each(['inline', 'child'])('records per-set results against older %s prescription pins', async storage => {
    await seedInstance();
    const versionPath = 'workoutTemplates/w1/workoutTemplateVersions/1';
    await testEnv.withSecurityRulesDisabled(async ctx => {
      const db = ctx.firestore();
      await db.doc(versionPath).set(storage === 'inline'
        ? {versionNumber: 1, exercises: [{exerciseId: 'e1', mode: 'time'}]}
        : {versionNumber: 1, storageFormat: 'exercisePrescriptionSubcollection'});
      if (storage === 'child') await db.doc(`${versionPath}/exercisePrescriptions/0`)
        .set({exerciseId: 'e1', mode: 'time'});
      await db.doc(`workoutInstances/${INSTANCE_ID}`).update({
        actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: [],
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.doc(`workoutInstances/${INSTANCE_ID}`);
    const complete = () => {
      const batch = db.batch();
      batch.update(instance, {status: 'completed', rpe: 7, durationMinutes: 60,
        actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: ['legacy-slot-0'],
        actuals: deleteField(), updatedAt: serverTimestamp()});
      batch.set(instance.collection('slotResults').doc('legacy-slot-0'),
        {exerciseId: 'e1', slotOrder: 0, mode: 'reps', setResults: '0:50|6:55'});
      return batch.commit();
    };
    await assertFails(complete());
    await testEnv.withSecurityRulesDisabled(async ctx => {
      if (storage === 'inline') await ctx.firestore().doc(versionPath)
        .update({exercises: [{exerciseId: 'e1', mode: 'reps'}]});
      else await ctx.firestore().doc(`${versionPath}/exercisePrescriptions/0`)
        .update({mode: 'reps'});
    });
    await assertSucceeds(complete());
  });

  it.each(['standardExercise', 'circuit'])('requires numeric reps and pounds for every generic reps slot in %s', async type => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const version = ctx.firestore().collection('workoutTemplates').doc('w1')
        .collection('workoutTemplateVersions').doc('1');
      const slot = { slotId: 'numeric', exerciseId: 'e1', blockSortOrder: 0,
        prescription: { mode: 'reps' } };
      await version.set({ versionNumber: 1, storageFormat: 'typedWorkoutBlocksV1',
        blockCount: 1, slotCount: 1, slots: [slot],
        blocks: [{ blockId: 'numeric-block', type }] });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID).update({
        actualsStorageFormat: 'slotResultsSubcollection', actualSlotIds: [],
      });
    });
    await assertFails(instance.update({
      status: 'completed', rpe: 7, durationMinutes: 60, updatedAt: serverTimestamp(),
    }));
    const complete = (result: Record<string, unknown> | null) => {
      const batch = db.batch();
      batch.update(instance, { status: 'completed', rpe: 7, durationMinutes: 60,
        actualsStorageFormat: 'slotResultsSubcollection',
        actualSlotIds: result ? ['numeric'] : [], actuals: deleteField(),
        updatedAt: serverTimestamp() });
      if (result) batch.set(instance.collection('slotResults').doc('numeric'), {
        exerciseId: 'e1', slotOrder: 0, mode: 'reps', ...result,
      });
      return batch.commit();
    };
    for (const invalid of [
      null, { reps: '8', weight: 0 }, { reps: 8, weight: '50' },
      { reps: -1, weight: 0 }, { reps: 8, weight: -1 },
      { reps: 8, weight: 2.5 }, { reps: 8 }, { weight: 0 },
      { reps: 8, weight: 0, sets: 0 },
      { mode: 'time', durationSeconds: 30 },
      { setResults: '8:50|-1:55' }, { setResults: '8:50|6:-1' },
      { setResults: ':50' }, { setResults: '0:' }, { setResults: '00:50' },
      { setResults: '8:50', sets: 2 },
    ]) await assertFails(complete(invalid));
    await assertSucceeds(complete(type === 'circuit'
      ? {setResults: '0:50|0:0'} : { reps: 0, weight: 0, sets: 3 }));
  });

  it('allows athlete completion actuals keyed by stable slot ID', async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const version = ctx.firestore().collection('workoutTemplates').doc('w1')
        .collection('workoutTemplateVersions').doc('1');
      await version.set({
        versionNumber: 1,
        storageFormat: 'typedWorkoutBlocksV1',
        blockCount: 1,
        slotCount: 1,
        slots: [{
          slotId: 'slot-1',
          exerciseId: 'e1',
        }],
      });
      await version.collection('exerciseSlots').doc('0').set({
        slotId: 'slot-1',
        blockId: 'block-1',
        blockSortOrder: 0,
        slotOrder: 0,
        exerciseId: 'e1',
        exerciseVersion: 1,
        sortOrder: 0,
        prescription: { mode: 'reps' },
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
    const batch = db.batch();
    batch.update(instance, {
      status: 'completed',
      rpe: 7,
      durationMinutes: 60,
      actualsStorageFormat: 'slotResultsSubcollection',
      actualSlotIds: ['slot-1'],
      actuals: deleteField(),
      updatedAt: serverTimestamp(),
    });
    batch.set(instance.collection('slotResults').doc('slot-1'), {
      exerciseId: 'e1', slotOrder: 0, mode: 'reps', sets: 5, reps: 5, weight: 0,
    });
    await assertSucceeds(batch.commit());
    const rewrite = db.batch();
    rewrite.update(instance, { updatedAt: serverTimestamp() });
    rewrite.update(instance.collection('slotResults').doc('slot-1'), {
      sets: 99,
    });
    await assertFails(rewrite.commit());
    await assertFails(
      instance.collection('slotResults').doc('legacy-slot-0').set({
        exerciseId: 'arbitrary',
        slotOrder: 0,
        mode: 'reps',
      })
    );
    await assertFails(
      instance.collection('slotResults').doc('slot-1').delete()
    );
    await assertFails(instance.update({ actualSlotIds: [] }));
  });

  it('allows a climbing slot result with attempts and sent fields',
      async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const version = ctx.firestore().collection('workoutTemplates').doc('w1')
        .collection('workoutTemplateVersions').doc('1');
      await version.set({
        versionNumber: 1,
        storageFormat: 'typedWorkoutBlocksV1',
        blockCount: 1,
        slotCount: 1,
        slots: [{
          slotId: 'slot-climbing',
          exerciseId: 'e1',
        }],
      });
      await version.collection('exerciseSlots').doc('0').set({
        slotId: 'slot-climbing',
        blockId: 'block-1',
        blockSortOrder: 0,
        slotOrder: 0,
        exerciseId: 'e1',
        exerciseVersion: 1,
        sortOrder: 0,
        prescription: { mode: 'reps' },
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
    const batch = db.batch();
    batch.update(instance, {
      status: 'completed',
      rpe: 7,
      durationMinutes: 60,
      actualsStorageFormat: 'slotResultsSubcollection',
      actualSlotIds: ['slot-climbing'],
      actuals: deleteField(),
      updatedAt: serverTimestamp(),
    });
    batch.set(instance.collection('slotResults').doc('slot-climbing'), {
      exerciseId: 'e1',
      slotOrder: 0,
      mode: 'reps',
      attempts: 4,
      sent: true,
    });
    await assertSucceeds(batch.commit());
  });

  it('allows an AMRAP slot result with a roundsCompleted field',
      async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      const version = ctx.firestore().collection('workoutTemplates').doc('w1')
        .collection('workoutTemplateVersions').doc('1');
      await version.set({
        versionNumber: 1,
        storageFormat: 'typedWorkoutBlocksV1',
        blockCount: 1,
        slotCount: 1,
        slots: [{
          slotId: 'slot-amrap',
          exerciseId: 'e1',
        }],
      });
      await version.collection('exerciseSlots').doc('0').set({
        slotId: 'slot-amrap',
        blockId: 'block-1',
        blockSortOrder: 0,
        slotOrder: 0,
        exerciseId: 'e1',
        exerciseVersion: 1,
        sortOrder: 0,
        prescription: { mode: 'amrap' },
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
    const batch = db.batch();
    batch.update(instance, {
      status: 'completed',
      rpe: 7,
      durationMinutes: 60,
      actualsStorageFormat: 'slotResultsSubcollection',
      actualSlotIds: ['slot-amrap'],
      actuals: deleteField(),
      updatedAt: serverTimestamp(),
    });
    batch.set(instance.collection('slotResults').doc('slot-amrap'), {
      exerciseId: 'e1',
      slotOrder: 0,
      mode: 'amrap',
      roundsCompleted: 7,
    });
    await assertSucceeds(batch.commit());
  });

  it('requires parent and slot results to be updated atomically', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
    await assertFails(
      instance.collection('slotResults').doc('legacy-slot-0').set({
        exerciseId: 'e1',
        slotOrder: 0,
        mode: 'reps',
      })
    );
    await assertFails(
      instance.update({
        status: 'completed',
        actualsStorageFormat: 'slotResultsSubcollection',
        actualSlotIds: ['legacy-slot-0'],
      })
    );
  });

  it('rejects a malformed slot result payload', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID)
        .collection('slotResults').doc('legacy-slot-0').set({
        exerciseId: 'e1',
        slotOrder: 0,
        mode: 'unsupported',
      })
    );
  });

  it('prevents a typed instance from reverting to legacy list actuals', async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
        .update({ actualsBySlot: {} });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        actuals: [{ exerciseId: 'e1', mode: 'reps' }],
      })
    );
  });

  it('denies a stranger from writing an athlete slot result', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID)
        .collection('slotResults').doc('legacy-slot-0').set({
        exerciseId: 'e1',
        slotOrder: 0,
        mode: 'reps',
      })
    );
  });

  it('allows athlete to backfill the verified owner on a legacy instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        programOwnerId: OWNER,
      })
    );
  });

  it('denies athlete from backfilling an incorrect program owner', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        programOwnerId: STRANGER,
      })
    );
  });

  it('denies changing programOwnerId after it is set', async () => {
    await seedProgramWithEnrollment();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc('new-owner').set({
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        athleteId: ATHLETE,
        assignedBy: ATHLETE,
        status: 'scheduled',
      });
    });
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    await assertFails(
      db.collection('workoutInstances').doc('new-owner').update({
        programOwnerId: STRANGER,
      })
    );
  });

  it('denies athlete changes to immutable assignment and workout pins', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
    await assertFails(instance.update({ athleteId: STRANGER }));
    await assertFails(instance.update({
      workoutTemplateId: 'forged',
      workoutTemplateVersion: 99,
    }));
    await assertFails(instance.update({ programId: 'forged-program' }));
  });

  it('allows owner to cancel instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        status: 'cancelled',
      })
    );
  });

  it('denies owner from completing instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        status: 'completed', rpe: 7, durationMinutes: 60,
      })
    );
  });

  it('denies athlete edits after completion', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const instance = db.collection('workoutInstances').doc(INSTANCE_ID);
    await instance.update({
      status: 'completed', rpe: 7, durationMinutes: 60,
    });
    await assertFails(instance.update({ rpe: 9 }));
  });

  it('allows owner to reschedule instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        scheduledDate: '2026-06-20', updatedAt: new Date(),
      })
    );
  });

  it('allows owner to swap the workout on an instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertSucceeds(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        workoutTemplateId: 'w2', workoutTemplateVersion: 2,
        workoutType: 'pull', updatedAt: new Date(),
      })
    );
  });

  it('denies owner scheduling changes after completion', async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
        .update({ status: 'completed' });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        scheduledDate: '2026-06-20',
      })
    );
  });

  it('denies trainer scheduling changes after relationship ends', async () => {
    await seedInstance();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('trainerClientRelationships')
        .doc(RELATIONSHIP_ID).update({ status: 'ended' });
    });
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        scheduledDate: '2026-06-20',
      })
    );
  });

  it('denies owner from editing athlete completion notes', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(OWNER).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        athleteNotes: 'owner trying to edit notes',
      })
    );
  });

  it('denies stranger from updating instance', async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(STRANGER).firestore();
    await assertFails(
      db.collection('workoutInstances').doc(INSTANCE_ID).update({
        status: 'cancelled',
      })
    );
  });

  it('keeps expired schedule authorization protected until a trusted repair',
      async () => {
    await seedInstance();
    const now = new Date();
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
        .update({
          scheduledAt: new Date(now.getTime() - 25 * 60 * 60 * 1000),
        });
    });
    const athlete = testEnv.authenticatedContext(ATHLETE).firestore()
      .collection('workoutInstances').doc(INSTANCE_ID);
    await assertFails(athlete.delete());
    await assertFails(athlete.update({ scheduledAt: now }));
    // The callable's Admin SDK transaction is the only repair path.
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
        .update({ scheduledAt: now });
    });
    const stranger = testEnv.authenticatedContext(STRANGER).firestore()
      .collection('workoutInstances').doc(INSTANCE_ID);
    await assertFails(stranger.delete());
    await assertSucceeds(athlete.delete());
  });

  it('does not make completed or past workouts deletable with local-day repair',
      async () => {
    await seedInstance();
    const db = testEnv.authenticatedContext(ATHLETE).firestore();
    const workout = db.collection('workoutInstances').doc(INSTANCE_ID);
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
        .update({ status: 'completed', scheduledAt: new Date() });
    });
    await assertFails(workout.delete());
    await testEnv.withSecurityRulesDisabled(async (ctx) => {
      await ctx.firestore().collection('workoutInstances').doc(INSTANCE_ID)
        .update({
          status: 'scheduled',
          scheduledAt: new Date(Date.now() - 48 * 60 * 60 * 1000),
        });
    });
    await assertFails(workout.delete());
  });

  describe('program assignment batch (WorkoutInstanceRepository.assignProgram)', () => {
    const ASSIGNMENT_ID = 'assignment-1';

    /** Reproduces the exact batch written by assignProgram() in
     * stage5/lib/features/workouts/data/workout_instance_repository.dart
     * for a trainer assigning a brand-new athlete (no prior enrollment). */
    async function seedProgramForAssignment() {
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        const db = ctx.firestore();
        await db.collection('trainerClientRelationships')
          .doc(RELATIONSHIP_ID).set({
            trainerId: OWNER,
            athleteId: ATHLETE,
            status: 'active',
          });
        await db.collection('programs').doc(PROGRAM_ID).set({
          ownerId: OWNER,
          name: 'Test Program',
          type: 'assignable',
          status: 'published',
          currentVersion: 1,
          createdBy: OWNER,
        });
      });
    }

    it('allows a trainer to assign a program to a newly enrolled athlete',
        async () => {
      await seedProgramForAssignment();
      const db = testEnv.authenticatedContext(OWNER).firestore();
      const batch = db.batch();

      batch.set(db.collection('enrollments').doc(ENROLLMENT_ID), {
        programId: PROGRAM_ID,
        athleteId: ATHLETE,
        addedAt: serverTimestamp(),
        addedBy: OWNER,
        removedAt: null,
        removedBy: null,
        status: 'active',
        createdBy: OWNER,
        createdAt: serverTimestamp(),
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      });

      batch.set(db.collection('athleteProgramInstances').doc(ASSIGNMENT_ID), {
        athleteOwnerId: ATHLETE,
        assigningTrainerId: OWNER,
        sourceProgramId: PROGRAM_ID,
        sourceProgramVersion: 1,
        relationshipMode: 'subscribed',
        startDate: '2027-01-01',
        expectedEndDate: '2027-01-01',
        workoutCount: 1,
        status: 'active',
        linkedAt: serverTimestamp(),
        unlinkedAt: null,
        unlinkReason: null,
        materializationKey: null,
        propagationState: 'complete',
        propagationTargetVersion: 1,
        propagationAttempt: 0,
        propagationStartedAt: null,
        propagationCompletedAt: serverTimestamp(),
        propagationFailedAt: null,
        propagationError: null,
        createdAt: serverTimestamp(),
        createdBy: OWNER,
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      });

      batch.set(db.collection('workoutInstances').doc(`${ASSIGNMENT_ID}-0`), {
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        programVersion: 1,
        programEntryId: 'entry-0',
        programEntrySortOrder: 0,
        athleteProgramInstanceId: ASSIGNMENT_ID,
        programAssignmentId: ASSIGNMENT_ID,
        relationshipMode: 'subscribed',
        athleteId: ATHLETE,
        workoutTemplateId: 'w1',
        workoutTemplateVersion: 1,
        scheduledDate: '2027-01-01',
        scheduledAt: new Date('2027-01-01T00:00:00Z'),
        workoutType: 'fullBody',
        assignedBy: OWNER,
        assignedAt: serverTimestamp(),
        status: 'scheduled',
        completedAt: null,
        missedAt: null,
        rpe: null,
        durationMinutes: null,
        loadPoints: null,
        loadPointsOverride: null,
        loadPointsOverriddenBy: null,
        loadPointsOverriddenAt: null,
        loadModelVersion: 1,
        loadStrategyId: null,
        recurrence: null,
        isRecurrenceRoot: false,
        recurrenceRootId: null,
        actualsStorageFormat: 'slotResultsSubcollection',
        actualSlotIds: [],
        actuals: [],
        athleteNotes: null,
        createdAt: serverTimestamp(),
        updatedAt: serverTimestamp(),
      });

      await assertSucceeds(batch.commit());
    });

    /** Reproduces assignProgram() when a user assigns their own program to
     * themselves (athleteId == assignedBy == program owner). */
    async function seedProgramForSelfAssignment({
      type = 'personal',
    }: { type?: string } = {}) {
      await testEnv.withSecurityRulesDisabled(async (ctx) => {
        const db = ctx.firestore();
        await db.collection('programs').doc(PROGRAM_ID).set({
          ownerId: OWNER,
          name: 'Test Program',
          type,
          status: 'published',
          currentVersion: 1,
          createdBy: OWNER,
        });
      });
    }

    it('allows a user to self-assign their own assignable program with ' +
        'the default subscribed relationship mode (self needs no ' +
        'trainerClientRelationship)', async () => {
      await seedProgramForSelfAssignment({ type: 'assignable' });
      const db = testEnv.authenticatedContext(OWNER).firestore();
      await assertSucceeds(
        db.collection('athleteProgramInstances').doc(ASSIGNMENT_ID).set({
          athleteOwnerId: OWNER,
          assigningTrainerId: OWNER,
          sourceProgramId: PROGRAM_ID,
          sourceProgramVersion: 1,
          relationshipMode: 'subscribed',
          startDate: '2027-01-01',
          expectedEndDate: '2027-01-01',
          workoutCount: 1,
          status: 'active',
          linkedAt: serverTimestamp(),
          unlinkedAt: null,
          unlinkReason: null,
          materializationKey: null,
          propagationState: 'complete',
          propagationTargetVersion: 1,
          propagationAttempt: 0,
          propagationStartedAt: null,
          propagationCompletedAt: serverTimestamp(),
          propagationFailedAt: null,
          propagationError: null,
          createdAt: serverTimestamp(),
          createdBy: OWNER,
          updatedAt: serverTimestamp(),
          updatedBy: OWNER,
          deletedAt: null,
          deletedBy: null,
        })
      );
    });

    it('allows a user to self-assign their own personal program',
        async () => {
      await seedProgramForSelfAssignment({ type: 'personal' });
      const db = testEnv.authenticatedContext(OWNER).firestore();
      const batch = db.batch();

      batch.set(db.collection('athleteProgramInstances').doc(ASSIGNMENT_ID), {
        athleteOwnerId: OWNER,
        assigningTrainerId: OWNER,
        sourceProgramId: PROGRAM_ID,
        sourceProgramVersion: 1,
        relationshipMode: 'copied',
        startDate: '2027-01-01',
        expectedEndDate: '2027-01-01',
        workoutCount: 1,
        status: 'active',
        linkedAt: null,
        unlinkedAt: null,
        unlinkReason: null,
        materializationKey: null,
        propagationState: 'complete',
        propagationTargetVersion: 1,
        propagationAttempt: 0,
        propagationStartedAt: null,
        propagationCompletedAt: serverTimestamp(),
        propagationFailedAt: null,
        propagationError: null,
        createdAt: serverTimestamp(),
        createdBy: OWNER,
        updatedAt: serverTimestamp(),
        updatedBy: OWNER,
        deletedAt: null,
        deletedBy: null,
      });

      batch.set(db.collection('workoutInstances').doc(`${ASSIGNMENT_ID}-0`), {
        programId: PROGRAM_ID,
        programOwnerId: OWNER,
        programVersion: 1,
        programEntryId: 'entry-0',
        programEntrySortOrder: 0,
        athleteProgramInstanceId: ASSIGNMENT_ID,
        programAssignmentId: ASSIGNMENT_ID,
        relationshipMode: 'copied',
        athleteId: OWNER,
        workoutTemplateId: 'w1',
        workoutTemplateVersion: 1,
        scheduledDate: '2027-01-01',
        scheduledAt: new Date('2027-01-01T00:00:00Z'),
        workoutType: 'fullBody',
        assignedBy: OWNER,
        assignedAt: serverTimestamp(),
        status: 'scheduled',
        completedAt: null,
        missedAt: null,
        rpe: null,
        durationMinutes: null,
        loadPoints: null,
        loadPointsOverride: null,
        loadPointsOverriddenBy: null,
        loadPointsOverriddenAt: null,
        loadModelVersion: 1,
        loadStrategyId: null,
        recurrence: null,
        isRecurrenceRoot: false,
        recurrenceRootId: null,
        actualsStorageFormat: 'slotResultsSubcollection',
        actualSlotIds: [],
        actuals: [],
        athleteNotes: null,
        createdAt: serverTimestamp(),
        updatedAt: serverTimestamp(),
      });

      await assertSucceeds(batch.commit());
    });
  });
});
