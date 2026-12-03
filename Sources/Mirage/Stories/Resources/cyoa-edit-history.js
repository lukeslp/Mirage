/* Versioned setup revisions and ordered boundary edits. Pure JSON transforms;
 * callers provide identifiers and explicit live effects. No clock, RNG or I/O. */
(function(root, factory) {
  const policy = typeof module === 'object' && module.exports ? require('./cyoa-character-policy.js') : root.StoryBlocksCharacterPolicy;
  const api = factory(policy);
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.StoryBlocksEditHistory = api;
}(typeof globalThis !== 'undefined' ? globalThis : this, function(policy) {
  'use strict';
  const KEY = 'storyblocks.editHistory.v1';
  const CAPABILITIES = 'storyblocks.capabilities.v1';
  const CAPABILITY = 'edit-history-v1';
  const own = (value, key) => Object.prototype.hasOwnProperty.call(value, key);
  const equal = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  function safe(value, depth) {
    if ((depth || 0) > 64) throw new TypeError('Edit history nesting exceeds 64 levels.');
    if (typeof value === 'number' && !Number.isFinite(value)) throw new TypeError('Edit history requires finite numbers.');
    if (!value || typeof value !== 'object') return;
    Object.keys(value).forEach(key => {
      if (['__proto__', 'prototype', 'constructor'].includes(key)) throw new TypeError('Unsafe edit history key.');
      safe(value[key], (depth || 0) + 1);
    });
  }
  function clone(value) { safe(value); return JSON.parse(JSON.stringify(value)); }
  function setupOf(story) {
    const setup = clone({ facts: story.facts || {}, authorCast: story.authorCast || [],
      authorVars: story.authorVars || {}, opening: story.opening || '', seed: story.seed || '', catalogPremise: story.catalogPremise || '' });
    (setup.facts.plotPoints || []).forEach(point => {
      ['fired', 'opened', 'openedAt', 'resolved', 'resolvedAt', 'deadlineAtOpen'].forEach(key => { delete point[key]; });
    });
    return setup;
  }
  function diffObject(before, after) {
    const set = {}, clear = [];
    Object.keys(before).forEach(key => { if (!own(after, key)) clear.push(key); });
    Object.keys(after).forEach(key => { if (!own(before, key) || !equal(before[key], after[key])) set[key] = clone(after[key]); });
    return { set, clear };
  }
  function patchSetup(before, after) {
    const patch = { facts: diffObject(before.facts, after.facts), authorVars: diffObject(before.authorVars, after.authorVars) };
    ['authorCast', 'opening', 'seed', 'catalogPremise'].forEach(key => { if (!equal(before[key], after[key])) patch[key] = clone(after[key]); });
    return patch;
  }
  function applyObject(value, patch) {
    const result = clone(value);
    (patch.clear || []).forEach(key => { delete result[key]; });
    Object.keys(patch.set || {}).forEach(key => { result[key] = clone(patch.set[key]); });
    return result;
  }
  function applyPatch(setup, patch) {
    safe(patch);
    const result = clone(setup);
    ['facts', 'authorVars'].forEach(key => { if (patch[key]) result[key] = applyObject(result[key], patch[key]); });
    ['authorCast', 'opening', 'seed', 'catalogPremise'].forEach(key => { if (own(patch, key)) result[key] = clone(patch[key]); });
    return result;
  }
  function validateStartingRelationships(facts) {
    if(!facts||facts.startingRelationships==null)return;
    const social=typeof module==='object'&&module.exports?require('./cyoa-social-state.js'):globalThis.StoryBlocksSocialState;
    if(!social)throw new TypeError('Starting relationship support is unavailable.');
    social.normalizeStartingRelationships(facts.startingRelationships);
  }
  function validate(history) {
    safe(history);
    if (!history || history.version !== 1 || !history.baseline || !history.baseline.id || !history.baseline.setup
      || !Number.isInteger(history.baseline.afterScene) || history.baseline.afterScene < 0 || !Array.isArray(history.events))
      throw new TypeError('Unsupported edit history.');
    const setup = history.baseline.setup;
    if (!setup.facts || typeof setup.facts !== 'object' || Array.isArray(setup.facts)
      || !setup.authorVars || typeof setup.authorVars !== 'object' || Array.isArray(setup.authorVars)
      || !Array.isArray(setup.authorCast) || typeof setup.opening !== 'string' || typeof setup.seed !== 'string' || (own(setup, 'catalogPremise') && typeof setup.catalogPremise !== 'string'))
      throw new TypeError('Invalid edit baseline setup.');
    validateStartingRelationships(setup.facts);
    if(history.baseline.historicalSetup!=null&&!['initial','legacy-observed'].includes(history.baseline.historicalSetup))throw new TypeError('Unsupported baseline provenance.');
    if(history.baseline.observedSourceScene!=null&&(!Number.isInteger(history.baseline.observedSourceScene)||history.baseline.observedSourceScene<0))throw new TypeError('Invalid observed baseline source.');
    const ids = new Set([history.baseline.id]);
    let parent = history.baseline.id, boundary = history.baseline.afterScene;
    history.events.forEach((event, index) => {
      if (!event || !event.id || ids.has(event.id) || event.parent !== parent || event.sequence !== index + 1
        || !Number.isInteger(event.afterScene) || event.afterScene < boundary || !event.patch || !event.effects)
        throw new TypeError('Invalid edit event ordering.');
      if (Object.keys(event.patch).some(key => !['facts', 'authorVars', 'authorCast', 'opening', 'seed', 'catalogPremise'].includes(key)))
        throw new TypeError('Unsupported edit patch.');
      ['facts', 'authorVars'].forEach(key => {
        const patch = event.patch[key];
        if (patch && (!patch.set || typeof patch.set !== 'object' || Array.isArray(patch.set) || !Array.isArray(patch.clear)
          || patch.clear.some(name => typeof name !== 'string'))) throw new TypeError('Invalid edit patch fields.');
      });
      validateStartingRelationships(event.patch.facts&&event.patch.facts.set);
      if (Object.keys(event.effects).some(key => !['profiles', 'renames', 'addedCast', 'variables', 'inventoryChanges', 'specialChanged', 'specialRecovery', 'relationships'].includes(key)))
        throw new TypeError('Unsupported edit effects.');
      if (event.effects.profiles && (event.effects.profiles.version !== 1 || !Array.isArray(event.effects.profiles.edits)))
        throw new TypeError('Unsupported profile edit effects.');
      if(event.effects.renames&&(!Array.isArray(event.effects.renames)||event.effects.renames.some(row=>!row||['from','to'].some(field=>typeof row[field]!=='string'||!row[field].trim()||row[field].length>120||['__proto__','prototype','constructor'].includes(row[field].toLowerCase())))))
        throw new TypeError('Invalid character rename effects.');
      if(event.effects.relationships&&(!Array.isArray(event.effects.relationships)||event.effects.relationships.some(row=>!row||typeof row.character!=='string'||!row.character.trim()
        ||(row.bond&&(!['set','clear'].includes(row.bond.op)||(row.bond.op==='set'&&!Number.isFinite(row.bond.value))))
        ||(row.fromPlayer&&(!row.fromPlayer.set||typeof row.fromPlayer.set!=='object'||Array.isArray(row.fromPlayer.set)||!Array.isArray(row.fromPlayer.clear)||Object.entries(row.fromPlayer.set).some(([axis,value])=>!['bond','trust','attraction'].includes(axis)||!Number.isFinite(value))||row.fromPlayer.clear.some(axis=>!['bond','trust','attraction'].includes(axis))))
        ||(row.guardScopes&&(!row.guardScopes.set||typeof row.guardScopes.set!=='object'||Array.isArray(row.guardScopes.set)||!Array.isArray(row.guardScopes.clear)
          ||Object.keys(row.guardScopes.set).length>16||row.guardScopes.clear.length>16
          ||[...Object.keys(row.guardScopes.set),...row.guardScopes.clear].some(topic=>typeof topic!=='string'||!topic.trim()||topic.length>60||/[\u0000-\u001f\u007f]/.test(topic)||['__proto__','prototype',...Object.getOwnPropertyNames(Object.prototype)].some(key=>key.toLowerCase()===topic.toLowerCase()))
          ||Object.values(row.guardScopes.set).some(value=>!Number.isFinite(value)||value<0||value>100)))
        ||!row.axes||!row.axes.set||typeof row.axes.set!=='object'||Array.isArray(row.axes.set)||!Array.isArray(row.axes.clear)||Object.values(row.axes.set).some(value=>!Number.isFinite(value))||row.axes.clear.some(axis=>typeof axis!=='string'))))
        throw new TypeError('Invalid relationship edit effects.');
      ids.add(event.id); parent = event.id; boundary = event.afterScene;
    });
    return history;
  }
  function create(story, options) {
    const opts = options || {};
    const count = (story.scenes || []).length;
    if (!opts.id || !Number.isInteger(opts.afterScene) || opts.afterScene < 0 || opts.afterScene > count)
      throw new TypeError('An explicit revision ID and observed scene boundary are required.');
    return { version: 1, baseline: { id: opts.id, afterScene: opts.afterScene,
      historicalSetup: opts.afterScene === 0 ? 'initial' : 'legacy-observed',
      baseSpecial: clone(story.baseSpecial === undefined ? story.facts.special || null : story.baseSpecial), setup: setupOf(story) }, events: [] };
  }
  function project(history, afterScene, throughSequence) {
    validate(history);
    if (!Number.isInteger(afterScene) || afterScene < 0) throw new TypeError('Invalid history boundary.');
    let setup = clone(history.baseline.setup), revision = history.baseline.id, sequence = 0;
    history.events.forEach(event => {
      if (event.afterScene > afterScene || (throughSequence != null && event.sequence > throughSequence)) return;
      setup = applyPatch(setup, event.patch); revision = event.id; sequence = event.sequence;
    });
    return { setup, revision, sequence, legacyObserved: history.baseline.historicalSetup === 'legacy-observed' || history.baseline.afterScene > 0 || Number(history.baseline.observedSourceScene) > 0 };
  }
  function append(history, options) {
    validate(history);
    const opts = options || {};
    const previous = project(history, Number.MAX_SAFE_INTEGER);
    if (!opts.id || !opts.setup || !opts.effects || !Number.isInteger(opts.afterScene) || opts.afterScene < 0)
      throw new TypeError('An explicit edit ID, setup, live effects and retained boundary are required.');
    const existing = history.events.find(event => event.id === opts.id);
    if (existing) {
      const before = project(history, existing.afterScene, existing.sequence - 1);
      if (existing.parent !== opts.expectedRevision || existing.afterScene !== opts.afterScene
        || !equal(existing.patch, patchSetup(before.setup, opts.setup)) || !equal(existing.effects, opts.effects))
        throw new TypeError('Edit ID was reused for a different change.');
      return clone(history);
    }
    if (opts.afterScene < (history.events.at(-1) || history.baseline).afterScene) throw new TypeError('Trim removed history before appending an earlier boundary.');
    if (previous.revision !== opts.expectedRevision) throw new TypeError('Edit revision conflict. Reopen the latest story.');
    const next = clone(history);
    next.events.push({ id: opts.id, parent: previous.revision, sequence: history.events.length + 1,
      afterScene: opts.afterScene, patch: patchSetup(previous.setup, clone(opts.setup)), effects: clone(opts.effects) });
    return validate(next);
  }
  function trim(history, afterScene) {
    validate(history);
    if (!Number.isInteger(afterScene) || afterScene < 0) throw new TypeError('Invalid retained boundary.');
    if (afterScene < history.baseline.afterScene) return null; // before an observed legacy upgrade
    const next = clone(history);
    next.events = next.events.filter(event => event.afterScene <= afterScene);
    return validate(next);
  }
  function attach(story, history) {
    validate(history);
    const next = clone(story);
    next[KEY] = clone(history);
    const required = (next[CAPABILITIES] && next[CAPABILITIES].requires) || [];
    next[CAPABILITIES] = { version: 1, requires: [...new Set([...required, CAPABILITY])] };
    return next;
  }
  function resolveAlias(aliases, name) {
    let current=String(name==null?'':name).trim();const seen=new Set();
    while(current&&!seen.has(current.toLowerCase())) {
      seen.add(current.toLowerCase());const key=Object.keys(aliases||{}).find(value=>value.toLowerCase()===current.toLowerCase());
      if(!key||typeof aliases[key]!=='string'||!aliases[key].trim())break;
      current=aliases[key].trim();
    }
    return current;
  }
  function renameReferences(setup, from, to) {
    const result=clone(setup),same=value=>typeof value==='string'&&value.toLowerCase()===from.toLowerCase();
    const facts=result.facts||{};
    if(same(facts.companion))facts.companion=to;
    (result.authorCast||[]).forEach(member=>{if(same(member.name))member.name=to;});
    (facts.cast||[]).forEach(member=>{if(same(member.name))member.name=to;});
    (facts.plotPoints||[]).forEach(point=>{
      const condition=point.resolvesWhen;
      if(condition&&['rel','meter'].includes(condition.kind)&&same(condition.name))condition.name=to;
    });
    ['achievements','endings'].forEach(key=>(facts[key]||[]).forEach(row=>{
      if(row.requirement&&row.requirement.kind==='rel'&&same(row.requirement.name))row.requirement.name=to;
    }));
    if(facts.startingRelationships)(facts.startingRelationships.characters||[]).forEach(row=>{if(same(row.character))row.character=to;});
    (facts.encounters||[]).forEach(encounter=>{
      const when=encounter.when||{};
      if(same(when.charPresent))when.charPresent=to;
      if(when.rel&&same(when.rel.name))when.rel.name=to;
    });
    return result;
  }
  function effectsForSetup(before, after, plan, inventory) {
    const profiles = [], renames = [], addedCast = [], relationships = [];
    (after.authorCast || []).forEach((member, index) => {
      const oldIndex = plan.matches[index];
      if (oldIndex == null) { addedCast.push(clone(member)); return; }
      const prior = before.authorCast[oldIndex];
      if (prior && prior.name !== member.name) renames.push({ from: prior.name, to: member.name });
      if (!prior) return;
      const effect={character:member.name,axes:{set:{},clear:[]}};
      if(!equal(prior.relationship,member.relationship))effect.bond=member.relationship==null||member.relationship===''
        ?{op:'clear'}:{op:'set',value:Math.max(-100,Math.min(100,Number(member.relationship)))};
      const oldAxes=prior.axes||{},newAxes=member.axes||{};
      Object.keys(oldAxes).forEach(axis=>{if(!own(newAxes,axis))effect.axes.clear.push(axis);});
      Object.keys(newAxes).forEach(axis=>{if(!equal(oldAxes[axis],newAxes[axis])){
        if(newAxes[axis]==null||newAxes[axis]==='')effect.axes.clear.push(axis);else effect.axes.set[axis]=Number(newAxes[axis]);
      }});
      if(effect.bond||effect.axes.clear.length||Object.keys(effect.axes.set).length)relationships.push(effect);
    });
    const startingBefore=before.facts.startingRelationships,startingAfter=after.facts.startingRelationships;
    const rows=value=>value&&Array.isArray(value.characters)?value.characters:[];
    const beforeRows=rows(startingBefore).map(row=>({...row,character:(renames.find(rename=>rename.from.toLowerCase()===row.character.toLowerCase())||{}).to||row.character}));
    const names=new Set([...beforeRows,...rows(startingAfter)].map(row=>row.character));
    names.forEach(character=>{
      const previous=beforeRows.find(row=>row.character.toLowerCase()===character.toLowerCase())||{};
      const next=rows(startingAfter).find(row=>row.character.toLowerCase()===character.toLowerCase())||{};
      const member=(after.authorCast||[]).find(row=>row.name.toLowerCase()===character.toLowerCase())||{};
      let effect=relationships.find(row=>row.character===character);
      const ensure=()=>effect||(relationships.push(effect={character,axes:{set:{},clear:[]}}),effect);
      ['towardPlayer','fromPlayer'].forEach(direction=>{
        ['bond','trust','attraction'].forEach(axis=>{
          const oldBag=previous[direction]||{},newBag=next[direction]||{};
          const explicit=own(newBag,axis);
          if(equal(oldBag[axis],newBag[axis])) {
            // An unchanged story override wins over an underlying template seed.
            if(explicit&&direction==='towardPlayer'&&effect){if(axis==='bond')delete effect.bond;else {delete effect.axes.set[axis];effect.axes.clear=effect.axes.clear.filter(key=>key!==axis);}}
            return;
          }
          const fallback=direction==='fromPlayer'?null:axis==='bond'?(Number.isFinite(member.relationship)?member.relationship:0):(member.axes&&Number.isFinite(member.axes[axis])?member.axes[axis]:null);
          const value=explicit?newBag[axis]:fallback,target=ensure();
          if(direction==='fromPlayer') {
            const bag=target.fromPlayer||(target.fromPlayer={set:{},clear:[]});
            if(value===null)bag.clear.push(axis);else bag.set[axis]=value;
          } else if(axis==='bond')target.bond=value===null?{op:'clear'}:{op:'set',value};
          else {delete target.axes.set[axis];target.axes.clear=target.axes.clear.filter(key=>key!==axis);if(value===null)target.axes.clear.push(axis);else target.axes.set[axis]=value;}
        });
      });
    });
    (plan.castPatches || []).forEach(patch => {
      const set = {}, clear = [];
      Object.keys(patch.set || {}).filter(key => policy.profileFields.includes(key)).forEach(key => {
        const value = patch.set[key];
        if (value == null || value === '') clear.push(key); else set[key] = clone(value);
      });
      if (Object.keys(set).length || clear.length) profiles.push({ sourceName: patch.name, set, clear });
    });
    const player = { sourceName: '__you__', set: {}, clear: [] };
    Object.entries(policy.protagonistFacts).forEach(([field, key]) => {
      if (field === 'name' || equal(before.facts[key], after.facts[key])) return;
      const value = after.facts[key];
      if (value == null || value === '') player.clear.push(field); else player.set[field] = clone(value);
    });
    if (Object.keys(player.set).length || player.clear.length) profiles.push(player);
    const variables = { definitions: {}, values: {}, remove: [] };
    Object.keys(before.authorVars).forEach(key => { if (!own(after.authorVars, key)) variables.remove.push(key); });
    Object.entries(after.authorVars).forEach(([key, definition]) => {
      if (equal(before.authorVars[key], definition)) return;
      variables.definitions[key] = clone(definition);
      if (!own(before.authorVars, key) || !equal(before.authorVars[key].value, definition.value)
        || before.authorVars[key].type !== definition.type) variables.values[key] = clone(definition.value);
    });
    return { profiles: { version: 1, edits: profiles }, renames, addedCast, relationships, variables,
      inventoryChanges: inventory ? policy.inventoryChanges(inventory.before, inventory.after) : [],
      specialChanged: !equal(before.facts.special, after.facts.special) };
  }
  function applyBoundaryFacts(facts, event, deadlineResolver) {
    const previousPlot = new Map((facts.plotPoints || []).map(point => [point.id, point]));
    const next = applyObject(facts, event.patch.facts || {});
    // Replacing authored plot definitions must not reset earned lifecycle state.
    (next.plotPoints || []).forEach(point => {
      const previous = previousPlot.get(point.id);
      if (!previous) return;
      ['fired', 'opened', 'openedAt', 'resolved', 'resolvedAt', 'deadlineAtOpen'].forEach(key => {
        if (own(previous, key)) point[key] = clone(previous[key]);
      });
      if (previous.opened && point.timing && point.timing.kind === 'relative' && !own(point, 'deadlineAtOpen') && deadlineResolver)
        point.deadlineAtOpen = deadlineResolver(previous, facts);
    });
    return next;
  }
  return Object.freeze({ version: 1, KEY, CAPABILITIES, CAPABILITY, setupOf, patchSetup, applyPatch,
    create, project, append, trim, attach, validate, resolveAlias, renameReferences, effectsForSetup, applyBoundaryFacts });
}));
