"use strict";
const { test } = require("node:test");
const assert = require("node:assert/strict");
const { clearIncompatiblePrescriptions, incompatibleCompletion, verifyOwnership,
  inventory, applyInventory, unchanged } =
  require("../../scripts/reset-incompatible-activity-data.js");

test("clears text prescriptions without converting units or changing identity", () => {
  const input = { slots: [{ slotId: "bench", prescription: { reps: "8-12", weight: "50 kg", sets: 3 } }] };
  assert.deepEqual(clearIncompatiblePrescriptions(input), {
    changed: true,
    value: { slots: [{ slotId: "bench", prescription: { reps: null, weight: null, sets: 3 } }] },
  });
  assert.equal(input.slots[0].prescription.weight, "50 kg");
  assert.equal(clearIncompatiblePrescriptions({ reps: 8, weight: 0 }).changed, false);
});

const version = { storageFormat: "typedWorkoutBlocksV1",
  blocks: [{ blockId: "strength", type: "standardExercise" }, { blockId: "climb", type: "freeClimbing" }],
  slots: [
    { slotId: "bench", exerciseId: "instructions", blockSortOrder: 0, prescription: { mode: "reps" } },
    { slotId: "climb", exerciseId: "builtin-free-climbing", blockSortOrder: 1, prescription: { mode: "reps" } },
  ],
};

test("whole mixed completions are affected only by incompatible generic results", () => {
  assert.equal(incompatibleCompletion({}, version, []), true);
  assert.equal(incompatibleCompletion({}, version, [
    { id: "bench", data: { exerciseId: "instructions", mode: "reps", reps: 8, weight: 0 } },
    { id: "climb", data: { climbingType: "freeClimbing", mode: "reps" } },
  ]), false);
  assert.equal(incompatibleCompletion({}, version, [
    { id: "bench", data: { exerciseId: "instructions", mode: "reps", reps: "8", weight: "50" } },
  ]), true);
  assert.equal(incompatibleCompletion({}, {
    ...version, slots: version.slots.slice(1),
  }, [{ id: "climb", data: { climbingType: "freeClimbing", mode: "reps" } }]), false);
});

test("ownership mismatch prevents reset mutations", () => {
  assert.throws(() => verifyOwnership({ ownerId: "other" }, "owner"), { name: "StateError" });
  assert.throws(() => verifyOwnership({}, undefined), { name: "StateError" });
  assert.doesNotThrow(() => verifyOwnership({ createdBy: "owner" }, "owner"));
});

test("per-set completions survive reset; corrupt final sets do not", () => {
  for (const [encoded, incompatible] of [
    ["8:50|6:55", false], ["8:50|0:55", false], ["0:0", false],
    ["8:50|-1:55", true], ["8:50|6:-1", true],
  ]) {
    assert.equal(incompatibleCompletion({}, version, [{
      id: "bench", data: { exerciseId: "instructions", mode: "reps", setResults: encoded },
    }]), incompatible);
  }
});

test("zero aggregate reps survive reset but negative and missing reps do not", () => {
  for (const [reps, incompatible] of [[0, false], [-1, true], [null, true]]) {
    assert.equal(incompatibleCompletion({}, version, [{
      id: "bench", data: { exerciseId: "instructions", mode: "reps", reps, weight: 0 },
    }]), incompatible);
  }
});

test("compatible legacy history uses array indexes or prescription storage order", () => {
  const slot = { exerciseId: "instructions", sortOrder: 5, mode: "reps" };
  const result = { exerciseId: "instructions", mode: "reps", reps: 8, weight: 0 };
  assert.equal(incompatibleCompletion({}, { exercises: [slot] },
    [{ id: "legacy-slot-0", data: result }]), false);
  assert.equal(incompatibleCompletion({}, { storageFormat: "exercisePrescriptionSubcollection" },
    [{ id: "legacy-slot-5", data: result }], [slot]), false);
});

function memoryDatabase(initial) {
  let revision = 0;
  const records = new Map(Object.entries(initial).map(([key, data]) =>
    [key, { data: structuredClone(data), revision: ++revision }]));
  const timestamp = (value) => ({ value, isEqual: (other) => value === other.value });
  function snapshot(key) {
    const record = records.get(key);
    return { exists: Boolean(record), id: key.split("/").at(-1), ref: ref(key),
      data: () => record?.data, updateTime: timestamp(record?.revision) };
  }
  function ref(key) {
    return {
      path: key, id: key.split("/").at(-1), parent: { id: key.split("/").at(-2) },
      get: async () => snapshot(key),
      listCollections: async () => [...new Set([...records.keys()]
        .filter((k) => k.startsWith(`${key}/`))
        .map((k) => k.slice(key.length + 1).split("/")[0]))]
        .map((name) => collection(`${key}/${name}`)),
      delete: async (precondition) => {
        assert.equal(records.get(key)?.revision, precondition.lastUpdateTime.value);
        records.delete(key);
      },
    };
  }
  function collection(key, after = "", count = Infinity) {
    return {
      orderBy: () => collection(key, after, count),
      startAfter: (cursor) => collection(key, cursor.id, count),
      limit: (limit) => collection(key, after, limit),
      get: async () => {
        const docs = [...records.keys()].filter((k) =>
          k.startsWith(`${key}/`) && k.split("/").length === key.split("/").length + 1 &&
          k.split("/").at(-1) > after).sort().slice(0, count).map(snapshot);
        return { docs, size: docs.length };
      },
      listDocuments: async () => [...new Set([...records.keys()]
        .filter((k) => k.startsWith(`${key}/`))
        .map((k) => `${key}/${k.slice(key.length + 1).split("/")[0]}`))].map(ref),
    };
  }
  return {
    records, collection,
    batch: () => {
      const pending = [];
      return {
        delete: (document, precondition) => pending.push({ document, precondition }),
        commit: async () => {
          for (const item of pending) {
            assert.equal(records.get(item.document.path)?.revision,
              item.precondition.lastUpdateTime.value);
          }
          for (const item of pending) records.delete(item.document.path);
        },
      };
    },
    runTransaction: async (operation) => {
      const pending = [];
      await operation({
        get: async (document) => snapshot(document.path),
        set: (document, data) => pending.push({ document, data }),
      });
      for (const item of pending) {
        records.set(item.document.path, { data: item.data, revision: ++revision });
      }
    },
  };
}

test("inventory/apply preserves definitions and compatible history and removes only affected trees", async () => {
  const storedVersion = structuredClone(version);
  storedVersion.slots[0].prescription.reps = "8";
  storedVersion.slots[0].prescription.weight = "50 lb";
  const instance = { athleteId: "athlete", workoutTemplateId: "workout",
    workoutTemplateVersion: 1, status: "completed" };
  const db = memoryDatabase({
    "workoutTemplates/workout": { ownerId: "trainer", name: "Keep this" },
    "workoutTemplates/workout/workoutTemplateVersions/1": storedVersion,
    "workoutInstances/mixed": instance,
    "workoutInstances/mixed/slotResults/bench": {
      exerciseId: "instructions", mode: "reps", reps: "8", weight: "50 lb" },
    "workoutInstances/mixed/slotResults/climb": { climbingType: "freeClimbing" },
    "workoutInstances/safe": instance,
    "workoutInstances/safe/slotResults/bench": {
      exerciseId: "instructions", mode: "reps", reps: 8, weight: 0 },
    "workoutInstances/scheduled": { ...instance, status: "scheduled" },
    "workoutInstances/scheduled/completionDrafts/current": { athleteId: "athlete" },
    "workoutInstances/scheduled/completionDrafts/current/climbingInputs/climb": { rowCount: 0 },
    "programs/program": { ownerId: "trainer", name: "Keep program" },
    "exerciseTemplates/instructions": { ownerId: "trainer", name: "Keep instructions" },
    "users/athlete": { role: "athlete" },
  });
  const plan = await inventory(db);
  assert.equal(plan.updates.length, 1);
  assert.equal(plan.deletes.length, 2);
  await applyInventory(db, plan);
  assert.equal(db.records.has("workoutInstances/mixed"), false);
  assert.equal(db.records.has("workoutInstances/mixed/slotResults/climb"), false);
  assert.equal(db.records.has("workoutInstances/safe/slotResults/bench"), true);
  assert.equal(db.records.has("workoutInstances/scheduled"), true);
  assert.equal(db.records.has("workoutInstances/scheduled/completionDrafts/current"), false);
  assert.equal(db.records.has("workoutInstances/scheduled/completionDrafts/current/climbingInputs/climb"), false);
  assert.equal(db.records.get("workoutTemplates/workout").data.name, "Keep this");
  assert.equal(db.records.has("programs/program"), true);
  assert.equal(db.records.has("exerciseTemplates/instructions"), true);
  assert.equal(db.records.has("users/athlete"), true);
  const remaining = await inventory(db);
  assert.equal(remaining.updates.length, 0);
  assert.equal(remaining.deletes.length, 0);
});

test("stale snapshots cannot authorize a reset write", () => {
  assert.throws(() => unchanged({ updateTime: { isEqual: () => false } },
      { exists: true, updateTime: {} }), { name: "StateError" });
});

function snapshotHistory() {
  const slots = Array.from({ length: 50 }, (_, index) => ({
    slotId: `slot-${index}`, slotOrder: index, exerciseId: "exercise",
    blockSortOrder: 0, prescription: { mode: "reps" },
  }));
  const path = "workoutInstances/safe/validationSnapshots/generation";
  return {
    "workoutTemplates/workout": { ownerId: "trainer" },
    "workoutTemplates/workout/workoutTemplateVersions/1": {
      storageFormat: "typedWorkoutBlocksV1", slotCount: 50,
      blocks: [{ blockId: "strength", type: "standardExercise" }], slots,
    },
    "workoutInstances/safe": {
      athleteId: "athlete", workoutTemplateId: "workout", workoutTemplateVersion: 1,
      status: "completed", actualsStorageFormat: "validatedSnapshotV1",
      actualSnapshotId: "generation", actualSlotIds: slots.map((s) => s.slotId),
    },
    [path]: {
      kind: "completion", athleteId: "athlete", workoutTemplateId: "workout",
      workoutTemplateVersion: 1, slotCount: 50, slotIds: slots.map((s) => s.slotId),
    },
    [`${path}/checks/49`]: { index: 49 },
    ...Object.fromEntries(slots.map((s) => [`${path}/inputs/${s.slotId}`, {
      slotOrder: s.slotOrder, value: {
        exerciseId: s.exerciseId, slotOrder: s.slotOrder, mode: "reps", reps: 8, weight: 0,
      },
    }])),
  };
}

test("inventory/apply retains valid fifty-slot completion stored exclusively in a snapshot", async () => {
  const db = memoryDatabase(snapshotHistory());
  const plan = await inventory(db);
  assert.equal(plan.updates.length, 0);
  assert.equal(plan.deletes.length, 0);
  await applyInventory(db, plan);
  assert.equal(db.records.has("workoutInstances/safe"), true);
  assert.equal(db.records.has("workoutInstances/safe/validationSnapshots/generation/inputs/slot-49"), true);
});

test("missing/corrupt completion snapshots abort inventory without legacy fallback", async () => {
  const path = "workoutInstances/safe/validationSnapshots/generation";
  const mutations = [
    (records) => { delete records[path]; },
    (records) => { delete records[`${path}/inputs/slot-49`]; },
    (records) => { delete records[`${path}/checks/49`]; },
    (records) => { records[path].athleteId = "other"; },
    (records) => { records[path].slotIds[49] = "slot-0"; },
    (records) => { records[`${path}/inputs/slot-49`].slotOrder = 0; },
    (records) => { records[`${path}/inputs/slot-49`].value.reps = "8"; },
  ];
  for (const mutate of mutations) {
    const records = snapshotHistory();
    mutate(records);
    records["workoutInstances/safe/slotResults/slot-49"] = {
      exerciseId: "exercise", mode: "reps", reps: 8, weight: 0,
    };
    const db = memoryDatabase(records);
    await assert.rejects(inventory(db), {
      name: "StateError", message: /Missing or corrupt completion snapshot/,
    });
    assert.equal(db.records.has("workoutInstances/safe"), true);
  }
});
