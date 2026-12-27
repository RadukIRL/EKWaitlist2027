--[[
--
--  EkWaitList attendance (2026). Replaces the EkImport / EkRaidAttend data.
--
--  * A raid night is recorded by itself while you raid. Present means enough
--    minutes in the raid or on the wait list, in any mix: sitting on the bench
--    is showing up. Alts count for the main named in their guild note.
--  * Everything that decides what counts is a rule in RULES below. Each can be
--    changed or turned off. Minutes are saved as seen, so changing "minutes",
--    "days", "nights" or "newcomers" also applies to nights already recorded.
--  * Who is tracked: guild members and anyone added with "track" (recruits),
--    or with "members everyone" whoever raids with you, guild or not.
--  * Item level: the equipped item level at the first look of each night, by
--    inspecting raid members out of combat. Read on mains only, so an alt's
--    gear never looks like a drop. Add-ons cannot read the web Armory.
--  * Sync (this version or later):
--      officers  with guild officers, on the addon officer channel
--      guild     with everyone in the guild
--      <player>  once, with any player, when both ask for it
--    Each player keeps the most minutes anyone saw, and the first item level of
--    the night, so nothing is counted twice and the order of arrival does not
--    matter. Rules and skipped nights are taken from officers only.
--
--  Commands: see A.Command and A.SyncCommand.
--
--]]

-- Saved: [night] = {
--   m = { [key] = minutes },
--   il = { [key] = item level }, it = { [key] = when it was read },
--   n = { [key] = name } for players outside the guild,
--   skip = true or nil, mod = time skip was set }
-- night is a day number; key is a bench key (Rotation.lua).
EkWaitList_Attendance = {};
EkWaitList_AttendRules = {};           -- Saved: { set = { [rule] = value or false (off) }, mod }
EkWaitList_AttendSync = "officers";    -- Saved: "officers", "guild" or "off"
EkWaitList_AttendPanel = nil;          -- Saved: 1 == show the attendance panel, 0 == hide it

EkWaitList_Attend = {};
local A = EkWaitList_Attend;
local Compat = EkWaitList_Compat;
local Names = EkWaitList_Names;

local FS, RS = "\031", "\030";
local SHARE_EVERY = 600;    -- seconds between sending tonight's record
local PARTNER_TIME = 900;   -- seconds an agreed sync with one player lasts
local ALL_NIGHT = 1440;     -- minutes; also what a credit by hand is worth
local KEEP_DAYS = 365;      -- nights are kept this long even if fewer count

local function Say(...)
	EkWaitList_Print(string.format(...));
end

local function Now()
	return EkWaitList_Rotation.Now();
end

-- ------
-- Rules
-- ------
-- Numbers: { name, default, lowest, highest, text }; words: { name, default, { words }, text }.
-- Numbers, and words that include "off", can be turned off.
local RULES = {
	{ "record", "on", { "on", "off" }, "record raid nights by themselves" },
	{ "members", "guild", { "guild", "everyone" }, "who is tracked: guild (and recruits you track), or everyone who raids with you" },
	{ "guildshare", 50, 1, 100, "% of the raid that must be guild members (only with members guild)" },
	{ "place", "raid", { "raid", "anywhere" }, "count a raid group inside raid instances, or anywhere" },
	{ "matchmade", "off", { "on", "off" }, "count Raid Finder and other matchmade groups" },
	{ "minutes", 15, 1, 600, "minutes needed to count as present" },
	{ "bench", "on", { "on", "off" }, "time on the wait list counts as present" },
	{ "online", "on", { "on", "off" }, "guild members on the wait list must be online" },
	{ "days", 60, 1, 365, "days that count; off = all" },
	{ "nights", 3, 1, 50, "fewest nights to measure against, so one night isn't 100%" },
	{ "newcomers", "on", { "on", "off" }, "count from a player's first night; off = all nights" },
	{ "reset", 6, 0, 23, "hour (realm time) at which a new night starts; off = midnight" },
	{ "ties", 15, 1, 600, "attendance decides the bench order when bench time is this close, in minutes" },
	{ "itemlevel", "on", { "on", "off" }, "read item levels at the start of the night" },
};
local ruleByName = {};
for i = 1, #RULES do
	ruleByName[RULES[i][1]] = RULES[i];
end

function A.Rule(name)
	-- The rule's number or word; false if it is off.
	local value = EkWaitList_AttendRules.set and EkWaitList_AttendRules.set[name];
	if (value == nil) then
		value = ruleByName[name][2];
	end
	return value ~= "off" and value;
end
local Rule = A.Rule;

local function ParseRule(name, text)
	-- Returns the value to save for a rule, or nil if the text is not valid.
	local rule = ruleByName[name];
	if (not rule) then
		return nil;
	end
	text = string.lower(text or "");
	if (type(rule[3]) == "table") then
		for i = 1, #rule[3] do
			if (rule[3][i] == text) then
				return text;
			end
		end
		return nil;
	end
	if (text == "off") then
		return "off";
	end
	local value = string.match(text, "^%d+$") and tonumber(text);
	return value and value >= rule[3] and value <= rule[4] and value or nil;
end

-- ------
-- Nights
-- ------
function A.Night()
	-- Number of the current raid night, the same for everyone: the realm's
	-- date, with the small hours belonging to the evening before.
	local t = C_DateAndTime and C_DateAndTime.GetCurrentCalendarTime and C_DateAndTime.GetCurrentCalendarTime();
	if (not t) then
		local d = date("*t");
		t = { year = d.year, month = d.month, monthDay = d.day, hour = d.hour };
	end
	-- Days since 1970-01-01 (proleptic Gregorian calendar).
	local y, m = t.year, t.month;
	if (m <= 2) then
		y, m = y - 1, m + 12;
	end
	local days = 365 * y + math.floor(y / 4) - math.floor(y / 100) + math.floor(y / 400)
		+ math.floor((153 * (m - 3) + 2) / 5) + t.monthDay - 1 - 719468;
	if (t.hour < (Rule("reset") or 0)) then
		days = days - 1;
	end
	return days;
end

local function NightDate(night)
	return date("!%m/%d", night * 86400);
end

local function Record(night)
	local rec = EkWaitList_Attendance[night];
	if (not rec) then
		rec = { m = {} };
		EkWaitList_Attendance[night] = rec;
	end
	rec.il, rec.it, rec.n = rec.il or {}, rec.it or {}, rec.n or {};
	return rec;
end

local function Expired(night)
	return night > A.Night() + 1 or (Rule("days") and night <= A.Night() - KEEP_DAYS);
end

local function Counts(night)
	return not Rule("days") or night > A.Night() - Rule("days");
end

local function Prune()
	for night in pairs(EkWaitList_Attendance) do
		if (Expired(night)) then
			EkWaitList_Attendance[night] = nil;
		end
	end
end

-- ------
-- Percentages
-- ------
local stats;      -- [key] = { present, nights, first, il1, il2 }; nil when it must be worked out again
local outsiders;  -- [key] = name of tracked players outside the guild

local function Stats()
	if (stats) then
		return stats;
	end
	Prune();
	stats, outsiders = {}, {};
	local nights, held = {}, {};
	for night in pairs(EkWaitList_Attendance) do
		if (Counts(night)) then
			table.insert(nights, night);
		end
	end
	table.sort(nights);
	local function Of(key)
		stats[key] = stats[key] or { present = 0, nights = 0 };
		return stats[key];
	end
	for i = 1, #nights do
		local night = nights[i];
		local rec = Record(night);
		for key, name in pairs(rec.n) do
			outsiders[key] = name;
			Of(key);
		end
		for key, level in pairs(rec.il) do
			local s = Of(key);
			s.il1, s.il2 = s.il1 or level, level;
		end
		if (not rec.skip) then
			local counted = false;
			for key, minutes in pairs(rec.m) do
				if (minutes >= (Rule("minutes") or 1)) then
					local s = Of(key);
					s.present, s.first, counted = s.present + 1, s.first or night, true;
				end
			end
			if (counted) then
				table.insert(held, night);
			end
		end
	end
	for _, s in pairs(stats) do
		if (s.first) then
			for i = 1, #held do
				if (held[i] >= s.first or not Rule("newcomers")) then
					s.nights = s.nights + 1;
				end
			end
		end
	end
	return stats;
end

function A.Percent(name)
	-- Returns the attendance %, nights present and nights raided. 0 if never seen.
	local s = Stats()[EkWaitList_Rotation.Key(name) or ""];
	if (not s or s.present == 0) then
		return 0, 0, 0;
	end
	return math.floor(100 * s.present / math.max(s.nights, Rule("nights") or 1) + 0.5), s.present, s.nights;
end

function A.Summary(name)
	-- "75% (3 of 4 nights since 12/03), item level 639 -> 655"
	local percent, present, nights = A.Percent(name);
	local s = Stats()[EkWaitList_Rotation.Key(name) or ""];
	local text;
	if (present > 0) then
		text = string.format("%d%% (%d of %d nights since %s)", percent, present, nights, NightDate(s.first));
	else
		text = "0% (not seen yet)";
	end
	if (s and s.il2) then
		text = text .. ", item level " .. (s.il1 ~= s.il2 and (s.il1 .. " -> ") or "") .. s.il2;
	end
	return text;
end

local function Changed()
	stats = nil;
	EkWaitList_WaitFrame_WaitList_Config();  -- refresh the % of everyone on the list
end
A.Changed = Changed;

-- ------
-- Recording
-- ------
local function InGuild(name)
	return EkWaitList_IsNameInGuild(name) > 0;
end

local function Track(rec, name, minutes)
	-- Add minutes for a player if they are tracked. Returns their key if so.
	local key = EkWaitList_Rotation.Key(name);
	if (not InGuild(name)) then
		if (Rule("members") ~= "everyone" and not (Stats() and outsiders[key])) then
			return nil;
		end
		rec.n[key] = name;
	end
	rec.m[key] = math.min((rec.m[key] or 0) + minutes, ALL_NIGHT);
	return key;
end

local lastRaid = {};  -- names in the raid when they could last be read

local function RaidNames()
	-- Unit names can be secret during an encounter; use the last readable roster then.
	local names = {};
	for i = 1, GetNumGroupMembers() do
		if (UnitExists("raid" .. i)) then
			local name = Names.UnitName("raid" .. i);
			if (not name) then
				return lastRaid;
			end
			table.insert(names, name);
		end
	end
	lastRaid = names;
	return names;
end

local function Ready()
	-- Without a guild there is nothing to wait for. In one, wait until its own
	-- data is in use and its roster is known, or members would look like outsiders.
	if (not IsInGuild()) then
		return true;
	end
	return EkWaitList_Sync.CheckGuild() and EkWaitList_IsNameInGuild(Names.UnitName("player")) > 0;
end

function A.IsRaidNight()
	if (not Rule("record") or not IsInRaid() or not Ready()) then
		return false;
	end
	if (not Rule("matchmade") and IsInGroup(LE_PARTY_CATEGORY_INSTANCE or 2)) then
		return false;
	end
	if (Rule("place") == "raid" and select(2, GetInstanceInfo()) ~= "raid") then
		return false;
	end
	if (Rule("members") == "guild" and Rule("guildshare")) then
		local names, members = RaidNames(), 0;
		for i = 1, #names do
			if (InGuild(names[i])) then
				members = members + 1;
			end
		end
		return members > 0 and members * 100 >= #names * Rule("guildshare");
	end
	return true;
end

local dirty = false;
local lastShared = 0;

function A.Sample()
	-- Once a minute: add a minute for everyone who is here.
	if (not A.IsRaidNight()) then
		return;
	end
	local rec, here = Record(A.Night()), {};
	local function Here(name)
		local key = EkWaitList_Rotation.Key(name);
		if (key and not here[key]) then
			here[key] = true;
			Track(rec, name, 1);
		end
	end
	local names = RaidNames();
	for i = 1, #names do
		Here(names[i]);
	end
	if (Rule("bench")) then
		-- Guild members must have a character online. For others the client cannot tell.
		local online = {};
		for i = 1, #EkWaitList_GuildInfo do
			local g = EkWaitList_GuildInfo[i];
			if (g["online"]) then
				online[string.lower(g["main"])] = true;
			end
		end
		for i = 1, #EkWaitList_WaitList do
			local e = EkWaitList_WaitList[i];
			local other = EkWaitList_Rotation.Key(e.altname);  -- the character they wait on
			if (not Rule("online") or not InGuild(e.name) or online[EkWaitList_Rotation.Key(e.name)] or (other and online[other])) then
				Here(e.name);
			end
		end
	end
	dirty = true;
	Changed();
	EkWaitList_GuildRoster();  -- keep "online" current for the next sample
	if (GetTime() - lastShared >= SHARE_EVERY) then
		A.Share(A.Night());
	end
end

-- ------
-- Item level at the start of the night
-- ------
local inspecting;      -- { unit, name, guid } while waiting for the server
local nextInspect = 1;

local function SaveItemLevel(name, level)
	if (not name or Compat.IsSecret(level) or type(level) ~= "number" or level < 1) then
		return;
	end
	local rec = Record(A.Night());
	local key = EkWaitList_Rotation.Key(name);
	-- Mains only, and only players who are being recorded tonight.
	if (key == string.lower(name) and rec.m[key] and not rec.il[key]) then
		rec.il[key], rec.it[key] = math.floor(level), Now();
		dirty = true;
		Changed();
	end
end

function A.ReadItemLevels()
	-- Every few seconds: ourselves, then the next raid member without a reading tonight.
	if (not Rule("itemlevel") or InCombatLockdown() or Compat.ChatLocked() or not A.IsRaidNight()) then
		return;
	end
	local rec = EkWaitList_Attendance[A.Night()];
	if (not rec) then
		return;
	end
	if (GetAverageItemLevel) then
		SaveItemLevel(Names.UnitName("player"), (select(2, GetAverageItemLevel())));
	end
	-- The game has one inspection at a time: stay out of the way while the player is inspecting.
	if (not (NotifyInspect and CanInspect and C_PaperDollInfo and C_PaperDollInfo.GetInspectItemLevel)
		or (InspectFrame and (InspectFrame:IsShown() or InspectFrame.unit))) then
		inspecting = nil;
		return;
	end
	local num = GetNumGroupMembers();
	for _ = 1, num do
		local unit = "raid" .. nextInspect;
		nextInspect = nextInspect % num + 1;
		local name = UnitExists(unit) and Names.UnitName(unit);
		local key = name and EkWaitList_Rotation.Key(name);
		if (key and key == string.lower(name) and rec.m[key] and not (rec.il and rec.il[key])
			and not UnitIsUnit(unit, "player") and UnitIsConnected(unit) and CanInspect(unit)) then
			inspecting = { unit = unit, name = name, guid = UnitGUID(unit) };
			NotifyInspect(unit);
			return;
		end
	end
end

local function InspectReady(guid)
	local i = inspecting;
	if (not i or Compat.IsSecret(guid) or Compat.IsSecret(i.guid) or guid ~= i.guid or Names.UnitName(i.unit) ~= i.name) then
		return;  -- not ours, or the raid was rearranged meanwhile
	end
	inspecting = nil;
	SaveItemLevel(i.name, C_PaperDollInfo.GetInspectItemLevel(i.unit));
	if (ClearInspectPlayer and not (InspectFrame and InspectFrame:IsShown())) then
		ClearInspectPlayer();
	end
end

-- ------
-- Sync. target is a player's name, or nil for the guild.
-- ------
local partners = {};    -- [player] = until when we sync with them
local requests = {};    -- [player] = digest received before we agreed
local asked = {};       -- [player] = when we last told the user about a request
local lastDigest = {};  -- [player or ""] = when we last sent our digest
local pending = {};     -- [player or ""] = { [night] = true } still to send

local function Pack(night, rec)
	-- Record: night, skip, mod; then for each player: name, minutes, item level, when read, outside the guild.
	local parts = { table.concat({ night, rec.skip and 1 or 0, rec.mod or 0 }, FS) };
	for key, minutes in pairs(rec.m) do
		table.insert(parts, table.concat({
			Names.ToWire(rec.n[key] or key), minutes, rec.il[key] or 0, rec.it[key] or 0, rec.n[key] and 1 or 0,
		}, FS));
	end
	return table.concat(parts, RS);
end

local function Sum(rec)
	-- A checksum of the players, minutes and item levels, independent of their
	-- order and of the realm of whoever computes it.
	local count, total = 0, 0;
	for key, minutes in pairs(rec.m) do
		local text = string.lower(Names.ToWire(key)) .. FS .. minutes .. FS .. (rec.il and rec.il[key] or 0) .. FS .. (rec.it and rec.it[key] or 0);
		local hash = 7;
		for i = 1, #text do
			hash = (hash * 31 + string.byte(text, i)) % 1000000007;
		end
		count, total = count + 1, (total + hash) % 1000000007;
	end
	return table.concat({ count, total, rec.mod or 0 }, FS);
end

function A.Share(night, target)
	if (EkWaitList_Attendance[night] and EkWaitList_Sync.SendAttend("T", Pack(night, Record(night)), target)
		and not target and night == A.Night()) then
		dirty, lastShared = false, GetTime();
	end
end

function A.SendDigest(target)
	-- A line per night, so that others can tell which nights we lack.
	Prune();
	local parts = {};
	for night, rec in pairs(EkWaitList_Attendance) do
		if (Counts(night)) then
			table.insert(parts, night .. FS .. Sum(rec));
		end
	end
	if (EkWaitList_Sync.SendAttend("D", table.concat(parts, RS), target)) then
		lastDigest[target or ""] = GetTime();
	end
end

local function SendRules()
	if (not IsInGuild() or EkWaitList_Sync.IAmOfficer()) then
		local parts = { tostring(EkWaitList_AttendRules.mod or 0) };
		for name, value in pairs(EkWaitList_AttendRules.set or {}) do
			table.insert(parts, name .. FS .. value);
		end
		EkWaitList_Sync.SendAttend("R", table.concat(parts, RS));
	end
end

function A.Hello()
	-- After login or turning sync on: say what we have; others send what differs.
	SendRules();
	A.SendDigest();
end

local function OnDigest(payload, target)
	local theirs, theyHaveNews, news = {}, false, false;
	for line in string.gmatch(payload, "[^" .. RS .. "]+") do
		local night, sum = string.match(line, "^(%d+)" .. FS .. "(.*)$");
		night = tonumber(night);
		if (night and not Expired(night)) then
			theirs[night] = sum;
			local rec = EkWaitList_Attendance[night];
			theyHaveNews = theyHaveNews or not rec or Sum(rec) ~= sum;
		end
	end
	local list = pending[target or ""] or {};
	pending[target or ""] = list;
	for night, rec in pairs(EkWaitList_Attendance) do
		if (Counts(night) and theirs[night] ~= Sum(rec)) then
			list[night], news = true, true;
		end
	end
	if (theyHaveNews and GetTime() - (lastDigest[target or ""] or -60) >= 60) then
		A.SendDigest(target);
	end
	if (target and not news and not theyHaveNews) then
		Say("Attendance is in sync with %s.", target);
	end
end

local function SendPending()
	-- One night at a time, in random order: with several officers online, each
	-- drops the nights another has just sent.
	if (EkWaitList_Sync.QueueSize() > 2) then
		return;
	end
	for target, list in pairs(pending) do
		local nights = {};
		for night in pairs(list) do
			table.insert(nights, night);
		end
		if (#nights == 0) then
			pending[target] = nil;
		else
			local night = nights[math.random(#nights)];
			list[night] = nil;
			A.Share(night, target ~= "" and target or nil);
		end
		return;
	end
end

local function OnNight(payload, realm, trusted, from)
	local night, theirs;
	for line in string.gmatch(payload, "[^" .. RS .. "]+") do
		if (not night) then
			local n, skip, mod = string.match(line, "^(%d+)" .. FS .. "(%d)" .. FS .. "(%d+)$");
			night = tonumber(n);
			if (not night or Expired(night)) then
				return;
			end
			theirs = { m = {}, il = {}, it = {}, n = {}, skip = (skip == "1") or nil, mod = tonumber(mod) };
		else
			local name, minutes, level, at, outside = string.match(line,
				"^(.-)" .. FS .. "(%d+)" .. FS .. "(%d+)" .. FS .. "(%d+)" .. FS .. "(%d)$");
			name = EkWaitList_NormalizeName(name, realm);
			if (name ~= "") then
				local key = EkWaitList_Rotation.Key(name);
				theirs.m[key] = math.max(theirs.m[key] or 0, math.min(tonumber(minutes), ALL_NIGHT));
				if (tonumber(level) > 0) then
					theirs.il[key], theirs.it[key] = tonumber(level), tonumber(at);
				end
				if (outside == "1" and not InGuild(name)) then
					theirs.n[key] = name;
				end
			end
		end
	end
	if (not night) then
		return;
	end
	local rec = Record(night);
	if (trusted and theirs.mod > (rec.mod or 0)) then
		rec.skip, rec.mod = theirs.skip, theirs.mod;
	end
	for key, minutes in pairs(theirs.m) do
		rec.m[key] = math.max(rec.m[key] or 0, minutes);
		rec.n[key] = rec.n[key] or theirs.n[key];
		local level, at = theirs.il[key], theirs.it[key];
		if (level and (not rec.il[key] or at < rec.it[key] or (at == rec.it[key] and level > rec.il[key]))) then
			rec.il[key], rec.it[key] = level, at;  -- the first reading of the night
		end
	end
	if (not from and pending[""] and Sum(rec) == Sum(theirs)) then
		pending[""][night] = nil;  -- someone else just sent what we were going to
	end
	Changed();
end

local function OnRules(payload)
	local mod, set = nil, {};
	for line in string.gmatch(payload, "[^" .. RS .. "]+") do
		if (not mod) then
			mod = tonumber(line);
			if (not mod) then
				return;
			end
		else
			local name, text = string.match(line, "^(%a+)" .. FS .. "(.+)$");
			if (name) then
				set[name] = ParseRule(name, text);
			end
		end
	end
	local mine = EkWaitList_AttendRules.mod or 0;
	if (mod and mod < mine) then
		if (EkWaitList_Sync.IAmOfficer()) then
			SendRules();
			return;
		end
	elseif (not mod or mod == mine) then
		return;
	end
	EkWaitList_AttendRules = { set = set, mod = mod };
	Changed();
	Say("Attendance rules updated by an officer. See %s attendance rules.", EkWaitList_Slash1);
end

function A.Receive(kind, payload, sender, private)
	-- private: sent to us alone, so it needs our consent; otherwise it came over the guild.
	local realm = Names.RealmOf(sender);
	if (private) then
		local who = string.lower(sender);
		local agreed = partners[who] and GetTime() < partners[who];
		if (kind == "D" and agreed) then
			OnDigest(payload, sender);
		elseif (kind == "D") then
			requests[who] = payload;
			if (GetTime() - (asked[who] or -300) >= 300) then
				asked[who] = GetTime();
				Say("%s wants to sync attendance with you. To accept: %s sync attendance %s", sender, EkWaitList_Slash1, sender);
			end
		elseif (kind == "T" and agreed) then
			OnNight(payload, realm, true, sender);
			if (not partners[who .. "#"]) then
				partners[who .. "#"] = true;
				Say("Receiving attendance from %s.", sender);
			end
		end
		return;
	end
	local officer = EkWaitList_Sync.SenderIsOfficer(sender);
	if (EkWaitList_AttendSync == "off" or not (officer or EkWaitList_AttendSync == "guild")) then
		return;
	end
	if (kind == "D") then
		OnDigest(payload);
	elseif (kind == "T") then
		OnNight(payload, realm, officer);
	elseif (kind == "R" and officer) then
		OnRules(payload);
	end
end

function A.SyncText()
	return "Sync attendance: " .. ((IsInGuild() or EkWaitList_AttendSync == "off") and EkWaitList_AttendSync or "not in a guild");
end

function A.SetSync(mode)
	EkWaitList_AttendSync = mode;
	if (mode ~= "off") then
		A.Hello();
	end
	EkWaitList_Print(A.SyncText());
end

function A.SyncCommand(text)
	-- /ekwl sync attendance [officers|guild|off|<player>]
	text = string.match(text or "", "^%s*(.-)%s*$");
	local word = string.lower(text);
	if (word == "") then
		EkWaitList_Print(A.SyncText());
		EkWaitList_Print2(EkWaitList_Slash1 .. " sync attendance <officers|guild|off> -- With your guild's officers, or the whole guild.");
		EkWaitList_Print2(EkWaitList_Slash1 .. " sync attendance <player> -- Once, with any player who has this version.");
		return;
	elseif (word == "off") then
		A.SetSync("off");
		return;
	elseif (word == "officers" or word == "guild") then
		if (IsInGuild()) then
			A.SetSync(word);
		else
			Say("You are not in a guild. You can sync with one player: %s sync attendance <player>", EkWaitList_Slash1);
		end
		return;
	end
	local name, found = Names.Resolve(text);
	if (found) then
		EkWaitList_Print(Names.Ambiguous(name, found));
		return;
	end
	local who = string.lower(name);
	if (name == Names.UnitName("player")) then
		EkWaitList_Print("That is you.");
		return;
	end
	partners[who], partners[who .. "#"] = GetTime() + PARTNER_TIME, nil;
	A.SendDigest(name);
	if (requests[who]) then
		Say("Syncing attendance with %s.", name);
		OnDigest(requests[who], name);
		requests[who] = nil;
	else
		Say("Asked %s to sync attendance. Both of you need this version, and they must accept.", name);
	end
end

-- ------
-- Commands
-- ------
function A.List()
	-- Everyone who is tracked, best attendance first: { name, percent, level, outside }.
	local list = {};
	Stats();
	local function Add(name, key, outside)
		if (stats[key]) then
			table.insert(list, { name = name, percent = (A.Percent(name)), level = stats[key].il2, outside = outside });
		end
	end
	for i = 1, #EkWaitList_GuildInfo do
		local g = EkWaitList_GuildInfo[i];
		if (g["lower"] == string.lower(g["main"])) then  -- mains only
			Add(g["name"], g["lower"]);
		end
	end
	for key, name in pairs(outsiders) do
		if (not InGuild(name)) then
			Add(name, key, IsInGuild());
		end
	end
	table.sort(list, function(a, b)
		if (a.percent ~= b.percent) then return a.percent > b.percent; end
		return a.name < b.name;
	end);
	return list;
end

function A.PrintAll()
	local list = A.List();
	if (#list == 0) then
		EkWaitList_Print("No attendance yet. It is recorded while you raid.");
		if (not IsInGuild() and Rule("members") == "guild") then
			Say("You are not in a guild. To track everyone who raids with you: %s attendance set members everyone", EkWaitList_Slash1);
		end
		return;
	end
	EkWaitList_Print("Attendance" .. (Rule("days") and (", last " .. Rule("days") .. " days") or "") .. ":");
	for i = 1, #list do
		EkWaitList_Print2(list[i].name .. (list[i].outside and " (not in guild)" or "") .. ": " .. A.Summary(list[i].name));
	end
end

local function PrintPlayer(name)
	-- Summary, then the latest nights with minutes and item level.
	EkWaitList_Print(name .. ": " .. A.Summary(name));
	local key, nights = EkWaitList_Rotation.Key(name), {};
	for night, rec in pairs(EkWaitList_Attendance) do
		if (Counts(night) and (rec.m[key] or 0) > 0) then
			table.insert(nights, night);
		end
	end
	table.sort(nights, function(a, b) return a > b; end);
	for i = 1, math.min(#nights, 10) do
		local rec = Record(nights[i]);
		EkWaitList_Print2(string.format("%s: %s%s%s", NightDate(nights[i]),
			rec.m[key] >= ALL_NIGHT and "credited" or (rec.m[key] .. " min"),
			rec.il[key] and (", item level " .. rec.il[key]) or "", rec.skip and " (not counted)" or ""));
	end
end

local function PrintRules()
	EkWaitList_Print("Attendance rules (* = changed):");
	for i = 1, #RULES do
		local rule = RULES[i];
		local value = Rule(rule[1]) or "off";
		EkWaitList_Print2(string.format("%s%s = %s -- %s", value ~= rule[2] and "* " or "", rule[1], value, rule[#rule]));
	end
	EkWaitList_Print2(EkWaitList_Slash1 .. " attendance set <rule> <value|off|default>, or set default for all of them");
end

local function SetRule(text)
	local name, value = string.match(string.lower(text), "^(%a+)%s*(%w*)$");
	local set = {};
	for k, v in pairs(EkWaitList_AttendRules.set or {}) do
		set[k] = v;
	end
	if (name == "default" and value == "") then
		set = {};
	elseif (ruleByName[name] and value == "default") then
		set[name] = nil;
	elseif (ruleByName[name] and ParseRule(name, value) ~= nil) then
		set[name] = ParseRule(name, value);
	elseif (ruleByName[name]) then
		local rule = ruleByName[name];
		Say("%s can be %s.", name, type(rule[3]) == "table" and table.concat(rule[3], " or ") or (rule[3] .. " to " .. rule[4] .. ", or off"));
		return;
	else
		PrintRules();
		return;
	end
	EkWaitList_AttendRules = { set = set, mod = math.max(Now(), (EkWaitList_AttendRules.mod or 0) + 1) };
	Changed();
	SendRules();
	if (name == "default") then
		EkWaitList_Print("All attendance rules are back to their defaults.");
	else
		Say("%s = %s", name, Rule(name) or "off");
	end
end

function A.Command(command, rest)
	-- /ekwl attendance [<name>|track <name>|add <name>|skip|rules|set <rule> <value>]
	if (command ~= "attendance" and command ~= "att") then
		return false;
	end
	EkWaitList_GetGuildInfo(1);
	local word, arg = string.match(rest or "", "^%s*(%S*)%s*(.-)%s*$");
	word = string.lower(word);
	if (word == "") then
		A.PrintAll();
		return true;
	elseif (word == "rules" and arg == "") then
		PrintRules();
		return true;
	end
	if (IsInGuild() and not EkWaitList_Sync.CheckGuild()) then
		EkWaitList_Print("Guild information is not available yet. Try again in a moment.");
		return true;
	end

	if (word == "set" or (word == "skip" and arg == "")) then
		-- These are the same for everyone who syncs, so officers decide.
		if (IsInGuild() and EkWaitList_AttendSync ~= "off" and not EkWaitList_Sync.IAmOfficer()) then
			Say("Only officers can change this while attendance is synced (%s sync attendance off).", EkWaitList_Slash1);
		elseif (word == "set") then
			SetRule(arg);
		elseif (not EkWaitList_Attendance[A.Night()]) then
			EkWaitList_Print("Nothing is recorded for tonight.");
		else
			local rec = EkWaitList_Attendance[A.Night()];
			rec.skip = not rec.skip or nil;
			rec.mod = math.max(Now(), (rec.mod or 0) + 1);
			Changed();
			A.Share(A.Night());
			EkWaitList_Print(rec.skip and "Tonight does not count for attendance." or "Tonight counts for attendance.");
		end
		return true;
	end

	local change = (word == "add" or word == "track") and arg ~= "";
	local name, found = Names.Resolve(change and arg or rest);
	if (found) then
		EkWaitList_Print(Names.Ambiguous(name, found));
		return true;
	end
	Stats();
	local key = EkWaitList_Rotation.Key(name);
	local known = InGuild(name) or outsiders[key];
	if (word == "track" and change) then
		if (InGuild(name)) then
			Say("%s is in the guild and is tracked already.", name);
		else
			local rec = Record(A.Night());
			rec.n[key], rec.m[key] = name, rec.m[key] or 0;
			Changed();
			A.Share(A.Night());
			Say("Tracking %s.", name);
		end
	elseif (not known) then
		Say("%s is not in the guild. To track them: %s attendance track %s", name, EkWaitList_Slash1, name);
	elseif (change) then
		local rec = Record(A.Night());
		rec.m[key] = ALL_NIGHT;
		if (not InGuild(name)) then
			rec.n[key] = name;
		end
		Changed();
		A.Share(A.Night());
		Say("%s is credited for tonight.", name);
	else
		PrintPlayer(name);
	end
	return true;
end

-- ------
-- "Attendance" panel, below "Next up"
-- ------
local ROWS = 12;
local panel;

function A.CreatePanel(anchor)
	-- Called at login by Rotation.lua, with the "Next up" panel.
	if (panel) then
		return;
	end
	if (EkWaitList_AttendPanel == nil) then
		-- First login with attendance. Earlier versions had none, and saved "show rank" for the last column.
		EkWaitList_AttendPanel = 1;
		EkWaitList_ShowRank = 0;
	end
	panel = CreateFrame("Frame", "EkWaitList_AttendanceFrame", EkWaitList_Frame_, "BackdropTemplate");
	panel:SetSize(230, 262);
	panel:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, 0);
	panel:SetBackdrop(BACKDROP_DIALOG_32_32);
	panel:EnableMouse(true);
	panel:EnableMouseWheel(true);
	panel.offset = 0;

	local function Text(parent, font, justify, left, width, top, text)
		local fs = parent:CreateFontString(nil, "ARTWORK", font);
		fs:SetPoint("TOPLEFT", left, top);
		fs:SetSize(width, 14);
		fs:SetJustifyH(justify);
		fs:SetText(text);
		return fs;
	end
	local title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal");
	title:SetPoint("TOP", 0, -16);
	title:SetText("Attendance");
	Text(panel, "GameFontNormalSmall", "LEFT", 18, 106, -34, "Name");
	Text(panel, "GameFontNormalSmall", "RIGHT", 124, 40, -34, "Att.%");
	Text(panel, "GameFontNormalSmall", "RIGHT", 164, 48, -34, "iLvl");

	panel.Rows = {};
	for i = 1, ROWS do
		local row = CreateFrame("Button", nil, panel);
		row:SetSize(194, 15);
		row:SetPoint("TOPLEFT", 18, -50 - (i - 1) * 15);
		row.Name = Text(row, "GameFontHighlightSmall", "LEFT", 0, 106, 0, "");
		row.Percent = Text(row, "GameFontHighlightSmall", "RIGHT", 106, 40, 0, "");
		row.Level = Text(row, "GameFontHighlightSmall", "RIGHT", 146, 48, 0, "");
		row:SetScript("OnClick", function(self)
			if (self.player) then
				PrintPlayer(self.player);
			end
		end);
		row:SetScript("OnEnter", function(self)
			if (self.player) then
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
				GameTooltip:SetText(self.player .. (self.outside and " (not in guild)" or "") .. "\n" .. A.Summary(self.player)
					.. "\nClick to list the nights in chat.", 1, 1, 1);
				GameTooltip:Show();
			end
		end);
		row:SetScript("OnLeave", function() GameTooltip:Hide(); end);
		panel.Rows[i] = row;
	end
	panel.Empty = panel:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall");
	panel.Empty:SetPoint("TOPLEFT", 18, -54);
	panel.Empty:SetPoint("RIGHT", -18, 0);
	panel.Empty:SetJustifyH("LEFT");
	panel.Status = panel:CreateFontString(nil, "ARTWORK", "GameFontDisableSmall");
	panel.Status:SetPoint("BOTTOMLEFT", 18, 16);

	panel:SetScript("OnMouseWheel", function(self, delta)
		self.offset = self.offset - delta * 3;
		A.UpdatePanel();
	end);
	panel.elapsed = 0;
	panel:SetScript("OnUpdate", function(self, elapsed)
		self.elapsed = self.elapsed + elapsed;
		if (self.elapsed >= 2) then
			self.elapsed = 0;
			A.UpdatePanel();
		end
	end);
	panel:SetScript("OnShow", function() A.UpdatePanel(); end);
	panel:SetShown(EkWaitList_AttendPanel == 1);
	A.UpdatePanel();
end

function A.TogglePanel()
	EkWaitList_AttendPanel = (EkWaitList_AttendPanel == 1) and 0 or 1;
	if (panel) then
		panel:SetShown(EkWaitList_AttendPanel == 1);
		A.UpdatePanel();
	end
end

function A.UpdatePanel()
	if (not panel or not panel:IsVisible()) then
		return;
	end
	EkWaitList_GetGuildInfo(1);
	local list = A.List();
	panel.offset = math.max(0, math.min(panel.offset, #list - ROWS));
	for i = 1, ROWS do
		local row, e = panel.Rows[i], list[i + panel.offset];
		row.player, row.outside = e and e.name, e and e.outside;
		row.Name:SetText(e and ((e.outside and "* " or "") .. e.name) or "");
		row.Percent:SetText(e and (e.percent .. "%") or "");
		row.Level:SetText(e and e.level or "");
	end
	if (#list > 0) then
		panel.Empty:SetText("");
	elseif (not IsInGuild() and Rule("members") == "guild") then
		panel.Empty:SetText("You are not in a guild. To track whoever raids with you, type\n" .. EkWaitList_Slash1 .. " attendance set members everyone");
	else
		panel.Empty:SetText("Nothing recorded yet. It fills in while you raid.");
	end
	panel.Status:SetText((A.IsRaidNight() and "Recording" or "Not recording")
		.. (#list > ROWS and string.format(", %d-%d of %d (scroll)", panel.offset + 1, panel.offset + ROWS, #list) or ""));
end

-- ------
-- Events and timer
-- ------
local frame = CreateFrame("Frame");
Compat.RegisterEventIfValid(frame, "INSPECT_READY");
frame:SetScript("OnEvent", function(self, event, guid)
	InspectReady(guid);
end);
frame.minute, frame.step = 0, 0;
frame:SetScript("OnUpdate", function(self, elapsed)
	self.minute, self.step = self.minute + elapsed, self.step + elapsed;
	if (self.step < 3 or not EkWaitList_VarsLoaded) then
		return;
	end
	self.step = 0;
	SendPending();
	A.ReadItemLevels();
	if (self.minute >= 60) then
		self.minute = math.min(self.minute - 60, 59);
		A.Sample();
		if (dirty and not IsInRaid()) then
			dirty = false;
			A.Share(A.Night());  -- the raid is over: send the final record
		end
	end
end);
