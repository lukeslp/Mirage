/* StoryBlocks personal and directional relationship state.
 * Browser: StoryBlocksSocialState. Node/Jest: require(...).
 * Unknown values stay unknown; this module never supplies an emotional baseline.
 */
(function (root, factory) {
  var api = factory();
  if (typeof module === 'object' && module.exports) module.exports = api;
  if (root) root.StoryBlocksSocialState = api;
}(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  var AXES = ['bond', 'trust', 'attraction'];
  var MAX_SCOPES = 16;
  var MAX_SUMMARY_NAMES = 32;
  var unsafeKeys = Object.getOwnPropertyNames(Object.prototype).map(function (key) { return key.toLowerCase(); }).concat(['prototype']);
  function object(value) { return value && typeof value === 'object' && !Array.isArray(value); }
  function own(value, key) { return object(value) && Object.prototype.hasOwnProperty.call(value, key); }
  function key(value, limit) {
    if (typeof value !== 'string') return '';
    var result = value.trim();
    return result && result.length <= limit && !/[\u0000-\u001f\u007f]/.test(result)
      && unsafeKeys.indexOf(result.toLowerCase()) === -1 ? result : '';
  }
  function number(value, low, high) {
    return typeof value === 'number' && Number.isFinite(value) ? Math.max(low, Math.min(high, value)) : null;
  }
  function matching(bag, name) {
    if (!object(bag) || !name) return name;
    if (own(bag, name)) return name;
    return Object.keys(bag).find(function (candidate) { return candidate.toLowerCase() === name.toLowerCase(); }) || name;
  }
  function characterName(value, bag, resolveName) {
    var name = key(value, 120);
    if (!name) return '';
    if (typeof resolveName === 'function') name = key(resolveName(name), 120);
    return name ? matching(bag, name) : '';
  }
  function fieldName(value, bag, scopes) {
    var name = key(value, scopes ? 60 : 20);
    if (!name) return '';
    if (!scopes) return AXES.indexOf(name.toLowerCase()) >= 0 ? name.toLowerCase() : '';
    return matching(bag, name);
  }
  function copyBag(existing, resolveName, scopes) {
    var result = {};
    if (!object(existing)) return result;
    Object.keys(existing).forEach(function (rawName) {
      var name = characterName(rawName, result, resolveName);
      if (!name || !object(existing[rawName])) return;
      Object.keys(existing[rawName]).forEach(function (rawField) {
        var bag = result[name] || {};
        var field = fieldName(rawField, bag, scopes);
        var value = number(existing[rawName][rawField], scopes ? 0 : -100, 100);
        if (!field || value === null || own(bag, field)) return;
        if (scopes && Object.keys(bag).length >= MAX_SCOPES) return;
        bag[field] = value;
        result[name] = bag;
      });
    });
    return result;
  }
  function apply(existing, changes, resolveName, scopes) {
    var result = copyBag(existing, resolveName, scopes);
    (Array.isArray(changes) ? changes : []).forEach(function (change) {
      if (!object(change) || ['set', 'add', 'clear'].indexOf(change.op) < 0) return;
      var name = characterName(change.character, result, resolveName);
      if (!name) return;
      var bag = result[name] || {};
      var field = fieldName(scopes ? change.scope : change.axis, bag, scopes);
      if (!field) return;
      if (change.op === 'clear') {
        delete bag[field];
        if (Object.keys(bag).length) result[name] = bag;
        else delete result[name];
        return;
      }
      // Validate without clamping the delta before adding it to its prior value.
      if (typeof change.value !== 'number' || !Number.isFinite(change.value)) return;
      if (change.op === 'add' && !own(bag, field)) return;
      if (scopes && !own(bag, field) && Object.keys(bag).length >= MAX_SCOPES) return;
      var next = change.op === 'add' ? bag[field] + change.value : change.value;
      bag[field] = Math.max(scopes ? 0 : -100, Math.min(100, next));
      result[name] = bag;
    });
    return result;
  }
  function applyPlayerRelationships(existing, changes, resolveName) {
    return apply(existing, changes, resolveName, false);
  }
  function applyGuardScopes(existing, changes, resolveName) {
    return apply(existing, changes, resolveName, true);
  }
  function meterName(state, name) {
    var result = characterName(name, state.meters);
    if (result && typeof state.meterKey === 'function') result = key(state.meterKey(result), 120);
    return result ? matching(state.meters, result) : '';
  }
  function personalModel(state, name) {
    state = object(state) ? state : {};
    var meter = meterName(state, name);
    var bag = own(state.meters, meter) && object(state.meters[meter]) ? state.meters[meter] : {};
    var scopes = copyBag(state.guardScopes, null, true);
    var scopeName = matching(scopes, meter) || matching(scopes, key(name, 120));
    // A custom meter resolver may return a player alias while scopes still use
    // a legacy display name. Resolve that spelling without changing saved data.
    if (!own(scopes, scopeName)) scopeName = matching(scopes, key(name, 120));
    return {
      guard: own(bag, 'guard') ? number(bag.guard, 0, 100) : null,
      mood: own(bag, 'mood') ? number(bag.mood, -100, 100) : null,
      guardScopes: own(scopes, scopeName) ? scopes[scopeName] : {}
    };
  }
  function relationshipModel(state, name) {
    state = object(state) ? state : {};
    var resolved = meterName(state, name);
    var bag = own(state.meters, resolved) && object(state.meters[resolved]) ? state.meters[resolved] : {};
    var bondName = matching(state.relationships, key(name, 120));
    var reverseName = matching(state.playerRelationships, key(name, 120));
    var reverse = own(state.playerRelationships, reverseName) && object(state.playerRelationships[reverseName]) ? state.playerRelationships[reverseName] : {};
    return {
      towardPlayer: {
        bond: own(state.relationships, bondName) ? number(state.relationships[bondName], -100, 100) : null,
        trust: own(bag, 'trust') ? number(bag.trust, -100, 100) : null,
        attraction: own(bag, 'attraction') ? number(bag.attraction, -100, 100) : null
      },
      fromPlayer: {
        bond: own(reverse, 'bond') ? number(reverse.bond, -100, 100) : null,
        trust: own(reverse, 'trust') ? number(reverse.trust, -100, 100) : null,
        attraction: own(reverse, 'attraction') ? number(reverse.attraction, -100, 100) : null
      }
    };
  }
  // Story-owned initial directions, independent of reusable character templates.
  // Missing fields inherit legacy seeds; explicit null means unknown/cleared.
  function normalizeStartingRelationships(raw) {
    if (raw == null) return null;
    if (!object(raw) || raw.version !== 1 || !Array.isArray(raw.characters)
      || raw.characters.length > 256 || Object.keys(raw).some(function (field) { return ['version','characters'].indexOf(field) < 0; }))
      throw new TypeError('Unsupported starting relationships.');
    var seen = new Set();
    var rows = raw.characters.map(function (row) {
      if (!object(row) || !key(row.character,120) || Object.keys(row).some(function (field) { return ['character','towardPlayer','fromPlayer'].indexOf(field)<0; }))
        throw new TypeError('Invalid starting relationship character.');
      var name=key(row.character,120);
      if(seen.has(name.toLowerCase()))throw new TypeError('Ambiguous starting relationship character.');
      seen.add(name.toLowerCase());var result={character:name};
      ['towardPlayer','fromPlayer'].forEach(function (direction) {
        if(!own(row,direction))return;
        if(!object(row[direction]))throw new TypeError('Invalid starting relationship direction.');
        var values={};
        Object.keys(row[direction]).forEach(function (axis) {
          var value=row[direction][axis];
          if(AXES.indexOf(axis)<0 || (value!==null&&(typeof value!=='number'||!Number.isFinite(value))))throw new TypeError('Starting relationships require a number or null.');
          values[axis]=value===null?null:Math.max(-100,Math.min(100,value));
        });
        result[direction]=values;
      });
      return result;
    });
    return {version:1,characters:rows};
  }
  function summarize(state, names) {
    var seen = new Set();
    var entries = [];
    (Array.isArray(names) ? names : []).some(function (value) {
      var name = key(value, 120);
      if (!name || seen.has(name.toLowerCase())) return false;
      seen.add(name.toLowerCase());
      entries.push({ character: name, personal: personalModel(state, name), relationships: relationshipModel(state, name) });
      return entries.length >= MAX_SUMMARY_NAMES;
    });
    return JSON.stringify(entries);
  }
  return {
    applyPlayerRelationships: applyPlayerRelationships,
    applyGuardScopes: applyGuardScopes,
    personalModel: personalModel,
    relationshipModel: relationshipModel,
    normalizeStartingRelationships: normalizeStartingRelationships,
    summarize: summarize
  };
}));
