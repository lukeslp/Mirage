/* Character edit contract v1. Pure planning/projection; no DOM, storage,
 * providers or application globals. Classic script + CommonJS for portable
 * fixtures. UI adapters own account/revision capture and committing the result. */
(function (root, factory) {
  const special = typeof module === 'object' && module.exports ? require('./cyoa-special.js') : root.StoryBlocksSpecial;
  const api = factory(special);
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.StoryBlocksCharacterPolicy = api;
}(typeof globalThis !== 'undefined' ? globalThis : this, function (specialApi) {
  'use strict';
  const EVENT = 'storyblocks.characterEdits.v1';
  const identityExtra = ['height', 'hair', 'breasts', 'bodyType', 'portraitBg', 'portraitAngle'];
  const visual = ['gender', 'age', 'look', ...identityExtra];
  const live = ['wearing', 'pose', 'expression'];
  const references = ['ref', 'uploadRef', 'portraitRef', 'refHash'];
  const authorIdentity = ['look', ...identityExtra, 'gender', 'age', 'personality', 'agenda', 'boundary', 'role',
    'specialLabel', 'specialDesc', 'ref', 'uploadRef', 'refHash', 'liveRef', 'sceneRefAt', 'sceneRefSig'];
  const authorSync = [...authorIdentity, ...live];
  const profileFields = ['age', 'gender', 'height', 'hair', 'look', 'bodyType', 'personality', 'agenda', 'boundary',
    'role', 'breasts', 'portraitBg', 'portraitAngle', 'specialLabel', 'specialDesc', ...references, 'libraryLabel', ...live];
  const protagonistFacts = { name: 'protagonist', gender: 'protagonistGender', look: 'protagonistLook', age: 'protagonistAge',
    height: 'protagonistHeight', hair: 'protagonistHair', breasts: 'protagonistBreasts', bodyType: 'protagonistBodyType',
    portraitBg: 'protagonistPortraitBg', portraitAngle: 'protagonistPortraitAngle', personality: 'protagonistPersonality',
    role: 'protagonistRole', agenda: 'protagonistAgenda', boundary: 'protagonistBoundary', wearing: 'protagonistWearing',
    pose: 'protagonistPose', expression: 'protagonistExpression', ref: 'protagonistRef', uploadRef: 'protagonistUploadRef' };
  const allowed = new Set(profileFields), own = (value, key) => Object.prototype.hasOwnProperty.call(value || {}, key);
  const clone = value => value === undefined ? undefined : JSON.parse(JSON.stringify(value));
  const text = value => value == null ? '' : String(value);
  const differs = (a, b) => text(a) !== text(b);
  function normalizeValue(field, value) {
    if (value == null || value === '') return '';
    if (field === 'age' && Number.isFinite(Number(value))) return Number(value);
    return typeof value === 'number' ? value : String(value).trim();
  }
  const identityOf = member => member && (member['localInference.characterID'] || member.characterId || member.id) || '';
  function portraitHash(rec) {
    return rec ? visual.map(key => key === 'age' ? (rec[key] == null ? '' : rec[key]) : rec[key] || '').join('|').toLowerCase().trim() : '';
  }
  function changedFields(member, previous) {
    return authorSync.filter(field => own(member, field) && differs(member[field], previous && previous[field]));
  }
  function matchCast(next, previous, origins) {
    previous = previous || []; origins = origins || [];
    const indices = next.map(() => null), used = new Set();
    const assign = (index, candidates) => {
      const available = candidates.filter(old => !used.has(old));
      if (available.length !== 1) return;
      indices[index] = available[0]; used.add(available[0]);
    };
    next.forEach((member, index) => {
      if (origins[index]) assign(index, previous.flatMap((row, old) => row.name === origins[index] ? [old] : []));
    });
    next.forEach((member, index) => {
      if (indices[index] != null) return;
      const id = identityOf(member);
      if (id && next.filter(row => identityOf(row) === id).length === 1) {
        assign(index, previous.flatMap((row, old) => identityOf(row) === id ? [old] : []));
      }
    });
    next.forEach((member, index) => {
      if (indices[index] == null) assign(index, previous.flatMap((row, old) => row.name === member.name ? [old] : []));
    });
    const pending = next.map((member, index) => ({ member, index })).filter(row => indices[row.index] == null);
    const remaining = previous.map((_, index) => index).filter(index => !used.has(index));
    if (pending.length === 1 && remaining.length === 1 && next.length === previous.length
        && !identityOf(pending[0].member) && !identityOf(previous[remaining[0]]) && origins[pending[0].index] !== null) {
      indices[pending[0].index] = remaining[0];
    }
    return { indices, ambiguous: pending.length > 1 && remaining.length > 1 && next.length === previous.length
      && pending.every(row => !identityOf(row.member)) };
  }
  function mergeEvent(event, patch) {
    const next = event ? clone(event) : { version: 1, edits: [] };
    let row = next.edits.find(item => item.sourceName === patch.sourceName
      && (!item.characterID || item.characterID === patch.characterID));
    if (!row) { row = { characterID: patch.characterID, sourceName: patch.sourceName, set: {}, clear: [] }; next.edits.push(row); }
    row.set = row.set || {}; row.clear = Array.isArray(row.clear) ? row.clear : [];
    Object.entries(patch.set || {}).forEach(([field, value]) => {
      if (!allowed.has(field)) return;
      row.set[field] = clone(value); row.clear = row.clear.filter(key => key !== field);
    });
    (patch.clear || []).forEach(field => {
      if (!allowed.has(field)) return;
      delete row.set[field]; if (!row.clear.includes(field)) row.clear.push(field);
    });
    return next;
  }
  function fieldsPatch(name, member, values) {
    const patch = { sourceName: name, characterID: name === '__you__' ? '__you__' : identityOf(member) || name, set: {}, clear: [] };
    Object.entries(values).forEach(([field, value]) => {
      if (!allowed.has(field)) return;
      if (value == null || value === '') patch.clear.push(field); else patch.set[field] = clone(value);
    });
    return patch;
  }
  function sceneRow(scene, oldName, name, values, current) {
    const rows = clone(scene.characters || []);
    let row = rows.find(item => item && (item.name === oldName || item.name === name));
    if (!row) { row = { name, present: !!(current && current.present), inFrame: !!(current && current.present && current.inFrame !== false) }; rows.push(row); }
    Object.assign(row, clone(values), { name });
    return rows;
  }
  const fail = (code, error) => ({ ok: false, code, error });
  function planRun(record, request) {
    let name = typeof request.target === 'string' ? request.target : request.target && request.target.name;
    if (!record || !Array.isArray(record.scenes) || !record.scenes.length) return fail('no_scene', 'A recorded scene is required.');
    if (!name) return fail('unknown_target', 'This character is not in the run.');
    const requestedID = request.target && request.target.id;
    const members = (record.authorCast || []).filter(row => requestedID && name !== '__you__'
      ? identityOf(row) === requestedID : text(row.name).toLowerCase() === text(name).toLowerCase());
    if (members.length > 1) return fail('ambiguous', 'This character identity is ambiguous.');
    const member = members[0];
    if (member) name = member.name;
    if (requestedID && requestedID !== (name === '__you__' ? '__you__' : identityOf(member))) return fail('identity', 'This character identity has changed.');
    if (name !== '__you__' && !member && !request.current) return fail('unknown_target', 'This character is not in the run.');
    const values = { ...(request.set || {}) };
    if (request.clear != null && !Array.isArray(request.clear)) return fail('field', 'Character clears must be an array.');
    for (const field of request.clear || []) values[field] = '';
    for (const [field, value] of Object.entries(values)) {
      if (!allowed.has(field) || (value != null && !['string', 'number'].includes(typeof value)) || (typeof value === 'number' && !Number.isFinite(value))) {
        return fail('field', 'Unsupported character field: ' + field);
      }
      if (request.scope === 'run-state' && !live.includes(field)) return fail('scope', 'This field belongs to the character profile.');
      if (request.scope === 'run-profile' && live.includes(field)) return fail('scope', 'This field belongs to current state.');
      values[field] = normalizeValue(field, value);
    }
    const fields = Object.keys(values), current = request.current || member || {};
    const changed = fields.filter(field => request.force || references.includes(field) || differs(values[field], current[field])
      || ((values[field] == null || values[field] === '') && !(current.profileClears || []).includes(field)));
    if (!changed.length) return { ok: true, record, impact: { changed: false, visual: false }, patch: null };
    const patch = fieldsPatch(name, member, Object.fromEntries(changed.map(field => [field, values[field]])));
    const visualChange = changed.some(field => visual.includes(field));
    const freshReference = references.some(field => field !== 'refHash' && values[field]);
    if (visualChange) {
      if (!freshReference) { delete patch.set.ref; if (!patch.clear.includes('ref')) patch.clear.push('ref'); }
      patch.set.refHash = portraitHash({ ...current, ...values });
      patch.clear = patch.clear.filter(field => field !== 'refHash');
    }
    const scenes = record.scenes.slice(), last = { ...scenes.at(-1) };
    last[EVENT] = mergeEvent(last[EVENT], patch);
    const stateValues = Object.fromEntries(changed.filter(field => live.includes(field)).map(field => [field, values[field]]));
    if (name === '__you__' && Object.keys(stateValues).length) {
      last.you = { ...(last.you || {}) };
      Object.entries(stateValues).forEach(([field, value]) => { last.you[field] = field === 'wearing' && !value ? null : text(value); });
    } else if (Object.keys(stateValues).length) last.characters = sceneRow(last, name, name, stateValues, current);
    scenes[scenes.length - 1] = last;
    return { ok: true, record: { ...record, scenes }, patch, impact: { changed: true, visual: visualChange, scope: request.scope } };
  }
  function planSetup(previous, request) {
    const record = clone(request.candidate), cast = record.authorCast || [], old = previous && previous.authorCast || [];
    const matched = matchCast(cast, old, request.origins), played = !!(previous && previous.scenes && previous.scenes.length);
    if (matched.ambiguous) return fail('ambiguous', 'These name changes are ambiguous. Rename one character at a time.');
    const names = cast.map(member => text(member.name).trim().toLowerCase());
    if (new Set(names).size !== names.length) return fail('duplicate_name', 'Every cast member needs a unique name before saving.');
    const renames = matched.indices.some((index, next) => index != null && old[index].name !== cast[next].name);
    if (previous && previous.transferPolicy && (renames || differs(record.facts.protagonist, previous.facts.protagonist))) return fail('anchored', 'Names are anchored to this imported run.');
    if (played && !request.active && renames) return fail('inactive_rename', 'Open this playthrough before renaming its cast.');
    const runtime = request.characters || {};
    for (let index = 0; index < cast.length; index += 1) {
      const before = old[matched.indices[index]], next = cast[index];
      if (before && before.name !== next.name && runtime[before.name] && runtime[next.name]) return fail('collision', next.name + ' already exists in this run. Choose another name.');
    }
    const sanitized = [], castPatches = [], scene = played ? record.scenes.at(-1) : null;
    cast.forEach((member, index) => {
      const before = old[matched.indices[index]]; if (!before) return;
      let fields = changedFields(member, before);
      fields.forEach(field => { member[field] = normalizeValue(field, member[field]); });
      fields = changedFields(member, before);
      if (fields.some(field => visual.includes(field))) {
        const fresh = (member.ref && member.ref !== before.ref) || (member.uploadRef && member.uploadRef !== before.uploadRef);
        if (!fresh) Object.assign(member, { ref: '', liveRef: '', sceneRefAt: 0, sceneRefSig: '' });
        member.refHash = portraitHash(member);
        sanitized.push({ index, set: Object.fromEntries(['ref', 'refHash', 'liveRef', 'sceneRefAt', 'sceneRefSig'].filter(key => own(member, key)).map(key => [key, member[key]])) });
        fields = changedFields(member, before);
      }
      const values = Object.fromEntries(fields.map(field => [field, member[field]]));
      castPatches.push({ index, previousIndex: matched.indices[index], name: member.name, previousName: before.name, set: values });
      if (!scene || !fields.length) return;
      scene[EVENT] = mergeEvent(scene[EVENT], fieldsPatch(member.name, before, values));
      scene.characters = sceneRow(scene, before.name, member.name, values, runtime[before.name] || runtime[member.name]);
    });
    const beforeFacts = previous && previous.facts || {}, facts = record.facts || {}, playerSanitized = {};
    Object.entries(protagonistFacts).forEach(([field, key]) => {
      if (field !== 'name' && differs(facts[key], beforeFacts[key]) && own(facts, key)) facts[key] = normalizeValue(field, facts[key]);
    });
    if (JSON.stringify(facts.special || null) !== JSON.stringify(beforeFacts.special || null)) {
      const change = specialChange(facts.special);
      facts.special = change.op === 'set' ? specialApi.normalizeSpecial(facts.special) : null;
    }
    const visualChange = visual.some(field => differs(facts[protagonistFacts[field]], beforeFacts[protagonistFacts[field]]));
    const freshPlayerReference = (facts.protagonistRef && facts.protagonistRef !== beforeFacts.protagonistRef)
      || (facts.protagonistUploadRef && facts.protagonistUploadRef !== beforeFacts.protagonistUploadRef);
    if (visualChange && !freshPlayerReference) {
      facts.protagonistRef = ''; playerSanitized.protagonistRef = '';
      if (!played) {
        facts.protagonistRefHash = portraitHash(Object.fromEntries(visual.map(field => [field, facts[protagonistFacts[field]]])));
        playerSanitized.protagonistRefHash = facts.protagonistRefHash;
      } else scene[EVENT] = mergeEvent(scene[EVENT], fieldsPatch('__you__', null, { refHash: '' }));
    }
    if (played) {
      const values = {};
      Object.entries(protagonistFacts).forEach(([field, key]) => { if (field !== 'name' && differs(facts[key], beforeFacts[key])) values[field] = facts[key]; });
      if (Object.keys(values).length) scene[EVENT] = mergeEvent(scene[EVENT], fieldsPatch('__you__', null, values));
      live.forEach(field => {
        const key = protagonistFacts[field]; if (!differs(facts[key], beforeFacts[key])) return;
        scene.you = { ...(scene.you || {}), [field]: field === 'wearing' && !facts[key] ? null : text(facts[key]) };
      });
      if (JSON.stringify(facts.special || null) !== JSON.stringify(beforeFacts.special || null)) {
        if (record.baseSpecial === undefined) record.baseSpecial = clone(beforeFacts.special || null);
        (scene.specialChanges || (scene.specialChanges = [])).push(specialChange(facts.special));
      }
    }
    if (own(facts, 'cast')) facts.cast = clone(cast);
    return { ok: true, record, matches: matched.indices, castPatches, sanitized, playerSanitized,
      impact: { changed: renames || cast.length !== old.length || matched.indices.some(index => index == null) || castPatches.some(patch => Object.keys(patch.set).length) || JSON.stringify(facts) !== JSON.stringify(beforeFacts), visual: visualChange || sanitized.length > 0,
        ability: JSON.stringify(facts.special || null) !== JSON.stringify(beforeFacts.special || null),
        inventory: JSON.stringify([facts.item, facts.inventory]) !== JSON.stringify([beforeFacts.item, beforeFacts.inventory]), scope: 'starting-setup' } };
  }
  function plan(record, request) {
    if (record && record.transferPolicy && record.transferPolicy.readOnly) return fail('read_only', 'This imported copy is read-only.');
    if (record && (record._summary || record.listView === 'summary')) return fail('incomplete', 'The full playthrough is required.');
    if (!request || !['starting-setup', 'run-profile', 'run-state'].includes(request.scope)) return fail('scope', 'Unsupported character edit scope.');
    if (request.scope === 'starting-setup' && (!request.candidate || !request.candidate.facts || !Array.isArray(request.candidate.authorCast))) return fail('candidate', 'A complete setup candidate is required.');
    if (request.scope === 'starting-setup' && record && record.id && record.id !== request.candidate.id) return fail('identity', 'The setup belongs to another story.');
    return request.scope === 'starting-setup' ? planSetup(record, request) : planRun(record, request);
  }
  function specialChange(special) {
    const label = text(special && special.label).trim();
    return label ? { ...specialApi.normalizeSpecial(special), op: 'set' } : { op: 'remove' };
  }
  function inventoryChanges(before, after) {
    const same = (a, b) => a.item === b.item && (a.desc || '') === (b.desc || '');
    return before.filter(item => !after.some(next => same(item, next))).map(item => ({ op: 'remove', item: item.item }))
      .concat(after.filter(item => !before.some(prior => same(item, prior))).map(item => ({ op: 'add', item: item.item, desc: item.desc || '' })));
  }
  function failureLabel(meta, localOk) {
    if (!localOk) return 'Save blocked · device storage unavailable';
    if (!meta || meta.kind === 'pending') return 'Saved on this device · sync pending';
    if (meta.kind === 'auth') return 'Saved on this device · sign in to sync';
    if (meta.status === 413) return 'Save blocked · story is still over 4 MiB';
    if (meta.status === 409) return 'Save blocked · server version conflict';
    if (meta.status === 400) return 'Save blocked · invalid story data';
    return `Save blocked · server rejected the story${meta.status ? ` (${meta.status})` : ''}`;
  }
  function projectProfiles(world, event) {
    if (!world || !world.characters || !event || event.version !== 1 || !Array.isArray(event.edits)) return world;
    const next = { ...world, characters: { ...world.characters } };
    event.edits.forEach(edit => {
      if (!edit || typeof edit.sourceName !== 'string') return;
      const you = edit.sourceName === '__you__'; let rec;
      if (you) {
        if (edit.characterID && edit.characterID !== '__you__') return;
        next.you = { ...(next.you || {}) }; rec = { ...(next.you.profileOverrides || {}) }; next.you.profileOverrides = rec;
      } else {
        const keys = Object.keys(next.characters).filter(name => name.toLowerCase() === edit.sourceName.toLowerCase());
        if (keys.length !== 1) return;
        const old = next.characters[keys[0]];
        if (edit.characterID && old['localInference.characterID'] && edit.characterID !== old['localInference.characterID']) return;
        rec = { ...old }; if (rec.profileClears) rec.profileClears = rec.profileClears.slice(); next.characters[keys[0]] = rec;
      }
      Object.keys(edit.set || {}).filter(field => allowed.has(field)).forEach(field => {
        rec[field] = clone(edit.set[field]); if (!you && rec.profileClears) rec.profileClears = rec.profileClears.filter(key => key !== field);
        if (you && live.includes(field)) next.you[field] = rec[field];
      });
      (Array.isArray(edit.clear) ? edit.clear : []).filter(field => allowed.has(field)).forEach(field => {
        if (you) rec[field] = null; else delete rec[field];
        if (you && live.includes(field)) next.you[field] = '';
        if (!you && ![...live, ...references].includes(field)) {
          if (!rec.profileClears) rec.profileClears = [];
          if (!rec.profileClears.includes(field)) rec.profileClears.push(field);
        }
        if (field === 'ref') Object.assign(rec, { liveRef: '', sceneRefAt: 0, sceneRefSig: '' });
      });
    });
    return next;
  }
  return Object.freeze({ version: 1, EVENT, identityExtra: Object.freeze(identityExtra), visualFields: Object.freeze(visual), liveFields: Object.freeze(live),
    authorIdentityFields: Object.freeze(authorIdentity), authorSyncFields: Object.freeze(authorSync), profileFields: Object.freeze(profileFields),
    protagonistFacts: Object.freeze(protagonistFacts), identityOf, portraitHash, changedFields, matchCast, mergeEvent, sceneRow, plan, projectProfiles, specialChange, inventoryChanges, normalizeValue, failureLabel });
}));
