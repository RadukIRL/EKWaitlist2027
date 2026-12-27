--[[
--
--  EkWaitList character names (2026).
--
--  One rule: a stored name identifies exactly one character.
--
--  * Retail: "Bob" is a character on YOUR realm; anyone else is "Bob-Area52".
--    A guild can span realms, so "Bob" and "Bob-Area52" are two people.
--  * World of Warcraft: Forever: there are no realms. A character is
--    "First Surname", unique in the region, and first names repeat. A realm
--    suffix, if the client still adds one, is dropped (the server refuses
--    whispers that carry it).
--  * Sent to other players, names are always complete ("Bob-Norgannon"),
--    because "Bob" means someone else to an officer on another realm.
--  * Saved data is account-wide, so EkWaitList_HomeRealm records which realm
--    its short names belong to; Login() converts them when that changes.
--
--  EkWaitList_NormalizeName (EkWaitList.lua) produces the stored form.
--
--]]

EkWaitList_HomeRealm = nil;  -- Saved: realm that short names in the saved data belong to.

EkWaitList_Names = {};
local N = EkWaitList_Names;
local Compat = EkWaitList_Compat;

local ownRealm;

function N.CleanRealm(realm)
	-- The client's normalized form has no spaces or hyphens ("Area 52" is "Area52").
	realm = realm and string.gsub(realm, "[%s%-]", "");
	if (realm == "") then
		return nil;
	end
	return realm;
end

function N.OwnRealm()
	-- nil on Forever, and before the client knows the realm.
	if (Compat.FullNames()) then
		return nil;
	end
	if (not ownRealm) then
		ownRealm = N.CleanRealm((GetNormalizedRealmName and GetNormalizedRealmName()) or (GetRealmName and GetRealmName()));
	end
	return ownRealm;
end

function N.Split(name)
	-- Returns the name without its realm, and the realm (nil if none, or on Forever).
	local base, realm = string.match(name or "", "^([^%-]*)%-(.*)$");
	if (not base) then
		return name or "", nil;
	end
	if (Compat.FullNames()) then
		return base, nil;
	end
	return base, N.CleanRealm(realm);
end

function N.RealmOf(name)
	-- Realm of a stored name or a message sender.
	local _, realm = N.Split(name);
	return realm or N.OwnRealm();
end

function N.ToWire(name)
	-- Complete form, meaning the same person to every receiver.
	local own = N.OwnRealm();
	if (name and name ~= "" and own and not string.find(name, "-", 1, true)) then
		return name .. "-" .. own;
	end
	return name or "";
end

function N.UnitName(unit)
	-- Stored form of a unit's name; nil if there is none or it is secret.
	local name, second = UnitName(unit);
	if (Compat.IsSecret(name) or Compat.IsSecret(second) or not name or name == "" or name == UNKNOWNOBJECT) then
		return nil;
	end
	if (Compat.FullNames()) then
		-- The second value is the surname.
		if (second and second ~= "" and not string.find(name, " ", 1, true)) then
			name = name .. " " .. second;
		end
	elseif (second and second ~= "") then
		name = name .. "-" .. second;
	end
	return EkWaitList_NormalizeName(name);
end

-- ------
-- Names typed by people
-- ------
function N.Parse(text)
	-- Take a player name from the start of a command's text.
	-- Returns the name (nil if none) and what follows it.
	local name, rest;
	if (Compat.FullNames()) then
		name, rest = string.match(text or "", "^%s*(%S+%s+%S+)(.*)$");
	end
	if (not name) then
		name, rest = string.match(text or "", "^%s*(%S+)(.*)$");
	end
	if (name and rest ~= "" and string.find(name, "-", 1, true) and EkWaitList_IsNameInGuild(name .. rest) > 0) then
		return name .. rest, "";  -- "Bob-Area 52"
	end
	return name, rest;
end

local function AddMatch(found, seen, name, base)
	local key = string.lower(name or "");
	if (key ~= "" and not seen[key] and Compat.FirstPart(key) == base) then
		seen[key] = true;
		table.insert(found, name);
	end
end

function N.Resolve(text, realm, listFirst)
	-- Turn a typed name into the stored form of one character.
	--
	-- text -- What was typed. May lack the realm / surname.
	-- realm -- Realm to assume (the realm of whoever typed it); default is ours.
	-- listFirst -- Look on the wait list before the guild roster.
	--
	-- Returns the name; or the name and a list of the possible players when
	-- several match and none is an exact match. Never guesses between players.
	local name = EkWaitList_NormalizeName(text, realm);
	if (name == "") then
		return name;
	end
	local lower = string.lower(name);
	if (listFirst) then
		for i = 1, #EkWaitList_WaitList do
			local rec = EkWaitList_WaitList[i];
			if (string.lower(rec.name) == lower or string.lower(rec.altname) == lower) then
				return name;
			end
		end
	end
	local pos = EkWaitList_IsNameInGuild(name);
	if (pos > 0 and not listFirst) then
		return EkWaitList_GuildInfo[pos]["name"];
	end
	if (string.find(text, Compat.FullNames() and "%S%s+%S" or "%-")) then
		return name;  -- Typed in full.
	end

	local base = string.lower((N.Split(name)));
	local found, seen = {}, {};
	if (listFirst) then
		for i = 1, #EkWaitList_WaitList do
			AddMatch(found, seen, EkWaitList_WaitList[i].name, base);
			AddMatch(found, seen, EkWaitList_WaitList[i].altname, base);
		end
	end
	if (#found == 0) then
		if (pos > 0) then
			return EkWaitList_GuildInfo[pos]["name"];
		end
		for i = 1, #EkWaitList_GuildInfo do
			AddMatch(found, seen, EkWaitList_GuildInfo[i]["name"], base);
		end
	end
	if (#found == 1) then
		return found[1];
	elseif (#found > 1) then
		return name, found;
	end
	return name;
end

function N.ResolveMain(note, altName, byName, byBase)
	-- Main character named in a guild note. The result must not depend on who
	-- is reading, so a short name means: the alt's own realm, else the only
	-- guild member with that name, else (not in the guild) the alt's realm.
	local name = EkWaitList_NormalizeName(note, N.RealmOf(altName));
	local function Look(text)
		local pos = EkWaitList_NormalizeName(text, N.RealmOf(altName));
		if (byName[string.lower(pos)]) then
			return byName[string.lower(pos)];
		end
		local matches = byBase[string.lower((N.Split(pos)))];
		if (matches and #matches == 1) then
			return matches[1];
		end
	end
	if (not Compat.FullNames()) then
		if (string.find(note, "-", 1, true)) then
			return name;
		end
		return Look(note) or name;
	end
	-- Forever: "Zed Stone", or just "Zed" possibly followed by other words.
	return byName[string.lower(name)] or Look(string.match(note, "%S+") or "") or name;
end

function N.Ambiguous(name, found)
	return string.format("Several players are named %s: %s. Please use the full name.", name, table.concat(found, ", "));
end

-- ------
-- Saved data
-- ------
function N.RebaseStore(list, bench, sync, attend, meta, from)
	-- Rewrite short names from realm 'from' relative to the current realm.
	local function Fix(name)
		if (not name or name == "") then
			return name;
		end
		return EkWaitList_NormalizeName(name, from);
	end
	local function Rekey(t)
		local out = {};
		for key, value in pairs(t) do
			value.name = Fix(value.name);
			out[string.lower(Fix(key))] = value;
		end
		wipe(t);
		for key, value in pairs(out) do
			t[key] = value;
		end
	end
	for i = 1, #(list or {}) do
		list[i].name, list[i].altname = Fix(list[i].name), Fix(list[i].altname);
	end
	Rekey(bench or {});
	for _, e in pairs(sync and sync.entries or {}) do
		e.alt = Fix(e.alt);
	end
	Rekey(sync and sync.entries or {});
	local function RekeyFile(nights, cuts)
		local fixed = {};
		for _, rec in pairs(nights or {}) do
			for _, field in ipairs({ "m", "il", "it", "n", "e" }) do
				local out = {};
				for key, value in pairs(rec[field] or {}) do
					out[string.lower(Fix(key))] = (field == "n") and Fix(value) or value;
				end
				rec[field] = out;
			end
		end
		for key, night in pairs(cuts or {}) do
			if (key ~= "*") then
				fixed[string.lower(Fix(key))] = night;
				cuts[key] = nil;
			end
		end
		for key, night in pairs(fixed) do
			cuts[key] = night;
		end
	end
	RekeyFile(attend, meta and meta.cuts);
	for _, file in ipairs(meta and meta.backups or {}) do
		RekeyFile(file.nights, file.cuts);
	end
end

function N.Login()
	-- Called first by every PLAYER_LOGIN handler; repeat calls do nothing.
	local own = N.OwnRealm();
	if (not own or EkWaitList_HomeRealm == own) then
		return;
	end
	local from = EkWaitList_HomeRealm;
	EkWaitList_HomeRealm = own;
	if (from) then
		N.RebaseStore(EkWaitList_WaitList, EkWaitList_Bench, EkWaitList_SyncData, EkWaitList_Attendance, EkWaitList_AttendMeta, from);
		for _, s in ipairs(EkWaitList_GuildStash or {}) do
			N.RebaseStore(s.list, s.bench, s.sync, s.attend, s.meta, from);
		end
		if ((EkWaitList_SendWaitListTo or "") ~= "") then
			EkWaitList_SendWaitListTo = EkWaitList_NormalizeName(EkWaitList_SendWaitListTo, from);
		end
	end
end
