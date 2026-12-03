/* File purpose: Canonical deterministic story automation shared by web, Node and JSCore.
 * Primary API: normalization/evaluation helpers and settleCommittedTurn.
 * I/O: none. Mutations affect only supplied state/facts/scene bags. IDs and live
 * chance/luck/encounter operations are explicitly injected by the host adapter.
 * Replay restores recorded outcomes and never calls the live trigger operation. */
(function(root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.StoryBlocksMechanics = api;
}(typeof globalThis !== 'undefined' ? globalThis : this, function() {
  'use strict';

  const VERSION = 1;
  const ACHIEVEMENT_FLAG_PREFIX = 'ach:';
  const ENDING_FLAG_PREFIX = 'end:';
  const ACH_PROGRESS_PREFIX = 'ach_prog:';
  const PLOT_OVERDUE_GRACE = 3;
  const RESOLVES_WHEN_KINDS = new Set(['flag', 'var', 'rel', 'meter']);
  const ACHIEVEMENT_REQ_KINDS = new Set(['var', 'rel', 'flag', 'item', 'plotPoint', 'count']);
  const STRUCTURAL_ARC_ROLES = new Set(['midpoint', 'dark_moment', 'climax', 'payoff']);
  const ENDING_KINDS = new Set(['victory', 'failure', 'ending']);
  const ENDING_REQ_KINDS = new Set(['var', 'rel', 'flag', 'item', 'plotPoint']);

  function compareVar(current, op, target) {
    switch (op) {
      case '>=': return Number(current) >= Number(target);
      case '>': return Number(current) > Number(target);
      case '<=': return Number(current) <= Number(target);
      case '<': return Number(current) < Number(target);
      case 'is': return !!current === !!target;
      case '==':
      default: return current === target || Number(current) === Number(target);
    }
  }

  function inferPeriodFromTimeOfDay(tod) {
    const t = String(tod || '').toLowerCase();
    if (!t) return '';
    if (/\b(midnight|night|late[\s-]?night)\b/.test(t)) return 'night';
    if (/\b(evening|dusk|sunset|twilight|after[\s-]?dark)\b/.test(t)) return 'evening';
    if (/\b(afternoon|midday|noon|lunch)\b/.test(t)) return 'afternoon';
    if (/\b(morning|dawn|sunrise|breakfast|brunch)\b/.test(t)) return 'morning';
    return '';
  }

  function normalizeEncounterOutcome(value) {
    if (!value || typeof value.id !== 'string' || typeof value.guidance !== 'string') return null;
    const id = value.id.trim(); const guidance = value.guidance.trim();
    return id && guidance ? { id, guidance } : null;
  }

  function normalizeEncounterTable(raw) {
    if (!Array.isArray(raw)) return [];
    return raw.map((row) => {
      if (!row || typeof row !== 'object') return null;
      const id = String(row.id || '').trim();
      const guidance = String(row.guidance || row.consequence || '').trim();
      if (!id || !guidance) return null;
      const when = (row.when && typeof row.when === 'object') ? row.when : {};
      return {
        id,
        guidance,
        chance: Math.max(0, Math.min(1, Number.isFinite(Number(row.chance)) ? Number(row.chance) : 0.25)),
        cooldown: Math.max(0, Math.floor(Number(row.cooldown) || 0)),
        maxFires: Math.max(0, Math.floor(Number(row.maxFires) || 0)),
        weight: Math.max(0.01, Number(row.weight) || 1),
        when: {
          location: when.location != null ? String(when.location).trim() : '',
          timeOfDay: when.timeOfDay != null ? String(when.timeOfDay).trim() : '',
          period: when.period != null ? String(when.period).trim().toLowerCase() : '',
          charPresent: when.charPresent != null ? String(when.charPresent).trim() : '',
          flag: when.flag != null ? String(when.flag).trim() : '',
          var: when.var != null ? String(when.var).trim() : '',
          rel: when.rel && typeof when.rel === 'object' ? when.rel : null,
        },
      };
    }).filter(Boolean);
  }

  function encounterWhenMet(when, state) {
    if (!when || !state) return true;
    const loc = String((state.world && state.world.locationName) || '').toLowerCase();
    const tod = String((state.world && state.world.timeOfDay) || '').toLowerCase();
    const period = String((state.world && state.world.period) || '').toLowerCase()
      || inferPeriodFromTimeOfDay(tod);
    if (when.location && !loc.includes(String(when.location).toLowerCase())) return false;
    if (when.timeOfDay && !tod.includes(String(when.timeOfDay).toLowerCase())) return false;
    if (when.period && period !== String(when.period).toLowerCase()) return false;
    if (when.charPresent) {
      const key = String(when.charPresent);
      const rec = state.world && state.world.characters && state.world.characters[key];
      if (!(rec && rec.present)) {
        // Case-insensitive name match against present cast.
        const hit = Object.keys((state.world && state.world.characters) || {}).some((n) => (
          n.toLowerCase() === key.toLowerCase() && state.world.characters[n] && state.world.characters[n].present
        ));
        if (!hit) return false;
      }
    }
    if (when.flag) {
      const v = state.vars && state.vars[when.flag];
      if (!(v && v.value === true)) return false;
    }
    if (when.var) {
      const v = state.vars && state.vars[when.var];
      if (v == null) return false;
    }
    if (when.rel && when.rel.name) {
      const bond = state.relationships && state.relationships[when.rel.name];
      const op = String(when.rel.op || '>=');
      const want = Number(when.rel.value);
      if (!Number.isFinite(want) || !compareVar(bond != null ? bond : 0, op, want)) return false;
    }
    return true;
  }

  function achievementFlagName(id) { return ACHIEVEMENT_FLAG_PREFIX + id; }

  function isAchievementVar(name) {
    const n = String(name || '').toLowerCase();
    return n.indexOf(ACHIEVEMENT_FLAG_PREFIX) === 0 || n.indexOf(ACH_PROGRESS_PREFIX) === 0;
  }

  function isReservedEngineVar(name) {
    if (isAchievementVar(name)) return true;
    const n = String(name || '').trim().toLowerCase();
    if (n === 'ending_ready') return true;
    if (n.indexOf(ENDING_FLAG_PREFIX) === 0) return true;
    return false;
  }

  function deriveUnlockedAchievements(st) {
    if (!st || !st.vars) return;
    st.achievements = st.achievements || { unlocked: {}, progress: {} };
    Object.keys(st.vars).forEach((name) => {
      if (name.indexOf(ACHIEVEMENT_FLAG_PREFIX) === 0 && st.vars[name] && st.vars[name].value) {
        st.achievements.unlocked[name.slice(ACHIEVEMENT_FLAG_PREFIX.length)] = true;
      } else if (name.indexOf(ACH_PROGRESS_PREFIX) === 0 && st.vars[name] && typeof st.vars[name].value === 'number') {
        // Count-style progress replays as a var; rebuild the live tally on reopen so a
        // partial "do X N times" achievement doesn't reset to 0 every session.
        st.achievements.progress[name.slice(ACH_PROGRESS_PREFIX.length)] = st.vars[name].value;
      }
    });
  }

  function achievementIdsMet(st, facts, plotHitIds) {
    const out = new Set();
    if (!st || typeof st.achievementMet !== 'function') return out;
    const defs = (facts && Array.isArray(facts.achievements)) ? facts.achievements : [];
    defs.forEach((a) => {
      if (!a || !a.id || (st.achievements && st.achievements.unlocked && st.achievements.unlocked[a.id])) return;
      if (st.achievementMet(a.requirement, facts, plotHitIds, a.id, { dryRun: true })) out.add(a.id);
    });
    return out;
  }

  function toastableAchievements(unlocked, baselineIds) {
    const base = baselineIds || new Set();
    return (Array.isArray(unlocked) ? unlocked : []).filter((a) => a && a.id && !base.has(a.id));
  }

  function normalizeGrant(g) {
    if (!g || !g.name || !String(g.name).trim()) return null;
    const name = String(g.name).trim();
    // Plot/achievement reward grants must not mint reserved engine vars either.
    if (isReservedEngineVar(name)) return null;
    const out = { name, op: g.op === 'add' ? 'add' : 'set', value: g.value };
    if (g.desc != null && String(g.desc).trim()) out.desc = String(g.desc).trim();
    return out;
  }

  function normalizePlotTiming(raw) {
    if (!raw || raw.kind !== 'relative' || Object.keys(raw).some(key => !['kind', 'fraction'].includes(key)) || typeof raw.fraction !== 'number' || !Number.isFinite(raw.fraction)
      || raw.fraction < 0 || raw.fraction > 1) return null;
    return { kind: 'relative', fraction: raw.fraction };
  }

  // Authored relative timing stays separate from the legacy absolute `at`.
  // Opening captures the old deadline as lifecycle state; changing length later
  // can move only the beats that have not opened yet. Sandbox has no deadline.
  function effectivePlotDeadline(point, facts) {
    if (!point) return 0;
    if (!point.timing || point.timing.kind !== 'relative') return typeof point.at === 'number' && point.at >= 1 ? point.at : 0;
    const timing = normalizePlotTiming(point.timing);
    if (!timing || storyEndingMode(facts) === 'sandbox') return 0;
    if (point.opened && Number.isFinite(point.deadlineAtOpen) && point.deadlineAtOpen >= 0) return point.deadlineAtOpen;
    const target = Number(facts && facts.targetScenes);
    if (!['arc', 'authored'].includes(storyEndingMode(facts)) || !Number.isFinite(target) || target < 1) return 0;
    return Math.max(1, Math.min(Math.floor(target), Math.round(target * timing.fraction)));
  }

  function plotEscalation(p, sceneNumber, targetScenes, facts) {
    if (!p || p.fired) return 'none';
    const relative = p.timing && p.timing.kind === 'relative';
    const authoredDeadline = effectivePlotDeadline(p, facts || { targetScenes, endingMode: 'arc' });
    if (relative && !authoredDeadline) return 'none';
    const deadline = authoredDeadline || Math.max(1, Math.round((Number(targetScenes) || 0) * 0.75));
    const rw = p.resolvesWhen || { kind: 'narrator' };
    // A narrator-kind point with an explicit expiry gets that much rope past its
    // deadline instead of the default grace (the author asked for the window).
    const grace = (rw.kind === 'narrator' && Number(p.expiresAfter) >= 1)
      ? Math.round(Number(p.expiresAfter))
      : PLOT_OVERDUE_GRACE;
    if (sceneNumber >= deadline + grace) return 'force';
    if (sceneNumber >= deadline) return 'must-address';
    return 'none';
  }

  function normalizePlotPoint(p, createId) {
    if (!p || !p.beat) return null;
    // `at` is a 1-based scene deadline; 0 means "anytime" (no pinned scene), the
    // preferred default. The string "any" (or anything non-numeric / < 1) maps to 0.
    const at = typeof p.at === 'number' ? p.at : parseInt(p.at, 10);
    const strength = p.strength === 'guide' ? 'guide' : 'forced';
    const resolvesWhen = normalizeResolvesWhen(p.resolvesWhen);
    const staged = resolvesWhen.kind !== 'narrator';
    const mRaw = Number(p.minScenesOpen);
    const minScenesOpen = (Number.isFinite(mRaw) && mRaw >= 0) ? Math.round(mRaw) : (strength === 'guide' ? 0 : 2);
    // Escape hatch: force-resolve this many scenes after opening so an unmeetable
    // condition can't strand the arc. A FORCED + STAGED thread defaults to a finite
    // window (floor + 6), not 0, because the seed REQUIRES forced beats to carry a
    // machine condition and models routinely emit ones that never trigger — a
    // never-expiring forced thread would soft-block the ENDING LOCK. 0 = never expire.
    const eRaw = Number(p.expiresAfter);
    const timing = normalizePlotTiming(p.timing);
    const expiresAfter = (Number.isFinite(eRaw) && eRaw >= 1) ? Math.round(eRaw)
      : (staged && strength === 'forced' ? minScenesOpen + 6 : 0);
    return {
      id: p.id || ('pp-' + requiredId(createId)),
      at: timing ? 0 : Number.isFinite(at) && at >= 1 ? at : 0,
      ...(timing ? { timing } : {}),
      beat: String(p.beat).trim(),
      // Descriptive structural label (call_to_adventure / threshold / midpoint /
      // dark_moment / climax / payoff). Steers pacing only — it NEVER gates firing,
      // so evaluatePlotPoints + the commit fire-site need no change.
      role: p.role != null ? String(p.role).trim().toLowerCase().replace(/\s+/g, '_') : '',
      strength,
      // Lifecycle: a plot point OPENS (its initiating beat lands) then later RESOLVES
      // (the thread completes). `fired` keeps its meaning of RESOLVED/done so existing
      // requires{plotPoint} + achievement gating is unchanged. `opened`/`resolved`
      // (with their scene stamps) drive the open→resolve split. All reset on replay.
      fired: false,
      opened: false,
      openedAt: 0,
      resolved: false,
      resolvedAt: 0,
      // When the thread CLOSES. A machine condition (flag/var/rel/meter) the play
      // reaches, or {kind:'narrator'} (the default + legacy) = the narrator judges it
      // done by reporting the id in plotPointsHit. The whole feature: the beat is the
      // INITIATION; completion is tracked here so a thread spans scenes.
      resolvesWhen,
      minScenesOpen,
      expiresAfter,
      // Author-scripted state writes applied when this point RESOLVES (deterministic,
      // engine-owned), feeding the same vars that choice `requires` + threshold
      // triggers read. Empty by default. See grantsFromFired + the live fire site.
      grants: Array.isArray(p.grants) ? p.grants.map(normalizeGrant).filter(Boolean) : [],
    };
  }

  function normalizeResolvesWhen(rw) {
    if (!rw || typeof rw !== 'object') return { kind: 'narrator' };
    const kind = String(rw.kind || '').trim().toLowerCase();
    if (!RESOLVES_WHEN_KINDS.has(kind)) return { kind: 'narrator' };
    const name = rw.name != null ? String(rw.name).trim() : '';
    if (!name) return { kind: 'narrator' };
    const out = { kind, name };
    if (rw.op != null) out.op = String(rw.op).trim();
    if (rw.value != null) out.value = rw.value;
    if (kind === 'meter' && rw.axis != null) out.axis = String(rw.axis).trim().toLowerCase();
    return out;
  }

  function normalizeTargetScenes(raw, plotPoints) {
    const n = Number(raw);
    let v = Number.isFinite(n) && n >= 1 ? Math.round(n) : 0;
    let lastForced = 0;
    (plotPoints || []).forEach((p) => {
      if (p && p.strength === 'forced' && typeof p.at === 'number' && p.at > lastForced) lastForced = p.at;
    });
    if (!v) v = lastForced ? lastForced + 4 : 16;
    if (lastForced && v < lastForced + 1) v = lastForced + 4; // budget must outlast the last forced deadline
    return Math.max(8, Math.min(50, v));
  }

  function relinkPlotPointAchievements(plotPoints, achievements) {
    const pts = Array.isArray(plotPoints) ? plotPoints.filter((p) => p && p.id) : [];
    if (!pts.length || !Array.isArray(achievements)) return achievements || [];
    const byId = new Map(pts.map((p) => [String(p.id), p]));
    const byBeat = new Map();
    pts.forEach((p) => {
      const beat = String(p.beat || '').trim().toLowerCase();
      if (beat && !byBeat.has(beat)) byBeat.set(beat, p);
    });
    const slug = (s) => String(s || '').trim().toLowerCase().replace(/\s+/g, '_').replace(/[^a-z0-9_-]/g, '');
    return achievements.map((a) => {
      if (!a || !a.requirement || a.requirement.kind !== 'plotPoint') return a;
      const raw = String(a.requirement.name || '').trim();
      if (!raw) return a;
      if (byId.has(raw) || byId.has(slug(raw))) {
        const hit = byId.get(raw) || byId.get(slug(raw));
        return { ...a, requirement: { ...a.requirement, name: String(hit.id) } };
      }
      const beatHit = byBeat.get(raw.toLowerCase()) || byBeat.get(slug(raw).replace(/_/g, ' '));
      if (beatHit) return { ...a, requirement: { ...a.requirement, name: String(beatHit.id) } };
      // Slug-of-beat match (models often emit "the_confession" for beat "The confession").
      let found = null;
      pts.forEach((p) => {
        if (found) return;
        if (slug(p.beat) === slug(raw) || slug(p.id) === slug(raw)) found = p;
      });
      if (found) return { ...a, requirement: { ...a.requirement, name: String(found.id) } };
      return a;
    });
  }

  function normalizeAchievement(a) {
    if (!a || !a.id || !String(a.id).trim()) return null;
    const title = String(a.title || a.id).trim();
    if (!title) return null;
    const req = a.requirement || {};
    const kind = ACHIEVEMENT_REQ_KINDS.has(req.kind) ? req.kind : null;
    if (!kind || !req.name || !String(req.name).trim()) return null;
    const out = {
      id: String(a.id).trim().toLowerCase().replace(/\s+/g, '_').replace(/[^a-z0-9_-]/g, ''),
      title,
      desc: String(a.desc || '').trim(),
      hidden: !!a.hidden,
      requirement: { kind, name: String(req.name).trim() },
    };
    if (!out.id) return null;
    if (req.op != null) out.requirement.op = String(req.op);
    if (req.value !== undefined) out.requirement.value = req.value;
    if (req.subValue !== undefined) out.requirement.subValue = req.subValue;
    if (req.count != null) out.requirement.count = Number(req.count) || 1;
    if (Array.isArray(a.reward)) {
      const reward = a.reward.map(normalizeGrant).filter(Boolean);
      if (reward.length) out.reward = reward;
    }
    return out;
  }

  function grantsFromFired(fired) {
    const out = [];
    (fired || []).forEach((p) => { if (p && Array.isArray(p.grants)) out.push(...p.grants); });
    return out;
  }

  function missingReplayGrants(resolved, recordedChanges) {
    const grants = grantsFromFired(resolved);
    if (!grants.length) return [];
    const seen = new Set((Array.isArray(recordedChanges) ? recordedChanges : [])
      .filter((c) => c && c.name)
      .map((c) => `${c.name}|${c.op === 'add' ? 'add' : 'set'}|${JSON.stringify(c.value)}`));
    return grants.filter((g) => g && g.name
      && !seen.has(`${g.name}|${g.op === 'add' ? 'add' : 'set'}|${JSON.stringify(g.value)}`));
  }

  function plotConditionMet(rw, state) {
    if (!rw || rw.kind === 'narrator' || !state) return false;
    switch (rw.kind) {
      case 'flag': {
        const v = state.vars[rw.name];
        const want = rw.value === undefined ? true : rw.value;
        if (want) return !!(v && v.value);
        // Want-false: absent is NOT met (same contract as achievementMet).
        if (!v) return false;
        return !v.value;
      }
      case 'var': {
        const v = state.vars[rw.name];
        return compareVar(v ? v.value : undefined, rw.op || '>=', rw.value);
      }
      case 'rel':
        return compareVar(state.relationshipFor(rw.name), rw.op || '>=', rw.value);
      case 'meter': {
        const value = state.meterFor(rw.name, rw.axis);
        if (['guard', 'mood', 'trust'].includes(rw.axis) && value === undefined) return false;
        return compareVar(value, rw.op || '>=', rw.value);
      }
      default:
        return false;
    }
  }

  function evaluatePlotPoints(facts, sceneNumber, hitIds, state) {
    const pts = (facts && facts.plotPoints) || [];
    const resolved = [];
    const hits = new Set(Array.isArray(hitIds) ? hitIds.map(String) : []);
    // Deadline basis for the overdue backstops; same derivation arcStateBlock uses.
    const target = (facts && Number(facts.targetScenes)) || normalizeTargetScenes(0, pts);
    // Sandbox pacing: never auto-complete on deadline alone; at most one close/call.
    const sandbox = storyEndingMode(facts) === 'sandbox';
    let closedThisCall = false;
    pts.forEach((p) => {
      if (!p || p.fired || !p.beat) return; // already resolved/done
      const deadline = effectivePlotDeadline(p, facts);
      const hasDeadline = deadline >= 1;
      const hit = hits.has(String(p.id));
      const rw = p.resolvesWhen || { kind: 'narrator' };
      const open = () => {
        if (!p.opened && p.timing && p.timing.kind === 'relative') p.deadlineAtOpen = deadline;
        p.opened = true;
        if (!p.openedAt) p.openedAt = sceneNumber;
      };
      const close = () => {
        if (sandbox && closedThisCall) return false;
        open();
        p.resolved = true; p.resolvedAt = sceneNumber; p.fired = true;
        resolved.push({ id: p.id, beat: p.beat, grants: Array.isArray(p.grants) ? p.grants : [] });
        closedThisCall = true;
        return true;
      };
      if (rw.kind === 'narrator') {
        // Arc/legacy: forced points still auto-close at their deadline (ENDING LOCK).
        // Sandbox: only a narrator hit or the overdue backstop closes — never deadline alone.
        const forcedDue = !sandbox && p.strength === 'forced' && hasDeadline && sceneNumber >= deadline;
        // Any narrator-reported id closes (forced or guide, with or without deadline).
        // Arc used to ignore early hits on forced+deadlined points, which re-queued the
        // same beat as still-pending and risked duplicate depiction (sandbox already fixed).
        const narratorHit = hit;
        // Backstop: a guide (or deadline-less point) the narrator never reports is
        // machine-closed once well overdue — grants ride the same fixpoint path —
        // so a dropped thread can't strand the arc.
        const overdue = plotEscalation(p, sceneNumber, target, facts) === 'force';
        if (forcedDue || narratorHit || overdue) close();
        return;
      }
      // Staged: OPEN first (forced deadline, or the narrator depicting its initiation).
      // Opens are not paced — only resolutions are capped in sandbox.
      if (!p.opened && ((p.strength === 'forced' && hasDeadline && sceneNumber >= deadline) || hit)) {
        open();
      }
      // Backstop: force-open a staged point the narrator never initiated once it's
      // well past its (explicit or derived) deadline, and give it a finite expiry
      // so the escape hatch below can close it even when its condition never trips.
      if (!p.opened && plotEscalation(p, sceneNumber, target, facts) === 'force') {
        open();
        if (!p.expiresAfter) p.expiresAfter = (p.minScenesOpen || 0) + 6;
      }
      if (!p.opened) return;
      if (sandbox && closedThisCall) return;
      const scenesOpen = sceneNumber - (p.openedAt || sceneNumber);
      const floorOk = scenesOpen >= (p.minScenesOpen || 0);
      if (floorOk && plotConditionMet(rw, state)) { close(); return; }
      // Escape hatch: never let an unmeetable condition deadlock the arc.
      if (p.expiresAfter && scenesOpen >= p.expiresAfter) close();
    });
    return resolved;
  }

  function resolvePlotPointsToFixpoint(facts, state, scene, applyGrants) {
    // Speculative/gate bags must never mutate global facts.plotPoints lifecycle bits
    // or fold grants — those are live-commit (or deliberate replay) concerns only.
    if (state && state.speculative) return [];
    const runPass = () => {
      const pass = evaluatePlotPoints(facts, state.sceneCount, scene.plotPointsHit, state);
      if (pass.length && applyGrants) {
        const grantChanges = grantsFromFired(pass);
        if (grantChanges.length) {
          scene.stateChanges = (Array.isArray(scene.stateChanges) ? scene.stateChanges : []).concat(grantChanges);
          state.applyStateChanges(grantChanges);
        }
      }
      return pass;
    };
    if (storyEndingMode(facts) === 'sandbox') return runPass();
    let all = [];
    for (;;) {
      const pass = runPass();
      if (!pass.length) break;
      all = all.concat(pass);
    }
    return all;
  }

  function storyEndingMode(facts) {
    const raw = facts && facts.endingMode != null ? String(facts.endingMode).trim().toLowerCase() : '';
    if (raw === 'sandbox' || raw === 'arc' || raw === 'authored') return raw;
    const pts = (facts && facts.plotPoints) || [];
    for (let i = 0; i < pts.length; i++) {
      const p = pts[i];
      if (!p || p.strength !== 'forced') continue;
      if (p.role && STRUCTURAL_ARC_ROLES.has(String(p.role))) return 'arc';
      if (typeof p.at === 'number' && p.at >= 1) return 'arc';
    }
    return 'sandbox';
  }

  function endingFlagName(id) { return ENDING_FLAG_PREFIX + String(id || ''); }

  function normalizeEnding(e) {
    if (!e || e.id == null || !String(e.id).trim()) return null;
    const title = String(e.title || e.id).trim();
    if (!title) return null;
    const kindRaw = String(e.kind || 'ending').trim().toLowerCase();
    const kind = ENDING_KINDS.has(kindRaw) ? kindRaw : 'ending';
    const req = e.requirement || {};
    const rkind = ENDING_REQ_KINDS.has(req.kind) ? req.kind : null;
    if (!rkind || req.name == null || !String(req.name).trim()) return null;
    const out = {
      id: String(e.id).trim().toLowerCase().replace(/\s+/g, '_').replace(/[^a-z0-9_-]/g, ''),
      kind,
      title,
      desc: String(e.desc || '').trim(),
      requirement: { kind: rkind, name: String(req.name).trim() },
    };
    if (!out.id) return null;
    if (req.op != null) out.requirement.op = String(req.op);
    if (req.value !== undefined) out.requirement.value = req.value;
    if (req.subValue !== undefined) out.requirement.subValue = req.subValue;
    if (req.count != null) out.requirement.count = Number(req.count) || 1;
    if (e.setsEndingReady) out.setsEndingReady = true;
    return out;
  }

  function normalizeEndingTable(list) {
    const out = [];
    const seen = new Set();
    (Array.isArray(list) ? list : []).forEach((raw) => {
      const e = normalizeEnding(raw);
      if (!e || seen.has(e.id)) return;
      seen.add(e.id);
      out.push(e);
    });
    return out;
  }

  function endingsAuthority(facts) {
    return normalizeEndingTable(facts && facts.endings).length > 0;
  }

  function endingConditionsMet(state, facts) {
    if (!state || typeof state.achievementMet !== 'function') return [];
    return normalizeEndingTable(facts && facts.endings).filter((e) => {
      if (state.endings && state.endings.unlocked && state.endings.unlocked[e.id]) return true;
      try {
        return !!state.achievementMet(e.requirement, facts, [], e.id, { dryRun: true });
      } catch (_) { return false; }
    });
  }

  function anyEndingConditionMet(state, facts) {
    return endingConditionsMet(state, facts).length > 0;
  }

  function deriveUnlockedEndings(state) {
    if (!state) return;
    if (!state.endings || typeof state.endings !== 'object') state.endings = { unlocked: {} };
    if (!state.endings.unlocked) state.endings.unlocked = {};
    const vars = state.vars || {};
    Object.keys(vars).forEach((name) => {
      if (!name || name.indexOf(ENDING_FLAG_PREFIX) !== 0) return;
      const id = name.slice(ENDING_FLAG_PREFIX.length);
      if (!id) return;
      const v = vars[name];
      if (v && v.value) state.endings.unlocked[id] = true;
    });
  }
  function requiredId(createId) {
    if (typeof createId !== 'function') throw new TypeError('A plot-point ID factory is required.');
    const id = createId();
    if (!id) throw new TypeError('The plot-point ID factory returned an empty ID.');
    return id;
  }

  // Recreate only recorded non-plot trigger fires. Plot resolutions are derived by
  // the plot evaluator; replaying a trigger must never make a fresh chance roll.
  function restoreRecordedFires(state, scene) {
    const fired = (Array.isArray(scene.fired) ? scene.fired : [])
      .filter(f => f && !f.plot && f.id)
      .map(f => ({ ...f }));
    fired.forEach(f => {
      if (f.oneShot !== false && state.triggers) delete state.triggers[f.id];
    });
    const text = fired.map(f => f.consequence).filter(Boolean).join(' ');
    if (text) { state.pendingDirection = text; state.pendingIsEvent = true; }
    return fired;
  }

  /** Finish a committed scene in the canonical order. The host commits the scene
   * first; this boundary deliberately does not own renderer/persistence effects.
   * operations contains explicit host adapters for live RNG/luck/encounters and
   * thread ID ownership. With identical bags and adapter outcomes it is deterministic.
   * replay uses recorded fires and invokes luck/encounter adapters in replay mode;
   * those adapters must restore records and must not roll. Speculation does no work. */
  function settleCommittedTurn(state, facts, scene, options) {
    if (!state || !scene) throw new TypeError('Committed state and scene are required.');
    const empty = { fired: [], unlocked: [], endingUnlocks: [], ambientHit: null, plotResolved: [] };
    if (state.speculative) return empty;
    const opts = options || {};
    const replay = opts.replay === true;
    const ops = opts.operations || {};
    const required = ['foldChoiceLuck', 'settleEncounter', 'syncThreads', 'applyThreads'];
    if (!replay) required.push('evaluateTriggers');
    required.forEach(name => {
      if (typeof ops[name] !== 'function') throw new TypeError('Missing turn operation: ' + name);
    });
    state.pendingDirection = '';
    state.pendingIsPremise = false;
    state.pendingIsEvent = false;
    state.pendingIsGodSteer = false;
    state.pendingAmbient = '';
    state.pendingLuck = '';
    let fired = replay ? restoreRecordedFires(state, scene) : (ops.evaluateTriggers(state, scene) || []);
    ops.foldChoiceLuck(state, scene, opts.choice, replay);
    const ambientHit = ops.settleEncounter(state, scene, facts, replay) || null;
    const plotResolved = resolvePlotPointsToFixpoint(facts, state, scene, !replay);
    fired = fired.concat(plotResolved.map(p => ({
      id: p.id, label: 'Plot point', consequence: p.beat, plot: true, kind: 'plot',
    })));
    scene.plotPointsResolved = plotResolved.map(p => p.id);
    ops.syncThreads(state, facts);
    if (!replay) {
      scene.threadChanges = ops.applyThreads(state, scene.threadChanges, {
        sandbox: storyEndingMode(facts) === 'sandbox',
      });
    } else if (Array.isArray(scene.threadChanges) && scene.threadChanges.length) {
      ops.applyThreads(state, scene.threadChanges, { sandbox: false });
    }
    let unlocked = [];
    let endingUnlocks = [];
    if (!replay) {
      unlocked = state.evaluateAchievements(facts, plotResolved.map(p => p.id));
      const changes = [];
      unlocked.forEach(a => {
        changes.push({ name: achievementFlagName(a.id), type: 'flag', op: 'set', value: true, desc: `Achievement: ${a.title}` });
        if (Array.isArray(a.reward)) changes.push(...a.reward);
      });
      // Preserve existing timing: ending requirements see evaluateAchievements'
      // unlock set, but the recorded unlock flags/reward grants are folded below.
      if (typeof state.evaluateEndings === 'function' && endingsAuthority(facts)) {
        endingUnlocks = state.evaluateEndings(facts) || [];
        endingUnlocks.forEach(e => {
          changes.push({ name: endingFlagName(e.id), type: 'flag', op: 'set', value: true, desc: `Ending: ${e.title}` });
          if (e.setsEndingReady) changes.push({ name: 'ending_ready', type: 'flag', op: 'set', value: true, desc: 'Ending ready' });
        });
        if (endingUnlocks.length) scene._endingIds = endingUnlocks.map(e => e.id);
      }
      const recorded = changes.concat(state._pendingAchProgress || []);
      if (recorded.length) {
        state.applyStateChanges(recorded);
        deriveUnlockedAchievements(state);
        deriveUnlockedEndings(state);
        scene.stateChanges = (Array.isArray(scene.stateChanges) ? scene.stateChanges : []).concat(recorded);
      }
    } else {
      deriveUnlockedAchievements(state);
      deriveUnlockedEndings(state);
    }
    return { fired, unlocked, endingUnlocks, ambientHit, plotResolved };
  }

  // These are projection limits, never persistence or gameplay limits. Required
  // mechanics bypass incidental row caps; a hard overflow is explicit, not loss.
  const NARRATOR_PROJECTION_LIMITS = Object.freeze({
    stateCharacters: 60000, promptCharacters: 160000, incidentalCharacters: 32, detailedCharacters: 12,
    requiredCharacters: 128, incidentalVariables: 64, requiredVariables: 512, socialSummaryNames: 32,
    bibleEntries: 32, bibleCharacters: 9000, bibleText: 600,
    profileText: 240, compactText: 96, poseText: 600, variableDescription: 180,
    incidentalValueCharacters: 512, worldText: 1200, inventory: 24, places: 6,
    threads: 16, summaryText: 7000, storylineText: 4000, narrationText: 16000,
    guidanceText: 4000,
  });
  const projectionObject = value => value && typeof value === 'object' && !Array.isArray(value) ? value : {};
  const projectionList = value => Array.isArray(value) ? value : [];
  const projectionOwn = (bag, key) => Object.prototype.hasOwnProperty.call(bag || {}, key);
  const projectionOrder = (a, b) => a < b ? -1 : a > b ? 1 : 0;
  function projectionClone(value) {
    return value === undefined ? undefined : JSON.parse(JSON.stringify(value));
  }
  function projectionText(value, maximum, counts) {
    const text = value == null ? '' : String(value);
    if (text.length <= maximum) return text;
    if (counts) counts.shortenedFields += 1;
    return text.slice(0, Math.max(0, maximum - 13)) + '… [shortened]';
  }
  function projectionChoiceText(choice) {
    if (typeof choice === 'string') return choice;
    return String(choice && (choice.text || choice.label) || '');
  }

  /** Mechanical dependencies are pinned before incidental context. This scans
   * supported authored conditions, not prose guesses, and never evaluates them. */
  function narratorDependencies(facts, state, choice) {
    const f = facts || {}; const st = state || {};
    const vars = new Set(); const characters = new Set(); const items = new Set();
    const meters = new Map(); const bonds = new Set();
    const add = (bag, value) => { if (value != null && String(value).trim()) bag.add(String(value).trim()); };
    const person = value => {
      const raw = String(value || '').trim();
      if (!raw) return '';
      const key = /^(?:you|player|protagonist|__you__)$/i.test(raw) ? '__you__' : raw;
      characters.add(key); return key;
    };
    const meter = (name, axis) => {
      const key = person(name); if (!key || !axis) return;
      if (!meters.has(key)) meters.set(key, new Set());
      meters.get(key).add(String(axis));
    };
    const requirement = req => {
      if (!req || typeof req !== 'object') return;
      if (req.var) add(vars, req.var);
      if (req.rel && typeof req.rel === 'string') { person(req.rel); bonds.add(req.rel); }
      if (req.meter) meter(req.meter.character, req.meter.axis);
      if (req.item) add(items, req.item);
      if (['flag', 'var', 'count'].includes(req.kind)) add(vars, req.name);
      if (req.kind === 'rel') { person(req.name); add(bonds, req.name); }
      if (req.kind === 'meter') meter(req.name, req.axis);
      if (req.kind === 'item') add(items, req.name);
    };
    const action = current => {
      if (!current || typeof current !== 'object') return;
      requirement(current.requires);
      projectionList(current.sequence).forEach(action);
      projectionList(current.contract && current.contract.effects).forEach(effect => {
        if (!effect) return;
        if (effect.kind === 'state') add(vars, effect.name);
        if (effect.kind === 'relationship') { person(effect.character); add(bonds, effect.character); }
        if (effect.kind === 'meter') meter(effect.character, effect.axis);
        if (effect.kind === 'inventory') add(items, effect.item);
      });
    };
    action(choice); projectionList(st.handGates).forEach(action);
    // Recorded latest-turn changes outrank incidental history even when their
    // keys are not repeated verbatim in the player's next line.
    Object.keys(projectionObject(st.lastDeltas && st.lastDeltas.vars)).forEach(name => {
      if (!isAchievementVar(name)) vars.add(name);
    });
    Object.keys(projectionObject(st.lastDeltas && st.lastDeltas.bonds)).forEach(name => { person(name); bonds.add(name); });
    Object.entries(projectionObject(st.lastDeltas && st.lastDeltas.axes)).forEach(([name, axes]) => {
      Object.keys(projectionObject(axes)).forEach(axis => meter(name, axis));
    });
    projectionList(f.plotPoints).forEach(point => { if (point && !point.fired) requirement(point.resolvesWhen); });
    projectionList(f.endings).forEach(ending => requirement(ending && ending.requirement));
    projectionList(f.achievements).forEach(achievement => {
      if (achievement && !(st.achievements && st.achievements.unlocked && st.achievements.unlocked[achievement.id])) {
        requirement(achievement.requirement);
      }
    });
    Object.values(projectionObject(st.triggers)).forEach(trigger => {
      if (!trigger) return;
      if (trigger.var) add(vars, trigger.var);
      if (trigger.scaleVar) add(vars, trigger.scaleVar);
      if (trigger.meter) meter(trigger.meter.character, trigger.meter.axis);
    });
    projectionList(f.encounters).forEach(row => {
      const when = row && row.when || {};
      add(vars, when.flag); add(vars, when.var); person(when.charPresent);
      if (when.rel && when.rel.name) { person(when.rel.name); add(bonds, when.rel.name); }
    });
    if (storyEndingMode(f) === 'authored' || projectionOwn(st.vars, 'ending_ready')) vars.add('ending_ready');
    return {
      variables: [...vars].sort(projectionOrder), characters: [...characters].sort(projectionOrder),
      items: [...items].sort(projectionOrder), bonds: [...bonds].sort(projectionOrder),
      meters: [...meters].sort((a, b) => projectionOrder(a[0], b[0])).map(([character, axes]) => ({ character, axes: [...axes].sort(projectionOrder) })),
    };
  }

  function projectNarratorBible(state, choice) {
    const st = state || {}; const world = st.world || {};
    const bible = projectionList(st.bible);
    const present = Object.keys(projectionObject(world.characters)).filter(name => world.characters[name] && world.characters[name].present !== false);
    const query = [projectionChoiceText(choice), st.pendingDirection, world.locationName, ...present].filter(Boolean).join(' ').toLowerCase();
    const stop = new Set(['the', 'and', 'with', 'from', 'this', 'that', 'your', 'you', 'her', 'his', 'their', 'them', 'into', 'about']);
    const words = [...new Set((query.match(/[\p{L}\p{N}]{3,}/gu) || []).filter(word => !stop.has(word)))];
    const weight = { rule: 100, promise: 90, transformation: 75, fact: 70, event: 10 };
    const ranked = bible.filter(entry => entry && typeof entry.text === 'string').map(entry => {
      const text = entry.text.toLowerCase();
      const relevance = Math.min(60, words.filter(word => text.includes(word)).length * 12)
        + (projectionList(entry.subjects).some(subject => query.includes(String(subject).toLowerCase())) ? 60 : 0);
      return { entry, score: (weight[entry.kind] || 0) + (entry.status === 'active' ? 80 : 0) + relevance };
    }).sort((a, b) => b.score - a.score || (Number(b.entry.updatedScene) || 0) - (Number(a.entry.updatedScene) || 0)
      || projectionOrder(String(a.entry.id), String(b.entry.id)));
    const entries = []; let characters = 0;
    for (const { entry } of ranked) {
      const text = projectionText(entry.text, NARRATOR_PROJECTION_LIMITS.bibleText);
      const row = { ...entry, text, subjects: projectionList(entry.subjects).slice() };
      const line = `[${row.id}] ${row.kind} · ${row.status} · scene ${row.sourceScene}: ${text}`;
      if (entries.length >= NARRATOR_PROJECTION_LIMITS.bibleEntries || characters + line.length + 1 > NARRATOR_PROJECTION_LIMITS.bibleCharacters) continue;
      entries.push(row); characters += line.length + 1;
    }
    return { entries, total: bible.length, omitted: bible.length - entries.length, characters };
  }

  /** Disposable prompt read model. Required condition values are exact; a known
   * zero stays zero, absent/unknown stays absent. Descriptions may be shortened.
   * The hard character budget applies to state JSON, not system prompt/instructions.
   * A required-only overflow blocks locally rather than sending an incomplete state. */
  function projectNarratorState(facts, state, choice) {
    const f = facts || {}; const st = state || {}; const world = st.world || {};
    const limits = NARRATOR_PROJECTION_LIMITS; const dependencies = narratorDependencies(f, st, choice);
    const counts = { shortenedFields: 0 };
    const query = [projectionChoiceText(choice), st.pendingDirection, world.locationName].filter(Boolean).join(' ').toLowerCase();
    const mentioned = name => !!name && query.includes(String(name).toLowerCase());
    const peopleByName = new Map();
    [
      ...Object.keys(projectionObject(world.characters)), ...Object.keys(projectionObject(st.relationships)),
      ...Object.keys(projectionObject(st.meters)), ...Object.keys(projectionObject(st.playerRelationships)),
      ...Object.keys(projectionObject(st.guardScopes)), ...dependencies.characters,
    ].forEach(name => { if (!peopleByName.has(name.toLowerCase())) peopleByName.set(name.toLowerCase(), name); });
    const allPeople = [...peopleByName.values()];
    const actualName = raw => allPeople.find(name => name.toLowerCase() === String(raw).toLowerCase()) || raw;
    const requiredPeople = new Set(dependencies.characters.map(actualName));
    const chars = projectionObject(world.characters);
    Object.keys(chars).forEach(name => { if (chars[name] && chars[name].present) requiredPeople.add(name); });
    if (projectionOwn(st.meters, '__you__') || projectionOwn(st.guardScopes, '__you__')) requiredPeople.add('__you__');
    const requiredVars = new Set(dependencies.variables);
    const originalVars = projectionObject(st.vars);
    const visibleVars = Object.keys(originalVars).filter(name => !isAchievementVar(name));
    const selectedPeople = [];
    const data = {
      sceneCount: Number(st.sceneCount) || 0,
      speculative: !!st.speculative, playerEnded: !!st.playerEnded,
      world: { locationName: projectionText(world.locationName, limits.worldText, counts),
        timeOfDay: projectionText(world.timeOfDay, limits.worldText, counts),
        setting: projectionText(world.setting, limits.worldText, counts), appearance: projectionText(world.appearance, limits.worldText, counts),
        period: world.period || '', day: Number(world.day) || 0,
        characters: {}, inventory: Array.isArray(world.inventory) ? [] : undefined, places: {}, you: {},
      },
      vars: {}, relationships: {}, meters: {}, playerRelationships: {}, guardScopes: {}, meterLabels: {},
      bible: [], threads: [], triggers: {}, achievements: projectionClone(st.achievements || { unlocked: {}, progress: {} }),
      endings: projectionClone(st.endings || { unlocked: {} }),
      pendingDirection: '', pendingAmbient: '', pendingLuck: '',
      pendingIsPremise: !!st.pendingIsPremise, pendingIsEvent: !!st.pendingIsEvent, pendingIsGodSteer: !!st.pendingIsGodSteer,
      beats: [], summary: '', storyline: '', lastNarration: '',
      intimacy: st.intimacy ? { pairs: {}, ongoing: projectionClone(st.intimacy.ongoing || null) } : undefined,
    };
    const size = () => JSON.stringify(data).length;
    const fits = () => size() <= limits.stateCharacters;
    const fitSet = (bag, key, value, required) => {
      const previous = bag[key]; const had = projectionOwn(bag, key); bag[key] = value;
      if (required || fits()) return true;
      if (had) bag[key] = previous; else delete bag[key];
      return false;
    };
    const profile = (record, detailed) => {
      const source = projectionObject(record); const out = {};
      const fields = detailed
        ? ['present', 'inFrame', 'look', 'gender', 'age', 'height', 'hair', 'bodyType', 'breasts', 'wearing', 'pose', 'expression', 'personality', 'agenda', 'boundary', 'role', 'specialLabel', 'specialDesc']
        : ['present', 'inFrame', 'look', 'gender', 'age', 'wearing', 'pose', 'role', 'boundary'];
      fields.forEach(key => {
        if (!projectionOwn(source, key)) return;
        const value = source[key];
        out[key] = typeof value === 'string' ? projectionText(value,
          key === 'pose' ? limits.poseText : detailed ? limits.profileText : limits.compactText, counts) : value;
      });
      return out;
    };
    data.world.you = profile(world.you, true);
    if (data.intimacy && data.intimacy.ongoing && data.intimacy.ongoing.detail) {
      data.intimacy.ongoing.detail = projectionText(data.intimacy.ongoing.detail, limits.worldText, counts);
    }
    requiredVars.forEach(name => {
      if (projectionOwn(originalVars, name)) {
        const row = originalVars[name];
        data.vars[name] = { ...projectionClone(row), desc: projectionText(row && row.desc, limits.variableDescription, counts) };
      }
    });
    const addPerson = (name, required) => {
      const bags = ['relationships', 'meters', 'playerRelationships', 'guardScopes', 'meterLabels'];
      const previous = bags.map(key => data[key][name]);
      if (projectionOwn(chars, name)) data.world.characters[name] = profile(chars[name], false);
      bags.forEach(key => { if (projectionOwn(st[key], name)) data[key][name] = projectionClone(st[key][name]); });
      if (required || fits()) { selectedPeople.push(name); return true; }
      delete data.world.characters[name];
      bags.forEach((key, i) => { if (previous[i] === undefined) delete data[key][name]; else data[key][name] = previous[i]; });
      return false;
    };
    const rankedPeople = allPeople.slice().sort((a, b) => Number(requiredPeople.has(b)) - Number(requiredPeople.has(a))
      || Number(mentioned(b)) - Number(mentioned(a))
      || Number(!!(chars[b] && chars[b].present)) - Number(!!(chars[a] && chars[a].present))
      || projectionOrder(a, b));
    rankedPeople.filter(name => requiredPeople.has(name)).forEach(name => addPerson(name, true));
    const requiredItems = new Set(dependencies.items.map(name => name.toLowerCase()));
    const inventory = projectionList(world.inventory).slice().sort((a, b) =>
      Number(requiredItems.has(String(b && b.item).toLowerCase())) - Number(requiredItems.has(String(a && a.item).toLowerCase()))
      || Number(mentioned(b && b.item)) - Number(mentioned(a && a.item)) || projectionOrder(String(a && a.item), String(b && b.item)));
    inventory.forEach(item => {
      if (!item || !requiredItems.has(String(item.item).toLowerCase())) return;
      data.world.inventory.push({ item: item.item, desc: projectionText(item.desc, limits.profileText, counts) });
    });
    // Trigger eligibility variables are pinned; trigger descriptions stay compact.
    Object.entries(projectionObject(st.triggers)).forEach(([id, trigger]) => {
      data.triggers[id] = { ...projectionClone(trigger), consequence: projectionText(trigger.consequence, limits.profileText, counts) };
    });
    for (const [key, maximum] of [['lastNarration', limits.narrationText], ['storyline', limits.storylineText],
      ['summary', limits.summaryText], ['pendingDirection', limits.guidanceText], ['pendingAmbient', limits.guidanceText], ['pendingLuck', limits.guidanceText]]) {
      data[key] = projectionText(st[key], maximum, counts);
    }
    const diagnostics = {
      charactersTotal: allPeople.length, charactersIncluded: 0, charactersOmitted: 0,
      variablesTotal: visibleVars.length, variablesIncluded: 0, variablesOmitted: 0,
      bibleTotal: projectionList(st.bible).length, bibleIncluded: 0, bibleOmitted: 0,
      inventoryTotal: inventory.length, inventoryIncluded: 0, inventoryOmitted: 0,
      threadsTotal: 0, threadsIncluded: 0, threadsOmitted: 0,
      placesTotal: Object.keys(projectionObject(world.places)).filter(name => name !== world.locationName).length, placesIncluded: 0, placesOmitted: 0,
      intimacyPairsTotal: Object.keys(projectionObject(st.intimacy && st.intimacy.pairs)).length, intimacyPairsIncluded: 0, intimacyPairsOmitted: 0,
      shortenedFields: 0, stateCharacters: 0, maximumStateCharacters: limits.stateCharacters,
      requiredVariables: requiredVars.size, requiredCharacters: requiredPeople.size,
    };
    const overflow = () => ({ ok: false, error: 'The story’s required mechanics exceed the narrator context budget. No condition values were silently dropped.',
      diagnostics: { ...diagnostics, stateCharacters: size(), shortenedFields: counts.shortenedFields } });
    if (requiredVars.size > limits.requiredVariables || requiredPeople.size > limits.requiredCharacters || !fits()) return overflow();
    const bible = projectNarratorBible(st, choice);
    // Narrative continuity comes before incidental histories and descriptions.
    bible.entries.forEach(entry => fitSet(data, 'bible', data.bible.concat(entry), false));
    rankedPeople.filter(name => !requiredPeople.has(name)).slice(0, limits.incidentalCharacters)
      .forEach(name => addPerson(name, false));
    rankedPeople.filter(name => projectionOwn(data.world.characters, name)).slice(0, limits.detailedCharacters)
      .forEach(name => fitSet(data.world.characters, name, profile(chars[name], true), false));
    const optionalVars = visibleVars.filter(name => !requiredVars.has(name)).sort((a, b) =>
      Number(mentioned(b)) - Number(mentioned(a))
      || Number(originalVars[b] && originalVars[b].origin === 'author') - Number(originalVars[a] && originalVars[a].origin === 'author')
      || projectionOrder(a, b));
    for (const name of optionalVars.slice(0, limits.incidentalVariables)) {
      const source = originalVars[name];
      if ((JSON.stringify(source && source.value) || '').length > limits.incidentalValueCharacters) continue;
      fitSet(data.vars, name, { ...projectionClone(source), desc: projectionText(source && source.desc, limits.variableDescription, counts) }, false);
    }
    inventory.forEach(item => {
      if (!item || requiredItems.has(String(item.item).toLowerCase()) || data.world.inventory.length >= limits.inventory) return;
      fitSet(data.world, 'inventory', data.world.inventory.concat({ item: item.item, desc: projectionText(item.desc, limits.profileText, counts) }), false);
    });
    Object.keys(projectionObject(world.places)).filter(name => name !== world.locationName)
      .sort((a, b) => Number(mentioned(b)) - Number(mentioned(a)) || projectionOrder(a, b))
      .slice(0, limits.places).forEach(name => fitSet(data.world.places, name, projectionText(world.places[name], limits.worldText, counts), false));
    const threads = projectionList(st.threads).filter(thread => thread && thread.status !== 'resolved').map(thread => projectionClone(thread));
    projectionList(f.plotPoints).forEach(point => {
      if (!point || !point.opened || point.fired || threads.some(thread => thread.plotPointId === point.id || thread.id === point.id || thread.id === 'pp_' + point.id)) return;
      threads.push({ id: 'pp_' + point.id, plotPointId: point.id, title: point.beat, source: 'authored', status: 'open', openedAt: point.openedAt || data.sceneCount, lastAdvanceAt: data.sceneCount });
    });
    diagnostics.threadsTotal = threads.length;
    threads.sort((a, b) => Number(mentioned(b.title)) - Number(mentioned(a.title))
      || Number(a.lastAdvanceAt || 0) - Number(b.lastAdvanceAt || 0) || projectionOrder(String(a.id), String(b.id)))
      .slice(0, limits.threads).forEach(thread => fitSet(data, 'threads', data.threads.concat({ ...thread,
        title: projectionText(thread.title, limits.profileText, counts), note: projectionText(thread.note, limits.profileText, counts),
        quality: projectionText(thread.quality, limits.compactText, counts) }), false));
    // Intimacy helpers normalize their input in place, so this read model needs
    // a separate bounded copy even when no reduction was necessary elsewhere.
    if (st.intimacy) {
      const source = st.intimacy; const pairs = {};
      Object.keys(projectionObject(source.pairs)).sort((a, b) => Number(b.includes('you')) - Number(a.includes('you'))
        || Number(source.pairs[b].last || 0) - Number(source.pairs[a].last || 0) || projectionOrder(a, b)).slice(0, 10)
        .forEach(key => { pairs[key] = projectionClone(source.pairs[key]); });
      const intimacy = { ...projectionClone(source), pairs };
      if (intimacy.ongoing && intimacy.ongoing.detail) intimacy.ongoing.detail = projectionText(intimacy.ongoing.detail, limits.worldText, counts);
      fitSet(data, 'intimacy', intimacy, false);
    }
    const socialNames = new Set(['__you__', ...Object.keys(data.world.characters)].map(name => name.toLowerCase()));
    diagnostics.socialSummaryRowsIncluded = Math.min(limits.socialSummaryNames, socialNames.size);
    diagnostics.socialSummaryRowsOmitted = Math.max(0, socialNames.size - limits.socialSummaryNames);
    diagnostics.charactersIncluded = selectedPeople.length;
    diagnostics.charactersOmitted = diagnostics.charactersTotal - diagnostics.charactersIncluded;
    diagnostics.variablesIncluded = Object.keys(data.vars).filter(name => !isAchievementVar(name)).length;
    diagnostics.variablesOmitted = diagnostics.variablesTotal - diagnostics.variablesIncluded;
    diagnostics.bibleIncluded = data.bible.length; diagnostics.bibleOmitted = diagnostics.bibleTotal - data.bible.length;
    diagnostics.inventoryIncluded = (data.world.inventory || []).length; diagnostics.inventoryOmitted = inventory.length - diagnostics.inventoryIncluded;
    diagnostics.threadsIncluded = data.threads.length; diagnostics.threadsOmitted = threads.length - data.threads.length;
    diagnostics.placesIncluded = Object.keys(data.world.places).length; diagnostics.placesOmitted = diagnostics.placesTotal - diagnostics.placesIncluded;
    diagnostics.intimacyPairsIncluded = Object.keys(projectionObject(data.intimacy && data.intimacy.pairs)).length;
    diagnostics.intimacyPairsOmitted = diagnostics.intimacyPairsTotal - diagnostics.intimacyPairsIncluded;
    diagnostics.shortenedFields = counts.shortenedFields; diagnostics.stateCharacters = size();
    // Exact values for named conditions are explicit even when the usual social
    // prose/summary is compact. Null here means unknown; it never enters state.
    const lookup = (bag, name) => {
      const key = Object.keys(projectionObject(bag)).find(candidate => candidate.toLowerCase() === String(name).toLowerCase());
      return key === undefined ? null : projectionClone(bag[key]);
    };
    const conditionState = {
      vars: Object.fromEntries(dependencies.variables.map(name => [name, projectionOwn(originalVars, name) && originalVars[name] && originalVars[name].value !== undefined ? projectionClone(originalVars[name].value) : null])),
      relationships: Object.fromEntries(dependencies.bonds.map(name => [name, lookup(st.relationships, actualName(name))])),
      meters: Object.fromEntries(dependencies.meters.map(({ character, axes }) => [character, Object.fromEntries(axes.map(axis => {
        const bag = lookup(st.meters, actualName(character));
        return [axis, bag && projectionOwn(bag, axis) ? bag[axis] : null];
      }))])),
    };
    return { ok: true, state: data, dependencies, conditionState, diagnostics };
  }

  function limitNarratorPrompt(text) {
    if (typeof text !== 'string' || text.length > NARRATOR_PROJECTION_LIMITS.promptCharacters) {
      throw Object.assign(new TypeError('The story prompt exceeds the narrator context budget. Shorten the setup or active instructions before continuing.'), { code: 'narrator_context_budget', status: 422, local: true });
    }
    return text;
  }

  function narratorProjectionNotice(projection) {
    const d = projection.diagnostics;
    return 'NARRATOR CONTEXT PROJECTION (a disposable excerpt; omissions never reset saved state):\n'
      + JSON.stringify(d) + '\nMissing social values are unknown, never zero. Omitted records still exist in the saved story. '
      + 'Do not invent an omitted person’s identity, a new condition value, or a resolved promise.';
  }

  return Object.freeze({
    version: VERSION,
    projectionLimits: NARRATOR_PROJECTION_LIMITS,
    narratorDependencies, projectNarratorBible, projectNarratorState, narratorProjectionNotice, limitNarratorPrompt,
    constants: Object.freeze({ ACHIEVEMENT_FLAG_PREFIX, ENDING_FLAG_PREFIX, ACH_PROGRESS_PREFIX, PLOT_OVERDUE_GRACE, RESOLVES_WHEN_KINDS, ACHIEVEMENT_REQ_KINDS, STRUCTURAL_ARC_ROLES, ENDING_KINDS, ENDING_REQ_KINDS }),
    compareVar,
    inferPeriodFromTimeOfDay,
    normalizeEncounterOutcome,
    normalizeEncounterTable,
    encounterWhenMet,
    achievementFlagName,
    isAchievementVar,
    isReservedEngineVar,
    deriveUnlockedAchievements,
    achievementIdsMet,
    toastableAchievements,
    normalizeGrant,
    normalizePlotTiming,
    effectivePlotDeadline,
    plotEscalation,
    normalizePlotPoint,
    normalizeResolvesWhen,
    normalizeTargetScenes,
    relinkPlotPointAchievements,
    normalizeAchievement,
    grantsFromFired,
    missingReplayGrants,
    plotConditionMet,
    evaluatePlotPoints,
    resolvePlotPointsToFixpoint,
    storyEndingMode,
    endingFlagName,
    normalizeEnding,
    normalizeEndingTable,
    endingsAuthority,
    endingConditionsMet,
    anyEndingConditionMet,
    deriveUnlockedEndings,
    restoreRecordedFires,
    settleCommittedTurn
  });
}));
