/* File purpose: Stable Special configuration and acknowledged-turn accounting.
 * Primary API: normalizeSpecial, deriveSpecialState, createTurnEvent.
 * I/O: none. Remaining uses/cooldown are derived from scene receipts and explicit
 * acknowledged edit-history recoveries; this module never persists counters. */
(function(root, factory) {
  const api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.StoryBlocksSpecial = api;
}(typeof globalThis !== 'undefined' ? globalThis : this, function() {
  'use strict';
  const EVENT = 'storyblocks.special.v1';
  const HISTORY = 'storyblocks.editHistory.v1';
  const CAPABILITIES = 'storyblocks.capabilities.v1';
  const CAPABILITY = 'special-turns-v1';
  const MAXIMUM = 9999;
  const own = (value, key) => Object.prototype.hasOwnProperty.call(value || {}, key);
  const object = value => !!value && typeof value === 'object' && !Array.isArray(value);
  const copy = value => value == null ? value : JSON.parse(JSON.stringify(value));
  const identity = value => typeof value === 'string' && /^[A-Za-z0-9._:-]{1,128}$/.test(value);
  function normalizeSpecial(value) {
    if (!object(value) || !String(value.label || '').trim()) return null;
    // Preserve extensions for honest capability assessment rather than turning
    // an unfamiliar limited ability into an unlimited one during ingestion.
    const out = { ...copy(value), label: String(value.label).trim(), desc: String(value.desc || '').trim() };
    if (own(value, 'id')) out.id = typeof value.id === 'string' ? value.id.trim() : value.id;
    return out;
  }
  function isLimited(value) {
    return !!value && ((own(value, 'maxUses') && value.maxUses !== null) || Number(value.cooldownTurns) > 0);
  }
  function validateSpecial(value) {
    if (value == null) return { ok: true };
    if (!object(value) || !String(value.label || '').trim()) return { ok: false, error: 'A Special needs a name.' };
    if (Object.keys(value).some(key => !['id', 'label', 'desc', 'maxUses', 'cooldownTurns'].includes(key))) return { ok: false, error: 'This Special has an unsupported configuration field. Its original data was preserved.' };
    if (own(value, 'id') && !identity(value.id)) return { ok: false, error: 'The Special has an invalid stable ID.' };
    if (isLimited(value) && !identity(value.id)) return { ok: false, error: 'Save this Special’s uses and cooldown before playing.' };
    for (const key of ['maxUses', 'cooldownTurns']) {
      if (!own(value, key) || (key === 'maxUses' && value[key] === null)) continue;
      if (!Number.isInteger(value[key]) || value[key] < 0 || value[key] > MAXIMUM) return { ok: false, error: 'Special limits must be whole numbers from 0 to ' + MAXIMUM + '.' };
    }
    return { ok: true };
  }
  function normalizeTurnEvent(value) {
    if (!object(value) || value.version !== 1 || !identity(value.turnId) || typeof value.acknowledged !== 'boolean'
      || (own(value, 'abilityId') && !identity(value.abilityId))
      || Object.keys(value).some(key => !['version', 'turnId', 'abilityId', 'acknowledged'].includes(key))) return null;
    return { version: 1, turnId: value.turnId, ...(value.abilityId ? { abilityId: value.abilityId } : {}), acknowledged: value.acknowledged };
  }
  function createTurnEvent(turnId, abilityId) {
    const event = normalizeTurnEvent({ version: 1, turnId, ...(abilityId ? { abilityId } : {}), acknowledged: false });
    if (!event) throw new TypeError('A Special turn needs valid stable identities.');
    return event;
  }
  function recoveries(record) {
    const history = record && record[HISTORY];
    return (history && Array.isArray(history.events) ? history.events : []).filter(event => event && event.effects && object(event.effects.specialRecovery));
  }
  function requiresTracking(record, special) {
    const sp = special === undefined ? record && record.facts && record.facts.special : special;
    return isLimited(sp) || isLimited(record && record.baseSpecial) || !!(record && record[CAPABILITIES] && Array.isArray(record[CAPABILITIES].requires)
      && record[CAPABILITIES].requires.includes(CAPABILITY))
      || !!(record && Array.isArray(record.scenes) && record.scenes.some(scene => scene && (own(scene, EVENT)
        || (Array.isArray(scene.specialChanges) && scene.specialChanges.some(isLimited))
        || (Array.isArray(scene.choices) && scene.choices.some(choice => choice && choice.specialId)))))
      || recoveries(record).length > 0;
  }
  function requireCapability(record) {
    const previous = record[CAPABILITIES];
    const keys = previous && Array.isArray(previous.requires) ? previous.requires.slice() : [];
    if (!keys.includes(CAPABILITY)) keys.push(CAPABILITY);
    record[CAPABILITIES] = { version: 1, requires: keys };
    return record;
  }
  function pendingTurn(record) {
    for (const scene of record && Array.isArray(record.scenes) ? record.scenes : []) {
      const event = scene && normalizeTurnEvent(scene[EVENT]);
      if (event && !event.acknowledged) return event;
    }
    return null;
  }
  function deriveSpecialState(record, configured) {
    const special = configured === undefined ? record && record.facts && record.facts.special : configured;
    const checked = validateSpecial(special);
    const result = { ok: checked.ok, limited: isLimited(special), abilityId: special && special.id || '',
      clock: 0, usesSpent: 0, remaining: special && Number.isInteger(special.maxUses) ? special.maxUses : null,
      cooldownRemaining: 0, pending: false, available: false, reason: checked.error || '' };
    if (!checked.ok) return result;
    const id = result.abilityId; let lastUse = null; const seen = new Set();
    const scenes = record && Array.isArray(record.scenes) ? record.scenes : [];
    const edits = recoveries(record).slice().sort((a, b) => Number(a.sequence) - Number(b.sequence));
    const applyRecovery = afterScene => {
      edits.filter(event => Number(event.afterScene) === afterScene).forEach(event => {
        const recovery = event.effects.specialRecovery;
        if (recovery.acknowledged !== true) { result.pending = true; return; }
        if (recovery.abilityId !== id) return;
        if (recovery.refill === true) result.usesSpent = 0;
        if (recovery.clearCooldown === true) lastUse = null;
      });
    };
    applyRecovery(0);
    scenes.forEach((scene, index) => {
      const raw = scene && scene[EVENT]; const event = normalizeTurnEvent(raw);
      if (raw && !event) { result.ok = false; result.reason = 'This playthrough contains an unsupported Special receipt.'; return; }
      if (event) {
        if (seen.has(event.turnId)) { result.ok = false; result.reason = 'This playthrough repeats a Special turn receipt.'; return; }
        seen.add(event.turnId);
        if (!event.acknowledged) result.pending = true;
        else {
          result.clock += 1;
          if (id && event.abilityId === id) { result.usesSpent += 1; lastUse = result.clock; }
        }
      }
      applyRecovery(index + 1);
    });
    result.remaining = special && Number.isInteger(special.maxUses) ? Math.max(0, special.maxUses - result.usesSpent) : null;
    result.cooldownRemaining = lastUse == null ? 0 : Math.max(0, (Number(special && special.cooldownTurns) || 0) - (result.clock - lastUse));
    if (!result.reason) result.reason = result.pending ? 'Finish saving this scene or recovery before continuing. Retry sync, or use Back to discard the unsaved turn.'
      : result.remaining === 0 ? 'No Special uses remain. Refill them in Edit → Mechanics.'
      : result.cooldownRemaining ? 'Special cooling down: ' + result.cooldownRemaining + ' more saved turn' + (result.cooldownRemaining === 1 ? '' : 's') + '.' : '';
    result.available = result.ok && !!(special && special.label) && !result.pending && result.remaining !== 0 && result.cooldownRemaining === 0;
    return result;
  }
  function statusText(value) {
    if (!value.ok || value.pending) return value.reason;
    const uses = value.remaining === null ? 'Unlimited uses' : value.remaining + ' use' + (value.remaining === 1 ? '' : 's') + ' left';
    return uses + (value.cooldownRemaining ? ' · ' + value.cooldownRemaining + ' saved turn' + (value.cooldownRemaining === 1 ? '' : 's') + ' until ready' : ' · Ready');
  }
  return Object.freeze({ EVENT, HISTORY, CAPABILITY, MAXIMUM, normalizeSpecial, validateSpecial,
    normalizeTurnEvent, createTurnEvent, isLimited, requiresTracking, requireCapability, pendingTurn, deriveSpecialState, statusText });
}));
