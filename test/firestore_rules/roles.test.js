// Role checks for firestore.rules: owner / scorer / role-less legacy admin /
// unknown role / viewer. Runs against the local emulator only.
const { initializeTestEnvironment, assertSucceeds, assertFails } = require('@firebase/rules-unit-testing');
const { doc, setDoc, getDoc, updateDoc, deleteDoc, serverTimestamp } = require('firebase/firestore');
const fs = require('fs');

const results = [];
async function check(name, fn) {
  try { await fn(); results.push(['PASS', name]); } catch (e) { results.push(['FAIL', name + ' :: ' + String(e.message).split('\n')[0]]); }
}

(async () => {
  const env = await initializeTestEnvironment({
    projectId: 'demo-flow-test-roles',
    firestore: { rules: fs.readFileSync(process.env.RULES_FILE, 'utf8'), host: '127.0.0.1', port: Number(process.env.FIRESTORE_EMULATOR_HOST.split(':')[1]) },
  });
  await env.withSecurityRulesDisabled(async (ctx) => {
    const db = ctx.firestore();
    await setDoc(doc(db, 'admins/owner1'), { role: 'owner' });
    await setDoc(doc(db, 'admins/legacy1'), {}); // created before roles existed
    await setDoc(doc(db, 'admins/scorer1'), { role: 'scorer', sports: ['cricket'] });
    await setDoc(doc(db, 'admins/scorerNone'), { role: 'scorer' });
    await setDoc(doc(db, 'admins/scorerBoth'), { role: 'scorer', sports: ['cricket', 'badminton'] });
    await setDoc(doc(db, 'admins/boss1'), { role: 'boss', sports: ['cricket'] });
    await setDoc(doc(db, 'matches/mc'), { sport: 'cricket', status: 'live', season: 's1' });
    await setDoc(doc(db, 'matches/mb'), { sport: 'badminton', status: 'live', season: 's1' });
    await setDoc(doc(db, 'matches/mOld'), { status: 'upcoming', season: 's1' }); // no sport field
    await setDoc(doc(db, 'teams/t1'), { name: 'Old', sport: 'cricket' });
    await setDoc(doc(db, 'seasons/s1'), { label: 'S' });
    await setDoc(doc(db, 'config/announcement'), { text: 'hi' });
    await setDoc(doc(db, 'chatMessages/c1'), { text: 'x' });
    await setDoc(doc(db, 'presence/d1'), { deviceId: 'd1' });
  });
  const as = (uid) => env.authenticatedContext(uid).firestore();
  const both = as('scorerBoth'), owner = as('owner1'), legacy = as('legacy1'), scorer = as('scorer1'), scorerNone = as('scorerNone'), boss = as('boss1'), viewer = as('viewer1');
  const anon = env.unauthenticatedContext().firestore();

  const ball = (over = {}) => ({
    seq: 1, innings: 0, kind: 'ball', delivery: 'legal', runType: 'bat', runs: 1, boundary: 'none',
    wicket: null, completedRunsOverride: null, bowlerId: 'b1', acknowledgedFlags: [], createdAt: serverTimestamp(), ...over,
  });
  const edit = () => ({ ballSeq: 1, action: 'edit', editedAt: serverTimestamp() });
  const comment = () => ({ text: 'hello', createdAt: serverTimestamp() });

  // --- admin docs themselves
  await check('admin docs are never client-writable (owner)', () => assertFails(setDoc(doc(owner, 'admins/x'), { role: 'owner' })));
  await check('a scorer cannot promote itself', () => assertFails(updateDoc(doc(scorer, 'admins/scorer1'), { role: 'owner' })));
  await check('an admin can read its own doc', () => assertSucceeds(getDoc(doc(scorer, 'admins/scorer1'))));
  await check('an admin cannot read another admin doc', () => assertFails(getDoc(doc(scorer, 'admins/owner1'))));

  // --- matches
  await check('owner can update any match', () => assertSucceeds(updateDoc(doc(owner, 'matches/mb'), { scoreA: 1 })));
  await check('legacy role-less admin is an owner (update)', () => assertSucceeds(updateDoc(doc(legacy, 'matches/mb'), { scoreA: 2 })));
  await check('owner can update an old match with no sport field', () => assertSucceeds(updateDoc(doc(owner, 'matches/mOld'), { scoreA: 1 })));
  await check('scorer can update a match of its sport', () => assertSucceeds(updateDoc(doc(scorer, 'matches/mc'), { scoreA: 5, status: 'live' })));
  await check('scorer cannot update another sport\'s match', () => assertFails(updateDoc(doc(scorer, 'matches/mb'), { scoreA: 5 })));
  await check('scorer cannot change a match\'s sport', () => assertFails(updateDoc(doc(scorer, 'matches/mc'), { sport: 'badminton' })));
  await check('scorer cannot update a match with no sport', () => assertFails(updateDoc(doc(scorer, 'matches/mOld'), { scoreA: 1 })));
  await check('scorer cannot set a bad status', () => assertFails(updateDoc(doc(scorer, 'matches/mc'), { status: 'nonsense' })));
  await check('scorer with no sports cannot update', () => assertFails(updateDoc(doc(scorerNone, 'matches/mc'), { scoreA: 1 })));
  await check('unknown role cannot update', () => assertFails(updateDoc(doc(boss, 'matches/mc'), { scoreA: 1 })));
  await check('viewer cannot update scores', () => assertFails(updateDoc(doc(viewer, 'matches/mc'), { scoreA: 1 })));
  await check('viewers still react', () => assertSucceeds(updateDoc(doc(viewer, 'matches/mc'), { reactionCounts: { fire: 1 } })));
  await check('owner can create a match', () => assertSucceeds(setDoc(doc(owner, 'matches/new1'), { sport: 'cricket', status: 'upcoming' })));
  await check('scorer cannot create a match', () => assertFails(setDoc(doc(scorer, 'matches/new2'), { sport: 'cricket', status: 'upcoming' })));
  await check('scorer cannot delete a match', () => assertFails(deleteDoc(doc(scorer, 'matches/mc'))));
  await check('owner can delete a match', () => assertSucceeds(deleteDoc(doc(owner, 'matches/new1'))));

  // --- balls, audit trail, commentary
  const b = (db, m = 'mc', id = 'b000001') => doc(db, `matches/${m}/balls`, id);
  await check('scorer can add a ball to its sport', () => assertSucceeds(setDoc(b(scorer), ball())));
  await check('scorer can edit its ball', () => assertSucceeds(updateDoc(b(scorer), { runs: 2, kind: 'ball', seq: 1, innings: 0, delivery: 'legal', runType: 'bat', boundary: 'none' })));
  await check('scorer cannot add a ball to another sport\'s match', () => assertFails(setDoc(b(scorer, 'mb'), ball())));
  await check('scorer cannot add a ball to a missing match', () => assertFails(setDoc(b(scorer, 'ghost'), ball())));
  await check('scorer with no sports cannot add a ball', () => assertFails(setDoc(b(scorerNone, 'mc', 'b000002'), ball({ seq: 2 }))));
  await check('unknown role cannot add a ball', () => assertFails(setDoc(b(boss, 'mc', 'b000003'), ball({ seq: 3 }))));
  await check('owner can add a ball anywhere', () => assertSucceeds(setDoc(b(owner, 'mb', 'b000001'), ball())));
  await check('legacy admin can add a ball', () => assertSucceeds(setDoc(b(legacy, 'mc', 'b000004'), ball({ seq: 4 }))));
  await check('scorer still cannot write a malformed ball', () => assertFails(setDoc(b(scorer, 'mc', 'b000005'), ball({ seq: 5, runs: 99 }))));
  await check('scorer can delete (undo) a ball', () => assertSucceeds(deleteDoc(b(scorer, 'mc', 'b000004'))));
  const e = (db, m = 'mc', id = 'e1') => doc(db, `matches/${m}/ballEdits`, id);
  await check('scorer can write an audit entry for its sport', () => assertSucceeds(setDoc(e(scorer), edit())));
  await check('scorer cannot write an audit entry elsewhere', () => assertFails(setDoc(e(scorer, 'mb', 'e2'), edit())));
  await check('scorer can read the audit trail', () => assertSucceeds(getDoc(e(scorer))));
  await check('viewer cannot read the audit trail', () => assertFails(getDoc(e(viewer))));
  await check('scorer can post commentary on its sport', () => assertSucceeds(setDoc(doc(scorer, 'matches/mc/commentary/c1'), comment())));
  await check('scorer cannot post commentary on another sport', () => assertFails(setDoc(doc(scorer, 'matches/mb/commentary/c1'), comment())));
  await check('viewer cannot post commentary', () => assertFails(setDoc(doc(viewer, 'matches/mc/commentary/c2'), comment())));

  // --- a scorer who runs both sports (cricket + badminton)
  const pt = (over = {}) => ({ team: 'A', scoreA: 1, scoreB: 0, createdAt: serverTimestamp(), ...over });
  await check('cricket+badminton scorer can update a badminton match', () => assertSucceeds(updateDoc(doc(both, 'matches/mb'), { scoreA: 7, status: 'completed' })));
  await check('cricket+badminton scorer can update a cricket match', () => assertSucceeds(updateDoc(doc(both, 'matches/mc'), { scoreA: 9 })));
  await check('badminton scorer can log a live point', () => assertSucceeds(setDoc(doc(both, 'matches/mb/pointLog/p1'), pt())));
  await check('badminton scorer can post commentary', () => assertSucceeds(setDoc(doc(both, 'matches/mb/commentary/c9'), comment())));
  await check('a point-log entry needs a real timestamp', () => assertFails(setDoc(doc(both, 'matches/mb/pointLog/p2'), pt({ createdAt: new Date(2020, 1, 1) }))));
  await check('point-log entries are never edited', () => assertFails(updateDoc(doc(both, 'matches/mb/pointLog/p1'), { scoreA: 50 })));
  await check('cricket-only scorer cannot log a badminton point', () => assertFails(setDoc(doc(scorer, 'matches/mb/pointLog/p3'), pt())));
  await check('both-sports scorer still cannot create a match', () => assertFails(setDoc(doc(both, 'matches/new3'), { sport: 'badminton', status: 'upcoming' })));
  await check('both-sports scorer still cannot edit a team', () => assertFails(updateDoc(doc(both, 'teams/t1'), { name: 'X' })));

  // --- owner-only collections
  await check('owner can edit a team', () => assertSucceeds(updateDoc(doc(owner, 'teams/t1'), { name: 'New' })));
  await check('legacy admin can edit a team', () => assertSucceeds(updateDoc(doc(legacy, 'teams/t1'), { name: 'New2' })));
  await check('scorer cannot edit a team', () => assertFails(updateDoc(doc(scorer, 'teams/t1'), { name: 'X' })));
  await check('scorer cannot create a team', () => assertFails(setDoc(doc(scorer, 'teams/t2'), { name: 'X' })));
  await check('scorer cannot delete a team', () => assertFails(deleteDoc(doc(scorer, 'teams/t1'))));
  await check('owner can edit a season', () => assertSucceeds(updateDoc(doc(owner, 'seasons/s1'), { label: 'T' })));
  await check('scorer cannot edit a season', () => assertFails(updateDoc(doc(scorer, 'seasons/s1'), { label: 'T' })));
  await check('scorer cannot create a season', () => assertFails(setDoc(doc(scorer, 'seasons/s2'), { label: 'T' })));
  await check('owner can write config', () => assertSucceeds(setDoc(doc(owner, 'config/announcement'), { text: 'a' })));
  await check('scorer cannot write config', () => assertFails(setDoc(doc(scorer, 'config/announcement'), { text: 'b' })));
  await check('scorer cannot switch chat off', () => assertFails(setDoc(doc(scorer, 'config/chatSettings'), { enabled: false })));
  await check('everyone can still read config', () => assertSucceeds(getDoc(doc(anon, 'config/announcement'))));
  await check('owner can moderate chat', () => assertSucceeds(deleteDoc(doc(owner, 'chatMessages/c1'))));
  await check('scorer cannot moderate chat', () => assertFails(deleteDoc(doc(scorer, 'chatMessages/c1'))));
  await check('owner can read presence counts', () => assertSucceeds(getDoc(doc(owner, 'presence/d1'))));
  await check('scorer cannot read presence', () => assertFails(getDoc(doc(scorer, 'presence/d1'))));

  await env.cleanup();
  let fail = 0;
  for (const [s, n] of results) { if (s === 'FAIL') fail++; console.log(`${s}  ${n}`); }
  console.log(`\n${results.length - fail}/${results.length} passed`);
  process.exit(fail ? 1 : 0);
})();
