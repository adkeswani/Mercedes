"use strict";

const path = require("node:path");
const fs = require("node:fs");

const PRODUCTION_PROJECT = "mercedes-app-11ce2";

class StateError extends Error {
  constructor(message) { super(message); this.name = "StateError"; }
}

function verifyOwnership(data, owner, field = "ownerId") {
  const actual = data[field] ?? (field === "ownerId" ? data.createdBy : undefined);
  if (!owner || actual !== owner) {
    throw new StateError(`Reset ownership mismatch (${field})`);
  }
}

function clearIncompatiblePrescriptions(value) {
  if (Array.isArray(value)) {
    const results = value.map(clearIncompatiblePrescriptions);
    return { value: results.map((r) => r.value), changed: results.some((r) => r.changed) };
  }
  if (!value || Object.getPrototypeOf(value) !== Object.prototype) {
    return { value, changed: false };
  }
  let changed = false;
  const cleaned = {};
  for (const [key, child] of Object.entries(value)) {
    if (["reps", "weight"].includes(key) && child != null &&
        (!Number.isSafeInteger(child) || child < (key === "reps" ? 1 : 0))) {
      cleaned[key] = null;
      changed = true;
    } else {
      const result = clearIncompatiblePrescriptions(child);
      cleaned[key] = result.value;
      changed ||= result.changed;
    }
  }
  return { value: cleaned, changed };
}

function genericSlots(version, childSlots = []) {
  if (version.storageFormat === "typedWorkoutBlocksV1") {
    if (!Array.isArray(version.blocks)) {
      throw new StateError("Typed workout has no block manifest");
    }
    const slots = Array.isArray(version.slots) ? version.slots : childSlots;
    return slots.filter((slot) => {
      const block = version.blocks[slot.blockSortOrder] ??
        version.blocks.find((b) => b.blockId === slot.blockId);
      if (!block) throw new StateError("Pinned activity block is unavailable");
      return ["standardExercise", "circuit"].includes(block.type) &&
        slot.prescription?.mode === "reps";
    });
  }
  const fromSubcollection = version.storageFormat === "exercisePrescriptionSubcollection";
  const rawSlots = fromSubcollection ? [...childSlots].sort((a, b) =>
    (a.sortOrder ?? 0) - (b.sortOrder ?? 0)) : (version.exercises ?? []);
  const slots = rawSlots.map((slot, index) => ({
    ...slot, slotId: slot.slotId ??
      `legacy-slot-${fromSubcollection ? slot.sortOrder ?? index : index}`,
  }));
  return slots.filter((slot) => (slot.prescription?.mode ?? slot.mode ?? "reps") === "reps");
}

function incompatibleCompletion(instance, version, results, childSlots = []) {
  const slots = genericSlots(version, childSlots);
  const inline = instance.actualsBySlot ?? {};
  const legacy = Array.isArray(instance.actuals) ? instance.actuals : [];
  for (const slot of slots) {
    const slotId = slot.slotId ?? `legacy-slot-${slot.sortOrder ?? 0}`;
    let result = results.find((r) => r.id === slotId)?.data ?? inline[slotId];
    if (!result) {
      const candidates = legacy.filter((r) => r.exerciseId === slot.exerciseId);
      if (candidates.length === 1 &&
          slots.filter((s) => s.exerciseId === slot.exerciseId).length === 1) {
        result = candidates[0];
      }
    }
    if (!result || result.exerciseId !== slot.exerciseId ||
        result.mode !== "reps" ||
        (result.setResults != null ? !validRecordedSets(result) :
          (!Number.isSafeInteger(result.reps) || result.reps < 0 ||
           !Number.isSafeInteger(result.weight) || result.weight < 0)) ||
        (result.sets != null && (!Number.isSafeInteger(result.sets) || result.sets < 1))) {
      return true;
    }
  }
  // Also remove incompatible legacy result payloads even if a slot was removed.
  return [...results.map((r) => r.data), ...Object.values(inline), ...legacy]
    .some((r) => !r.climbingType &&
      ((r.setResults != null && !validRecordedSets(r)) ||
       (r.reps != null && (!Number.isSafeInteger(r.reps) || r.reps < 0)) ||
       (r.weight != null && (!Number.isSafeInteger(r.weight) || r.weight < 0))));
}

function validRecordedSets(result) {
  return typeof result.setResults === "string" &&
    /^(0|[1-9][0-9]{0,14}):(0|[1-9][0-9]{0,14})(\|(0|[1-9][0-9]{0,14}):(0|[1-9][0-9]{0,14}))*$/.test(result.setResults) &&
    result.mode === "reps" &&
    ["sets", "reps", "weight", "durationSeconds", "roundsCompleted", "attempts", "sent"]
      .every((key) => result[key] == null);
}

async function allDocuments(collection) {
  const documents = [];
  let cursor;
  for (;;) {
    const query = cursor ? collection.orderBy("__name__").startAfter(cursor) :
      collection.orderBy("__name__");
    const page = await query.limit(100).get();
    documents.push(...page.docs);
    if (page.size < 100) return documents;
    cursor = page.docs.at(-1);
  }
}

async function descendants(ref) {
  const documents = [];
  for (const collection of await ref.listCollections()) {
    // listDocuments includes missing parents with surviving grandchildren.
    for (const child of await collection.listDocuments()) {
      const snapshot = await child.get();
      if (snapshot.exists) documents.push(snapshot);
      documents.push(...await descendants(child));
    }
  }
  return documents;
}

function completionSnapshotResults(instance, children, pinned) {
  const data = instance.data();
  const fail = () => { throw new StateError(`Missing or corrupt completion snapshot for ${instance.id}`); };
  if (!pinned || typeof data.actualSnapshotId !== "string" ||
      !data.actualSnapshotId || data.actualSnapshotId.includes("/")) fail();
  const path = `${instance.ref.path}/validationSnapshots/${data.actualSnapshotId}`;
  const header = children.find((doc) => doc.ref.path === path)?.data();
  if (!header || header.kind !== "completion" ||
      header.athleteId !== data.athleteId ||
      header.workoutTemplateId !== data.workoutTemplateId ||
      header.workoutTemplateVersion !== data.workoutTemplateVersion ||
      pinned.version.storageFormat !== "typedWorkoutBlocksV1" ||
      header.slotCount !== pinned.version.slotCount ||
      !Number.isSafeInteger(header.slotCount) || header.slotCount <= 9 || header.slotCount > 50 ||
      !Array.isArray(header.slotIds) ||
      header.slotIds.some((id) => typeof id !== "string" || !id || id.includes("/")) ||
      new Set(header.slotIds).size !== header.slotIds.length ||
      !Array.isArray(data.actualSlotIds) ||
      JSON.stringify(header.slotIds) !== JSON.stringify(data.actualSlotIds) ||
      !Array.isArray(pinned.version.slots) ||
      pinned.version.slots.length !== header.slotCount ||
      !children.some((doc) => doc.ref.path === `${path}/checks/${header.slotCount - 1}` &&
        doc.data().index === header.slotCount - 1)) fail();
  const results = header.slotIds.map((id) => {
    const slot = pinned.version.slots.find((slot) => slot.slotId === id);
    const input = children.find((doc) => doc.ref.path === `${path}/inputs/${id}`)?.data();
    if (!slot || !input || input.slotOrder !== slot.slotOrder ||
        !input.value || Object.getPrototypeOf(input.value) !== Object.prototype ||
        input.value.exerciseId !== slot.exerciseId ||
        input.value.slotOrder !== slot.slotOrder) fail();
    return { id, data: input.value };
  });
  if (incompatibleCompletion({}, pinned.version, results, pinned.slots)) fail();
  return results;
}

async function inventory(db) {
  const updates = [];
  const deletes = [];
  const versions = new Map();
  let templates = 0;
  for (const template of await allDocuments(db.collection("workoutTemplates"))) {
    templates++;
    const owner = template.data().ownerId ?? template.data().createdBy;
    const children = await descendants(template.ref);
    for (const doc of [template, ...children]) {
      const result = clearIncompatiblePrescriptions(doc.data());
      if (result.changed) {
        verifyOwnership(template.data(), owner);
        if (doc.data().ownerId != null) verifyOwnership(doc.data(), owner);
        updates.push({ doc, data: result.value, template, owner });
      }
      if (doc.ref.parent.id === "workoutTemplateVersions") {
        const slots = children.filter((s) =>
          s.ref.path.startsWith(`${doc.ref.path}/exerciseSlots/`) ||
          s.ref.path.startsWith(`${doc.ref.path}/exercisePrescriptions/`))
          .map((s) => s.data());
        versions.set(`${template.id}/${doc.id}`, { version: doc.data(), slots });
      }
    }
  }
  for (const instance of await allDocuments(db.collection("workoutInstances"))) {
    const data = instance.data();
    const pinned = versions.get(`${data.workoutTemplateId}/${data.workoutTemplateVersion}`);
    const children = await descendants(instance.ref);
    const results = data.status === "completed" &&
      data.actualsStorageFormat === "validatedSnapshotV1"
      ? completionSnapshotResults(instance, children, pinned)
      : children.filter((d) => d.ref.parent.id === "slotResults")
        .map((d) => ({ id: d.id, data: d.data() }));
    if (!pinned) {
      if (results.some((r) => clearIncompatiblePrescriptions(r.data).changed) ||
          clearIncompatiblePrescriptions(data.actuals ?? data.actualsBySlot ?? {}).changed) {
        throw new StateError("Incompatible instance has no pinned workout; reset cannot guess its scope");
      }
      continue;
    }
    const affectedCompletion = data.status === "completed" &&
      incompatibleCompletion(data, pinned.version, results, pinned.slots);
    const drafts = children.filter((d) => d.ref.parent.id === "completionDrafts");
    const affectedDrafts = genericSlots(pinned.version, pinned.slots).length > 0 && drafts.length > 0;
    if (affectedCompletion || affectedDrafts) {
      verifyOwnership(data, data.athleteId, "athleteId");
      if (affectedCompletion) {
        deletes.push({ root: instance, children, athleteId: data.athleteId, kind: "completion" });
      } else {
        for (const draft of drafts) {
          verifyOwnership(draft.data(), data.athleteId, "athleteId");
          deletes.push({
            root: draft,
            children: children.filter((d) => d.ref.path.startsWith(`${draft.ref.path}/`)),
            athleteId: data.athleteId, instance, kind: "draft",
          });
        }
      }
    }
  }
  return { updates, deletes, templates };
}

function summary(plan) {
  return {
    project: PRODUCTION_PROJECT,
    templatesInspected: plan.templates,
    prescriptionDocumentsCleared: plan.updates.length,
    completionsDeleted: plan.deletes.filter((d) => d.kind === "completion").length,
    standaloneDraftsDeleted: plan.deletes.filter((d) => d.kind === "draft").length,
    descendantDocumentsDeleted: plan.deletes.reduce((n, d) => n + d.children.length, 0),
  };
}

function unchanged(before, after) {
  if (!after.exists || !before.updateTime.isEqual(after.updateTime)) {
    throw new StateError("Record changed during reset; refusing a stale write");
  }
}

async function applyInventory(db, plan) {
  for (const item of plan.deletes) {
    const live = await item.root.ref.get();
    unchanged(item.root, live);
    const instance = item.instance ? await item.instance.ref.get() : live;
    verifyOwnership(instance.data(), item.athleteId, "athleteId");
    for (let offset = 0; offset < item.children.length; offset += 400) {
      unchanged(item.root, await item.root.ref.get());
      const batch = db.batch();
      for (const child of item.children.slice(offset, offset + 400)) {
        batch.delete(child.ref, { lastUpdateTime: child.updateTime });
      }
      await batch.commit();
    }
    await item.root.ref.delete({ lastUpdateTime: item.root.updateTime });
  }
  for (const item of plan.updates) {
    await db.runTransaction(async (transaction) => {
      const template = await transaction.get(item.template.ref);
      verifyOwnership(template.data(), item.owner);
      const live = await transaction.get(item.doc.ref);
      unchanged(item.doc, live);
      transaction.set(item.doc.ref, item.data);
    });
  }
}

async function createContext(project) {
  if (project !== PRODUCTION_PROJECT || process.env.FIRESTORE_EMULATOR_HOST) {
    throw new StateError("Production reset requires the exact project and no emulator");
  }
  const root = path.resolve(__dirname, "..");
  const admin = require(path.join(root, "functions", "node_modules", "firebase-admin"));
  if (process.env.GOOGLE_APPLICATION_CREDENTIALS) {
    const document = JSON.parse(fs.readFileSync(process.env.GOOGLE_APPLICATION_CREDENTIALS, "utf8"));
    if (document.project_id !== project) throw new StateError("Credential project mismatch");
    const app = admin.initializeApp({
      projectId: project, credential: admin.credential.applicationDefault(),
    }, `activity-reset-${process.pid}`);
    return { db: app.firestore(), close: () => app.delete() };
  } else {
    const auth = require(path.join(process.env.APPDATA, "npm", "node_modules", "firebase-tools", "lib", "auth.js"));
    const account = auth.getGlobalDefaultAccount();
    if (!account || auth.getAdditionalAccounts().length > 0) {
      throw new StateError("A single unambiguous Firebase CLI account is required");
    }
    const { OAuth2Client } = require(path.join(root, "functions", "node_modules", "google-auth-library"));
    const authClient = new OAuth2Client();
    authClient.refreshHandler = async () => {
      const token = await auth.getAccessToken(account.tokens.refresh_token,
          ["https://www.googleapis.com/auth/cloud-platform"]);
      return { access_token: token.access_token, expiry_date: token.expires_at };
    };
    const token = await authClient.refreshHandler();
    authClient.setCredentials(token);
    const db = new admin.firestore.Firestore({ projectId: project, authClient });
    return { db, close: () => db.terminate() };
  }
}

async function main() {
  const projectIndex = process.argv.indexOf("--project");
  const project = projectIndex < 0 ? null : process.argv[projectIndex + 1];
  const apply = process.argv.includes("--apply");
  if (apply && !process.argv.includes("--allow-production")) {
    throw new StateError("Applying the reset requires --allow-production");
  }
  const context = await createContext(project);
  try {
    const plan = await inventory(context.db);
    console.log(JSON.stringify({ mode: apply ? "apply" : "inventory", ...summary(plan) }));
    if (apply) {
      await applyInventory(context.db, plan);
      const remaining = await inventory(context.db);
      if (remaining.updates.length || remaining.deletes.length) {
        throw new StateError("Incompatible data remains after cleanup");
      }
      console.log(JSON.stringify({ verified: true, ...summary(plan) }));
    }
  } finally {
    await context.close();
  }
}

module.exports = {
  clearIncompatiblePrescriptions, genericSlots, incompatibleCompletion,
  verifyOwnership, inventory, applyInventory, summary, unchanged,
};
if (require.main === module) {
  main().catch((error) => { console.error(`Activity reset failed: ${error.message}`); process.exitCode = 1; });
}
