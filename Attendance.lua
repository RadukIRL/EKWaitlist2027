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
--  * Your record is yours. It changes only through what you record, what you
--    edit, and what you accept from others:
--      updates   other officers have a night, or players on it, that you lack.
--                They are offered; accepting only ever adds.
--      a file    someone sends you their whole edited record. You can add what
--                you lack, replace yours with it, or decline.
--    An accept first keeps the record as it was. Two such versions are kept.
--    They go on recording, so going back does not lose the raid you are in.
--  * An edit is final: later recording and updates leave that entry alone.
--  * Rules are taken over from guild officers, as they apply to everyone.
--
--  Commands: see A.Command and A.SyncCommand.
--
--]]

-- Saved: [night] = {
--   m = { [key] = minutes },
--   il = { [key] = item level }, it = { [key] = when it was read },
--   n = { [key] = name } for players outside the guild,
--   e = { [key] = true } where the minutes were edited,
--   gone = true if the night was deleted,
--   skip = true or nil, mod = time skip was set }
-- night is a day number; key is a bench key (Rotation.lua).
EkWaitList_Attendance = {};
EkWaitList_AttendMeta = {};            -- Saved: { cuts, ignored, backups }, see Meta()
EkWaitList_AttendRules = {};           -- Saved: { set = { [rule] = value or false (off) }, mod }
EkWaitList_AttendSync = "officers";    -- Saved: whose updates to look for: "officers", "guild" or "off"
EkWaitList_AttendPanel = nil;          -- Saved: 1 == show the attendance panel, 0 == hide it

EkWaitList_Attend = {};
local A = EkWaitList_Attend;
local Compat = EkWaitList_Compat;
local Names = EkWaitList_Names;

local FS, RS, GS = "\031", "\030", "\029";
local ALL_NIGHT = 1440;     -- minutes; also what a credit by hand is worth
local KEEP_DAYS = 365;      -- nights are kept this long even if fewer count
local VERSIONS = 2;         -- earlier versions kept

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

-- A file is { nights = { [night] = record }, cuts }: the current one, or an earlier version.
local function Meta()
	-- cuts: [key] = last night dropped when a player was removed ("*" = every player, by pruning)
	-- ignored: [night] = { [checksum] = true } of updates we don't want
	-- backups: earlier versions, latest first: files with time and why
	local meta = EkWaitList_AttendMeta;
	meta.cuts, meta.ignored, meta.backups = meta.cuts or {}, meta.ignored or {}, meta.backups or {};
	return meta;
end

local function Current()
	return { nights = EkWaitList_Attendance, cuts = Meta().cuts };
end

local function Files()
	-- What is recorded goes into earlier versions too.
	local files = { Current() };
	for _, file in ipairs(Meta().backups) do
		table.insert(files, file);
	end
	return files;
end

local function RecordIn(file, night)
	local rec = file.nights[night];
	if (not rec) then
		rec = { m = {} };
		file.nights[night] = rec;
	end
	rec.il, rec.it, rec.n, rec.e = rec.il or {}, rec.it or {}, rec.n or {}, rec.e or {};
	return rec;
end

local function Record(night)
	return RecordIn(Current(), night);
end

local function Frozen(file, night)
	-- Was the night deleted or pruned?
	return (file.cuts["*"] or 0) >= night or (file.nights[night] and file.nights[night].gone) or false;
end

local function Final(file, night, key)
	-- Has this entry been edited or removed by hand?
	local rec = file.nights[night];
	return (rec and rec.e and rec.e[key]) or (file.cuts[key] or 0) >= night;
end

local function Copy(value)
	if (type(value) ~= "table") then
		return value;
	end
	local out = {};
	for k, v in pairs(value) do
		out[k] = Copy(v);
	end
	return out;
end

local function Expired(night)
	return night > A.Night() + 1 or (Rule("days") and night <= A.Night() - KEEP_DAYS);
end

local function Counts(night)
	return not Rule("days") or night > A.Night() - Rule("days");
end

local function Prune()
	for _, file in ipairs(Files()) do
		for night in pairs(file.nights) do
			if (Expired(night)) then
				file.nights[night] = nil;
			end
		end
	end
	for night in pairs(Meta().ignored) do
		if (Expired(night)) then
			Meta().ignored[night] = nil;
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

local function Track(file, night, name, key)
	-- Add a minute for a player, if they are tracked and not edited.
	if (Final(file, night, key)) then
		return;
	end
	local rec = RecordIn(file, night);
	if (not InGuild(name)) then
		local known = Rule("members") == "everyone";
		for other, r in pairs(file.nights) do
			known = known or (Counts(other) and r.n and r.n[key]);
		end
		if (not known) then
			return;
		end
		rec.n[key] = name;
	end
	rec.m[key] = math.min((rec.m[key] or 0) + 1, ALL_NIGHT);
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

local dirty = false;  -- recorded something since the night was last offered to others

function A.Sample()
	-- Once a minute: add a minute for everyone who is here.
	if (not A.IsRaidNight()) then
		return;
	end
	local night, here = A.Night(), {};
	local function Here(name)
		local key = EkWaitList_Rotation.Key(name);
		if (key and not here[key]) then
			here[key] = name;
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
	for _, file in ipairs(Files()) do
		if (not Frozen(file, night)) then
			RecordIn(file, night);
			for key, name in pairs(here) do
				Track(file, night, name, key);
			end
		end
	end
	dirty = true;
	Changed();
	EkWaitList_GuildRoster();  -- keep "online" current for the next sample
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
	local key = EkWaitList_Rotation.Key(name);
	if (key ~= string.lower(name)) then
		return;  -- Mains only.
	end
	for _, file in ipairs(Files()) do
		-- Only players who are being recorded tonight.
		local rec = file.nights[A.Night()] and RecordIn(file, A.Night());
		if (rec and rec.m[key] and not rec.il[key]) then
			rec.il[key], rec.it[key] = math.floor(level), Now();
			Changed();
		end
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
-- Editing. Each edit can be undone until you log out or change versions.
-- ------
local undo = {};  -- { label, cuts, cells = { { night, key or nil, old } } }

local function Begin(label)
	local edit = { label = label, cuts = Copy(Meta().cuts), cells = {} };
	table.insert(undo, edit);
	if (#undo > 20) then
		table.remove(undo, 1);
	end
	return edit;
end

local function Touch(edit, night, key)
	-- Remember one player's entry, or the whole night.
	local rec, old = EkWaitList_Attendance[night], false;
	if (rec and key) then
		rec = Record(night);
		old = { m = rec.m[key], il = rec.il[key], it = rec.it[key], n = rec.n[key], e = rec.e[key] };
	elseif (rec) then
		old = Copy(rec);
	end
	table.insert(edit.cells, { night = night, key = key, old = old });
end

function A.Undo()
	local edit = table.remove(undo);
	if (not edit) then
		EkWaitList_Print("Nothing to undo.");
		return;
	end
	Meta().cuts = edit.cuts;
	for i = #edit.cells, 1, -1 do
		local c = edit.cells[i];
		if (not c.key or not c.old) then
			EkWaitList_Attendance[c.night] = c.old or nil;
		else
			local rec = Record(c.night);
			for _, field in ipairs({ "m", "il", "it", "n", "e" }) do
				rec[field][c.key] = c.old[field];
			end
		end
	end
	Changed();
	Say("Undone: %s.", edit.label);
end

local function NameOf(key)
	local pos = EkWaitList_IsNameInGuild(key);
	if (pos > 0) then
		return EkWaitList_GuildInfo[pos]["name"];
	end
	Stats();
	return outsiders[key] or EkWaitList_NormalizeName(key);
end

function A.SetMinutes(key, night, minutes)
	-- 0 = absent, ALL_NIGHT = present whatever the rules say.
	local name = NameOf(key);
	local edit = Begin(string.format("%s on %s", name, NightDate(night)));
	if (Frozen(Current(), night)) then
		Touch(edit, night);
		EkWaitList_Attendance[night] = nil;
	else
		Touch(edit, night, EkWaitList_Attendance[night] and key);
	end
	local rec = Record(night);
	rec.m[key], rec.e[key] = minutes, true;
	if (not InGuild(name)) then
		rec.n[key] = name;
	end
	Changed();
end

local function IsPresent(rec, key)
	return (rec.m[key] or 0) >= (Rule("minutes") or 1);
end

function A.TogglePresent(key, night)
	A.SetMinutes(key, night, IsPresent(Record(night), key) and 0 or ALL_NIGHT);
end

function A.RemovePlayer(key)
	local name = NameOf(key);
	local edit = Begin("removing " .. name);
	for night in pairs(EkWaitList_Attendance) do
		Touch(edit, night, key);
		local rec = Record(night);
		rec.m[key], rec.il[key], rec.it[key], rec.n[key], rec.e[key] = nil, nil, nil, nil, nil;
	end
	Meta().cuts[key] = A.Night();
	Changed();
	Say("Removed %s from all nights. They are listed again if they are tracked on a later night.", name);
end

function A.DeleteNight(night)
	Touch(Begin("deleting " .. NightDate(night)), night);
	EkWaitList_Attendance[night] = { m = {}, gone = true };
	Changed();
	Say("Deleted %s.", NightDate(night));
end

function A.PruneNights(days)
	local last, count = A.Night() - days, 0;
	local edit = Begin("pruning nights before " .. NightDate(last + 1));
	for night, rec in pairs(EkWaitList_Attendance) do
		if (night <= last) then
			Touch(edit, night);
			EkWaitList_Attendance[night] = nil;
			count = count + (rec.gone and 0 or 1);
		end
	end
	Meta().cuts["*"] = math.max(Meta().cuts["*"] or 0, last);
	Changed();
	Say("Pruned %d nights older than %d days.", count, days);
end

function A.ToggleSkip(night)
	local rec = Record(night);
	rec.skip = not rec.skip or nil;
	rec.mod = math.max(Now(), (rec.mod or 0) + 1);
	Changed();
	Say("%s %s for attendance.", NightDate(night), rec.skip and "does not count" or "counts");
end

-- ------
-- Versions
-- ------
local function Use(file)
	EkWaitList_Attendance, Meta().cuts = file.nights, file.cuts;
	undo = {};
	Changed();
end

local function Keep(why)
	-- Keep the current record as the latest earlier version, and go on with a copy.
	local file = Copy(Current());
	local old = Current();
	old.time, old.why = Now(), why;
	table.insert(Meta().backups, 1, old);
	Meta().backups[VERSIONS + 1] = nil;
	Use(file);
end

function A.Revert(i)
	-- Swap with an earlier version: nothing is lost, so this can be reversed as well.
	local file = Meta().backups[i];
	if (not file) then
		EkWaitList_Print("There is no such version. See " .. EkWaitList_Slash1 .. " attendance versions.");
		return;
	end
	local old = Current();
	old.time, old.why = Now(), "before going back";
	Meta().backups[i] = old;
	Use(file);
	Say("Back to the version from %s (%s). The one you had is now version %d.", date("%m/%d %H:%M", file.time), file.why, i);
end

local function Size(file)
	-- Nights and players in a file.
	local nights, players, seen = 0, 0, {};
	for _, rec in pairs(file.nights) do
		if (not rec.gone) then
			nights = nights + 1;
			for key, minutes in pairs(rec.m) do
				if (minutes > 0 and not seen[key]) then
					seen[key], players = true, players + 1;
				end
			end
		end
	end
	return nights, players;
end

function A.Clear()
	Keep("before starting over");
	Use({ nights = {}, cuts = {} });
	EkWaitList_Print("Attendance starts over. To get it back: " .. EkWaitList_Slash1 .. " attendance revert 1");
end

-- ------
-- Updates: nights other officers have and we lack. Offered, never applied unasked.
-- ------
local inbox = {};           -- [night] = { [sender] = record }
local inboxNews;            -- when the last update arrived, until the user is told
local lastDigest = -60;
local pending = {};         -- [night] = true: to send, because someone lacks it

local function Pack(night, rec)
	-- Record: night, skip, mod; then for each player: name, minutes, item level, when read, outside the guild.
	local parts = { table.concat({ night, rec.skip and 1 or 0, rec.mod or 0 }, FS) };
	for key, minutes in pairs(rec.m) do
		if (minutes > 0) then
			table.insert(parts, table.concat({
				Names.ToWire(rec.n[key] or key), minutes, rec.il[key] or 0, rec.it[key] or 0, rec.n[key] and 1 or 0,
			}, FS));
		end
	end
	return table.concat(parts, RS);
end

local function Sum(rec)
	-- A checksum of who was present, whoever computes it. Officers rarely count
	-- the same minutes, so only a difference that matters makes a difference.
	local count, total = 0, 0;
	for key in pairs(rec.m) do
		if (IsPresent(rec, key)) then
			local text, hash = string.lower(Names.ToWire(key)), 7;
			for i = 1, #text do
				hash = (hash * 31 + string.byte(text, i)) % 1000000007;
			end
			count, total = count + 1, (total + hash) % 1000000007;
		end
	end
	return table.concat({ count, total }, FS);
end

local function Settled(night)
	-- Tonight's record is not offered or compared while it is still growing.
	return night < A.Night() or not A.IsRaidNight();
end

local function Share(night)
	local rec = EkWaitList_Attendance[night];
	if (rec and not rec.gone) then
		EkWaitList_Sync.SendAttend("N", Pack(night, Record(night)));
	end
end

function A.SendDigest()
	-- A line per night, so that others can tell which nights we lack.
	Prune();
	local parts = {};
	for night, rec in pairs(EkWaitList_Attendance) do
		if (Counts(night) and Settled(night)) then
			table.insert(parts, night .. FS .. (rec.gone and "x" or Sum(rec)));
		end
	end
	if (EkWaitList_Sync.SendAttend("E", table.concat(parts, RS))) then
		lastDigest = GetTime();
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

function A.CheckUpdates()
	-- The user is looking at updates: ask again, as we may have missed some.
	if (EkWaitList_AttendSync ~= "off" and GetTime() - lastDigest >= 60) then
		A.SendDigest();
	end
end

function A.Hello()
	-- After login or turning updates on: say what we have; others offer what differs.
	SendRules();
	A.SendDigest();
end

local function OnDigest(payload)
	local theirs, theyHaveNews = {}, false;
	for line in string.gmatch(payload, "[^" .. RS .. "]+") do
		local night, sum = string.match(line, "^(%d+)" .. FS .. "(.*)$");
		night = tonumber(night);
		if (night and not Expired(night)) then
			theirs[night] = sum;
			local rec = EkWaitList_Attendance[night];
			theyHaveNews = theyHaveNews or (sum ~= "x" and not Frozen(Current(), night) and (not rec or Sum(rec) ~= sum));
		end
	end
	for night, rec in pairs(EkWaitList_Attendance) do
		if (Counts(night) and Settled(night) and not rec.gone and theirs[night] ~= "x" and theirs[night] ~= Sum(rec)) then
			pending[night] = true;
		end
	end
	if (theyHaveNews and GetTime() - lastDigest >= 60) then
		A.SendDigest();
	end
end

local function SendPending()
	-- One night at a time, in random order: with several officers online, each
	-- drops the nights another has just sent.
	if (not next(pending) or EkWaitList_Sync.QueueSize() > 2) then
		return;
	end
	local nights = {};
	for night in pairs(pending) do
		table.insert(nights, night);
	end
	local night = nights[math.random(#nights)];
	pending[night] = nil;
	Share(night);
end

local function New(file, night, theirs, count)
	-- Players who would become present on a night by adding theirs to a file; counted into 'count'.
	if (Frozen(file, night)) then
		return count;
	end
	local mine = file.nights[night];
	for key in pairs(theirs.m) do
		if (IsPresent(theirs, key) and not Final(file, night, key) and not (mine and IsPresent(mine, key))) then
			count[key] = true;
		end
	end
	return count;
end

local function Add(file, night, theirs)
	-- Add someone else's night. Only ever adds: no one's minutes go down, and edits stay.
	if (Frozen(file, night) or theirs.gone) then
		return;
	end
	local isNew = not file.nights[night];
	local rec = RecordIn(file, night);
	if (isNew) then
		rec.skip, rec.mod = theirs.skip, theirs.mod;
	end
	for key, minutes in pairs(theirs.m) do
		if (not Final(file, night, key) and minutes > 0) then
			rec.m[key] = math.max(rec.m[key] or 0, minutes);
			rec.n[key] = rec.n[key] or (theirs.n and theirs.n[key]);
			local level, at = theirs.il and theirs.il[key], theirs.it and theirs.it[key];
			if (level and (not rec.il[key] or at < rec.it[key])) then
				rec.il[key], rec.it[key] = level, at;  -- the first reading of the night
			end
		end
	end
end

function A.Updates()
	-- What is on offer, latest night first: { night, from, count }.
	local list = {};
	for night, senders in pairs(inbox) do
		local count, from, n = {}, {}, 0;
		for sender, theirs in pairs(senders) do
			local before = n;
			New(Current(), night, theirs, count);
			n = 0;
			for _ in pairs(count) do
				n = n + 1;
			end
			if (n > before) then
				table.insert(from, sender);
			end
		end
		if (n == 0) then
			inbox[night] = nil;  -- nothing we lack any more
		else
			table.sort(from);
			table.insert(list, { night = night, from = table.concat(from, ", "), count = n });
		end
	end
	table.sort(list, function(a, b) return a.night > b.night; end);
	return list;
end

function A.AcceptUpdates(chosen)
	-- The chosen nights { [night] = true }, or all.
	local list = A.Updates();
	local names = {};
	for i = 1, #list do
		if (not chosen or chosen[list[i].night]) then
			table.insert(names, NightDate(list[i].night));
		end
	end
	if (#names == 0) then
		EkWaitList_Print("There are no updates.");
		return;
	end
	Keep("before adding " .. (#names == 1 and names[1] or #names .. " nights"));
	for i = 1, #list do
		if (not chosen or chosen[list[i].night]) then
			for _, theirs in pairs(inbox[list[i].night]) do
				Add(Current(), list[i].night, theirs);
			end
			inbox[list[i].night] = nil;
		end
	end
	Changed();
	Say("Added %s. To go back: %s attendance revert 1", table.concat(names, ", "), EkWaitList_Slash1);
end

function A.IgnoreUpdates(chosen)
	for n, senders in pairs(inbox) do
		if (not chosen or chosen[n]) then
			local ignored = Meta().ignored;
			ignored[n] = ignored[n] or {};
			for _, theirs in pairs(senders) do
				ignored[n][Sum(theirs)] = true;
			end
			inbox[n] = nil;
		end
	end
	EkWaitList_Print("Ignored. You are asked again only if they change.");
end

local function OnNight(payload, realm, sender)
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
	local mine = EkWaitList_Attendance[night];
	if (mine and pending[night] and Sum(mine) == Sum(theirs)) then
		pending[night] = nil;  -- someone else just sent what we were going to
	end
	local ignored = Meta().ignored[night];
	if ((ignored and ignored[Sum(theirs)]) or not next(New(Current(), night, theirs, {}))) then
		return;  -- nothing we lack
	end
	inbox[night] = inbox[night] or {};
	inbox[night][sender] = theirs;
	inboxNews = GetTime();
end

local function TellUpdates()
	-- Once the last of a batch has arrived, and not during a fight.
	if (not inboxNews or GetTime() - inboxNews < 8 or InCombatLockdown()) then
		return;
	end
	inboxNews = nil;
	local list = A.Updates();
	if (#list > 0) then
		Say("%s has attendance you don't: %s%s. Nothing changes until you accept it: Updates in the Attendance panel, or %s attendance updates",
			list[1].from, NightDate(list[1].night), #list > 1 and string.format(" and %d more", #list - 1) or "", EkWaitList_Slash1);
	end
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

-- ------
-- Sending the whole record to officers, the guild or a player, who each decide what to do with it
-- ------
local offer;           -- the file we were sent: { from, file, nights, players, last, asked }
local lastPush = -3600;

local function PackFile(file)
	-- players RS-separated; GS; nights RS-separated: night, skip / gone, mod, entries; GS; cuts; GS; 1 if these are only some of the nights.
	-- An entry is player:minutes:item level:when read:flags (1 = edited, 2 = outside the guild).
	local index, players, nights, cuts = {}, {}, {}, {};
	local function Index(key, name)
		if (not index[key]) then
			table.insert(players, Names.ToWire(name or key));
			index[key] = #players;
		end
		return index[key];
	end
	for night, rec in pairs(file.nights) do
		local entries = {};
		for key, minutes in pairs(rec.m) do
			local name = rec.n and rec.n[key];
			table.insert(entries, table.concat({ Index(key, name), minutes, rec.il and rec.il[key] or 0,
				rec.it and rec.it[key] and (rec.it[key] - night * 86400) or 0, (rec.e and rec.e[key] and 1 or 0) + (name and 2 or 0) }, ":"));
		end
		table.insert(nights, table.concat({ night, rec.gone and 2 or rec.skip and 1 or 0, rec.mod or 0, table.concat(entries, ";") }, FS));
	end
	for key, night in pairs(file.cuts) do
		table.insert(cuts, (key == "*" and 0 or Index(key)) .. ":" .. night);
	end
	return table.concat(players, RS) .. GS .. table.concat(nights, RS) .. GS .. table.concat(cuts, ";") .. GS .. (file.some and 1 or 0);
end

local function ParseFile(payload, realm)
	local a, b, c, some = string.match(payload, "^([^" .. GS .. "]*)" .. GS .. "([^" .. GS .. "]*)" .. GS .. "([^" .. GS .. "]*)" .. GS .. "(%d)$");
	if (not a) then
		return nil;
	end
	local file, names = { nights = {}, cuts = {}, some = (some == "1") or nil }, {};
	for name in string.gmatch(a, "[^" .. RS .. "]+") do
		table.insert(names, EkWaitList_NormalizeName(name, realm));
	end
	for line in string.gmatch(b, "[^" .. RS .. "]+") do
		local night, state, mod, entries = string.match(line, "^(%d+)" .. FS .. "(%d)" .. FS .. "(%d+)" .. FS .. "(.*)$");
		night = tonumber(night);
		if (night and not Expired(night)) then
			local rec = RecordIn(file, night);
			rec.skip, rec.gone, rec.mod = (state == "1") or nil, (state == "2") or nil, tonumber(mod);
			for i, minutes, level, at, flags in string.gmatch(entries, "(%d+):(%d+):(%d+):(%-?%d+):(%d)") do
				local name = names[tonumber(i)];
				if (name and name ~= "") then
					local key = EkWaitList_Rotation.Key(name);
					rec.m[key] = math.max(rec.m[key] or 0, math.min(tonumber(minutes), ALL_NIGHT));
					if (tonumber(level) > 0) then
						rec.il[key], rec.it[key] = tonumber(level), tonumber(at) + night * 86400;
					end
					rec.e[key] = (tonumber(flags) % 2 == 1) or nil;
					rec.n[key] = (tonumber(flags) >= 2 and not InGuild(name)) and name or nil;
				end
			end
		end
	end
	for i, night in string.gmatch(c, "(%d+):(%d+)") do
		local name = names[tonumber(i)];
		if (i == "0") then
			file.cuts["*"] = math.min(tonumber(night), A.Night());
		elseif (name and name ~= "") then
			file.cuts[EkWaitList_Rotation.Key(name)] = math.min(tonumber(night), A.Night());
		end
	end
	return file;
end

local function Pick(chosen)
	-- The file to send: everything, or only the chosen nights.
	local file, all = { nights = {}, cuts = {}, some = true }, true;
	for night, rec in pairs(EkWaitList_Attendance) do
		if (chosen and chosen[night] and not rec.gone) then
			file.nights[night] = rec;
		elseif (not rec.gone) then
			all = false;
		end
	end
	return (not chosen or all) and Current() or file;
end

function A.Push(to, isPlayer, chosen)
	-- to: "officers", "guild", or a player's name with isPlayer.
	-- chosen: { [night] = true }, or nil for the whole record.
	local file = Pick(chosen);
	local nights, players = Size(file);
	if (nights == 0) then
		EkWaitList_Print("You have no attendance to send.");
		return;
	elseif (not isPlayer and not (IsInGuild() and EkWaitList_Sync.CheckGuild())) then
		Say("That needs a guild. You can send to one player: %s sync attendance <player>", EkWaitList_Slash1);
		return;
	elseif (not isPlayer and not EkWaitList_Sync.IAmOfficer()) then
		EkWaitList_Print("Only officers can send attendance to the guild or its officers.");
		return;
	end
	local parts, problem = EkWaitList_Sync.SendFile("F", PackFile(file), isPlayer and to or nil, to == "guild" and "GUILD" or "OFFICER");
	if (not parts) then
		EkWaitList_Print(problem);
		return;
	end
	lastPush = GetTime();
	Say("Sending attendance (%d nights, %d players) to %s. It takes about %d seconds. They decide whether to use it.",
		nights, players, isPlayer and to or to == "guild" and "the guild" or "the officers", math.max(1, parts - 8));
end

function A.Answer(how)
	-- how: "add", "replace" or "no"
	if (not offer) then
		EkWaitList_Print("No one has sent you attendance.");
		return;
	end
	local from, file = offer.from, offer.file;
	offer = nil;
	if (StaticPopup_Hide) then
		StaticPopup_Hide("EKWAITLIST_ATTENDANCE");
	end
	if (how == "add") then
		Keep("before adding from " .. from);
		for night, theirs in pairs(file.nights) do
			Add(Current(), night, theirs);
		end
		Changed();
		Say("Added what you lacked from %s. To go back: %s attendance revert 1", from, EkWaitList_Slash1);
	elseif (how == "replace") then
		if (file.some) then
			-- Only the nights that were sent.
			Keep("before replacing nights with " .. from .. "'s");
			for night, theirs in pairs(file.nights) do
				EkWaitList_Attendance[night] = theirs;
			end
			Changed();
			Say("Those nights are now %s's. To go back: %s attendance revert 1", from, EkWaitList_Slash1);
		else
			Keep("before replacing it with " .. from .. "'s");
			Use(file);
			local tonight = Meta().backups[1].nights[A.Night()];
			if (tonight and not Settled(A.Night())) then
				Add(Current(), A.Night(), tonight);  -- the raid we are in is not theirs to replace
			end
			Say("Your attendance is now %s's. To go back: %s attendance revert 1", from, EkWaitList_Slash1);
		end
	else
		Say("Declined the attendance from %s.", from);
	end
	EkWaitList_Sync.SendAttend("B", how, from);
end

local function OfferText()
	local nights, players = Size(Current());
	local count = 0;
	for night, theirs in pairs(offer.file.nights) do
		if (not theirs.gone and next(New(Current(), night, theirs, {}))) then
			count = count + 1;
		end
	end
	if (offer.file.some) then
		local dates = {};
		for night in pairs(offer.file.nights) do
			table.insert(dates, night);
		end
		table.sort(dates);
		for i = 1, #dates do
			dates[i] = NightDate(dates[i]);
		end
		if (#dates > 8) then
			dates = { dates[1] .. " to " .. dates[#dates] };
		end
		return string.format("%s sent you attendance for %d nights: %s (%d players). It adds something on %d of them.\n\n"
			.. "Add missing: only adds what you lack.\nReplace these: theirs takes the place of yours on these nights only.\n\nYou can go back afterwards. The last %d versions are kept.",
			offer.from, offer.nights, table.concat(dates, ", "), offer.players, count, VERSIONS);
	end
	return string.format("%s sent you their attendance: %d nights, %d players, up to %s.\n\nYours has %d nights and %d players. Theirs adds something on %d nights.\n\n"
		.. "Add missing: only adds what you lack.\nReplace mine: theirs takes the place of yours, edits included.\n\nYou can go back afterwards. The last %d versions are kept.",
		offer.from, offer.nights, offer.players, NightDate(offer.last), nights, players, count, VERSIONS);
end

function A.ShowOffer()
	if (not offer) then
		return;
	end
	offer.asked = true;
	if (StaticPopupDialogs) then
		StaticPopupDialogs["EKWAITLIST_ATTENDANCE"].button3 = offer.file.some and "Replace these" or "Replace mine";
	end
	if (StaticPopup_Show and StaticPopup_Show("EKWAITLIST_ATTENDANCE", OfferText())) then
		return;
	end
	EkWaitList_Print(OfferText());
	EkWaitList_Print2(EkWaitList_Slash1 .. " attendance offer <add|replace|decline>");
end

if (StaticPopupDialogs) then
	StaticPopupDialogs["EKWAITLIST_ATTENDANCE"] = {
		text = "%s",
		button1 = "Add missing",
		button2 = "Decline",
		button3 = "Replace mine",
		OnAccept = function() A.Answer("add"); end,
		OnAlt = function() A.Answer("replace"); end,
		OnCancel = function(_, _, reason)
			if (reason == "clicked") then
				A.Answer("no");
			end
		end,
		-- Escape only closes it; the offer stays under Updates in the panel.
		hideOnEscape = true, noCancelOnEscape = true, timeout = 0, whileDead = true, wide = true,
	};
end

local function OnFile(payload, sender, realm)
	if (offer and offer.from ~= sender) then
		Say("%s also sent you attendance. Answer %s's first, then ask them to send it again.", sender, offer.from);
		return;
	end
	local file = ParseFile(payload, realm);
	local nights, players = 0, 0;
	if (file) then
		nights, players = Size(file);
	end
	if (nights == 0) then
		return;
	end
	local last = 0;
	for night, rec in pairs(file.nights) do
		last = rec.gone and last or math.max(last, night);
	end
	offer = { from = sender, file = file, nights = nights, players = players, last = last };
	Say("%s sent you their attendance. Nothing changes until you accept it.", sender);
end

function A.Receive(kind, payload, sender, private)
	-- private: sent to us alone; otherwise it came over the guild or officer channel.
	local realm = Names.RealmOf(sender);
	local officer = EkWaitList_Sync.SenderIsOfficer(sender);
	if (kind == "F") then
		if (private or officer) then
			OnFile(payload, sender, realm);
		end
	elseif (kind == "B") then
		if (private and GetTime() - lastPush < 3600) then
			Say(payload == "no" and "%s declined your attendance." or payload == "replace" and "%s now uses your attendance." or "%s added what they lacked from your attendance.", sender);
		end
	elseif (private or EkWaitList_AttendSync == "off" or not (officer or EkWaitList_AttendSync == "guild")) then
		return;
	elseif (kind == "E") then
		OnDigest(payload);
	elseif (kind == "N") then
		OnNight(payload, realm, sender);
	elseif (kind == "R" and officer) then
		OnRules(payload);
	end
end

function A.Reset()
	-- Another guild's attendance is now in use.
	undo, inbox, pending, offer, inboxNews = {}, {}, {}, nil, nil;
	A.CloseViews();
	Changed();
end

function A.SyncCommand(text)
	-- /ekwl sync attendance [officers|guild|<player>|updates <officers|guild|off>]
	text = string.match(text or "", "^%s*(.-)%s*$");
	local word = string.lower(text);
	local mode = string.match(word, "^updates%s*(%a*)$");
	local chosen;
	local before, dates = string.match(text, "^(.-)%s+(%d+/%d+[%d/%s]*)$");
	if (before) then
		-- Only these nights.
		text, word, chosen = before, string.lower(before), {};
		for day in string.gmatch(dates, "%S+") do
			local night = A.FindNight(day);
			if (not night) then
				return;
			end
			chosen[night] = true;
		end
	end
	if (word == "") then
		EkWaitList_Print("Sync attendance:");
		EkWaitList_Print2(EkWaitList_Slash1 .. " sync attendance <officers|guild|player> [month/day ...] -- Send them your attendance, or only those nights. They decide whether to add it or use it instead of theirs.");
		EkWaitList_Print2(EkWaitList_Slash1 .. " sync attendance updates <officers|guild|off> -- Whose missing nights to look for (now: " .. EkWaitList_AttendSync .. "). They are only added if you accept.");
	elseif (mode) then
		if (mode == "off" or mode == "officers" or mode == "guild") then
			EkWaitList_AttendSync = mode;
			A.Hello();
		end
		Say("Attendance updates: %s", EkWaitList_AttendSync);
	elseif (word == "officers" or word == "guild") then
		A.Push(word, nil, chosen);
	else
		local name, found = Names.Resolve(text);
		if (found) then
			EkWaitList_Print(Names.Ambiguous(name, found));
		elseif (name == Names.UnitName("player")) then
			EkWaitList_Print("That is you.");
		else
			A.Push(name, true, chosen);
		end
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
			rec.m[key] >= ALL_NIGHT and "credited" or (rec.m[key] .. " min" .. (rec.e[key] and " (edited)" or "")),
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

function A.FindNight(text)
	-- The latest night on a date typed as month/day.
	local month, day = string.match(text or "", "^(%d+)/(%d+)$");
	local best;
	if (month) then
		local want = string.format("%02d/%02d", tonumber(month), tonumber(day));
		for night, rec in pairs(EkWaitList_Attendance) do
			if (NightDate(night) == want and not rec.gone) then
				best = math.max(best or 0, night);
			end
		end
	end
	if (not best) then
		Say("There is no raid night on %s. Type the date as month/day. See %s attendance nights.", text ~= "" and text or "that date", EkWaitList_Slash1);
	end
	return best;
end

function A.Nights()
	-- { night, present, skip }, latest first.
	local list = {};
	for night, rec in pairs(EkWaitList_Attendance) do
		if (not rec.gone) then
			local count = 0;
			for key in pairs(rec.m) do
				count = count + (IsPresent(rec, key) and 1 or 0);
			end
			table.insert(list, { night = night, present = count, skip = rec.skip });
		end
	end
	table.sort(list, function(a, b) return a.night > b.night; end);
	return list;
end

function A.ManageCommand(word, arg)
	-- Returns true if it was one of these commands. Those that need more text are names without it.
	local lower = string.lower(arg);
	if (word == "skip" and arg == "") then
		local rec = EkWaitList_Attendance[A.Night()];
		if (rec and not rec.gone) then
			A.ToggleSkip(A.Night());
		else
			EkWaitList_Print("Nothing is recorded for tonight.");
		end
	elseif (word == "undo" and arg == "") then
		A.Undo();
	elseif (word == "export" and (arg == "" or lower == "csv")) then
		A.ShowExport(lower == "csv");
	elseif (word == "clear" and arg == "") then
		A.Clear();
	elseif (word == "nights" and arg == "") then
		EkWaitList_Print("Raid nights:");
		for _, e in ipairs(A.Nights()) do
			EkWaitList_Print2(string.format("%s: %d present%s", NightDate(e.night), e.present, e.skip and " (not counted)" or ""));
		end
	elseif (word == "versions" and arg == "") then
		local nights, players = Size(Current());
		EkWaitList_Print("Attendance versions:");
		EkWaitList_Print2(string.format("now: %d nights, %d players", nights, players));
		for i, file in ipairs(Meta().backups) do
			nights, players = Size(file);
			EkWaitList_Print2(string.format("%d: %s, %s: %d nights, %d players", i, date("%m/%d %H:%M", file.time), file.why, nights, players));
		end
		EkWaitList_Print2(EkWaitList_Slash1 .. " attendance revert <number> -- Go back to one of these.");
	elseif (word == "revert" and string.match(arg, "^%d*$")) then
		A.Revert(tonumber(arg) or 1);
	elseif (word == "updates") then
		if (lower == "add") then
			A.AcceptUpdates();
		elseif (lower == "ignore") then
			A.IgnoreUpdates();
		else
			A.CheckUpdates();
			local list = A.Updates();
			EkWaitList_Print(#list > 0 and "Updates on offer:" or "There are no updates.");
			for _, e in ipairs(list) do
				EkWaitList_Print2(string.format("%s from %s: %d players you don't have as present", NightDate(e.night), e.from, e.count));
			end
			EkWaitList_Print2(EkWaitList_Slash1 .. " attendance updates <add|ignore>");
		end
	elseif (word == "offer") then
		if (lower == "add" or lower == "replace") then
			A.Answer(lower);
		elseif (lower == "decline") then
			A.Answer("no");
		elseif (offer) then
			A.ShowOffer();
		else
			EkWaitList_Print("No one has sent you attendance.");
		end
	elseif (word == "prune" and arg ~= "") then
		local days = tonumber(string.match(arg, "^%d+$"));
		if (days and days >= 1) then
			A.PruneNights(days);
		else
			EkWaitList_Print("Usage: " .. EkWaitList_Slash1 .. " attendance prune <days>. Nights older than that are deleted.");
		end
	elseif (word == "delete" and arg ~= "") then
		local night = A.FindNight(arg);
		if (night) then
			A.DeleteNight(night);
		end
	elseif ((word == "remove" or word == "edit") and arg ~= "") then
		local who, when, value = arg, nil, nil;
		if (word == "edit") then
			who, when, value = string.match(arg, "^(.-)%s+(%d+/%d+)%s+(%w+)$");
			value = value and string.lower(value);
			value = (value == "present" and ALL_NIGHT) or (value == "absent" and 0) or tonumber(value);
			if (not value) then
				EkWaitList_Print("Usage: " .. EkWaitList_Slash1 .. " attendance edit <name> <month/day> <present|absent|minutes>");
				return true;
			end
		end
		local name, found = Names.Resolve(who);
		if (found) then
			EkWaitList_Print(Names.Ambiguous(name, found));
			return true;
		end
		local key, known = EkWaitList_Rotation.Key(name), InGuild(name);
		for _, rec in pairs(EkWaitList_Attendance) do
			known = known or rec.m[key];
		end
		if (not known) then
			Say("%s has no attendance.", name);
		elseif (word == "remove") then
			A.RemovePlayer(key);
		else
			local night = A.FindNight(when);
			if (night) then
				A.SetMinutes(key, night, math.min(math.floor(value), ALL_NIGHT));
				Say("%s on %s: %s", name, NightDate(night), value == 0 and "absent" or value >= ALL_NIGHT and "present" or (value .. " minutes"));
			end
		end
	else
		return false;
	end
	return true;
end

function A.Command(command, rest)
	-- /ekwl attendance [<name>|track <name>|add <name>|rules|set <rule> <value>], and A.ManageCommand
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

	if (word == "set") then
		-- Rules are the same for everyone who syncs, so officers decide.
		if (IsInGuild() and EkWaitList_AttendSync ~= "off" and not EkWaitList_Sync.IAmOfficer()) then
			Say("Only officers can change this while attendance is synced (%s sync attendance updates off).", EkWaitList_Slash1);
		else
			SetRule(arg);
		end
		return true;
	end

	if (A.ManageCommand(word, arg)) then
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
			local night = A.Night();
			if (Frozen(Current(), night)) then
				EkWaitList_Attendance[night] = nil;
			end
			if ((Meta().cuts[key] or 0) >= night) then
				Meta().cuts[key] = night - 1;
			end
			local rec = Record(night);
			rec.n[key], rec.m[key] = name, rec.m[key] or 0;
			Changed();
			Say("Tracking %s.", name);
		end
	elseif (not known) then
		Say("%s is not in the guild. To track them: %s attendance track %s", name, EkWaitList_Slash1, name);
	elseif (change) then
		A.SetMinutes(key, A.Night(), ALL_NIGHT);
		Say("%s is credited for tonight.", name);
	else
		PrintPlayer(name);
	end
	return true;
end

-- ------
-- Export. Add-ons can't write files, so this shows a table to copy into a spreadsheet or a .csv file.
-- ------
local exportFrame;

function A.Export(comma)
	-- One line per player. Tab-separated goes into the cells of a spreadsheet when pasted; comma makes a .csv file.
	local nights, rows, first = {}, {}, {};
	for night, rec in pairs(EkWaitList_Attendance) do
		if (not rec.gone) then
			table.insert(nights, night);
		end
	end
	table.sort(nights);
	for _, night in ipairs(nights) do
		for key in pairs(Record(night).m) do
			if (not first[key]) then
				first[key] = night;
				table.insert(rows, { key = key, name = NameOf(key) });
			end
		end
	end
	table.sort(rows, function(a, b) return a.name < b.name; end);

	local lines = {};
	local function Line(cells)
		for i = 1, #cells do
			-- Names can come from others: no separators, and nothing a spreadsheet takes for a formula.
			cells[i] = string.gsub(string.gsub(tostring(cells[i]), "[\t\r\n\",]", " "), "^[=+%-@ ]+", "");
		end
		table.insert(lines, table.concat(cells, comma and "," or "\t"));
	end
	local heads = { "Name", "In guild", "Attendance %", "Present", "Nights", "First iLvl", "Last iLvl" };
	for _, night in ipairs(nights) do
		table.insert(heads, date("!%Y-%m-%d", night * 86400) .. (EkWaitList_Attendance[night].skip and " (not counted)" or ""));
	end
	for _, night in ipairs(nights) do
		table.insert(heads, date("!%Y-%m-%d", night * 86400) .. " iLvl");
	end
	Line(heads);
	for _, row in ipairs(rows) do
		local key, s = row.key, Stats()[row.key] or {};
		local cells = { row.name, InGuild(row.name) and "yes" or "no", (A.Percent(row.name)) or 0, s.present or 0, s.nights or 0, s.il1 or "", s.il2 or "" };
		for _, night in ipairs(nights) do
			table.insert(cells, night < first[key] and "" or IsPresent(Record(night), key) and "present" or "absent");
		end
		for _, night in ipairs(nights) do
			table.insert(cells, Record(night).il[key] or "");
		end
		Line(cells);
	end
	return table.concat(lines, "\n"), #rows, #nights;
end

function A.ShowExport(comma)
	local text, players, nights = A.Export(comma);
	if (players == 0) then
		EkWaitList_Print("You have no attendance to export.");
		return;
	end
	local f = exportFrame;
	if (not f) then
		f = CreateFrame("Frame", "EkWaitList_ExportFrame", UIParent, "BackdropTemplate");
		exportFrame = f;
		f:SetSize(520, 360);
		f:SetPoint("CENTER", 0, 0);
		f:SetFrameStrata("DIALOG");
		f:SetBackdrop(BACKDROP_DIALOG_32_32);
		f:EnableMouse(true);
		f.Title = f:CreateFontString(nil, "ARTWORK", "GameFontNormal");
		f.Title:SetPoint("TOP", 0, -16);
		f.Help = f:CreateFontString(nil, "ARTWORK", "GameFontHighlightSmall");
		f.Help:SetPoint("TOP", 0, -34);
		f.Help:SetWidth(480);
		local scroll = CreateFrame("ScrollFrame", "EkWaitList_ExportScroll", f, "UIPanelScrollFrameTemplate");
		scroll:SetPoint("TOPLEFT", 20, -66);
		scroll:SetPoint("BOTTOMRIGHT", -40, 46);
		f.Box = CreateFrame("EditBox", nil, scroll);
		f.Box:SetMultiLine(true);
		f.Box:SetMaxLetters(0);
		f.Box:SetAutoFocus(false);
		f.Box:SetFontObject("ChatFontNormal");
		f.Box:SetWidth(455);
		f.Box:SetScript("OnEscapePressed", function() f:Hide(); end);
		f.Box:SetScript("OnTextChanged", function(self, byUser)
			-- Only for copying: put the text back if a key changes it.
			if (byUser) then
				self:SetText(f.text);
				self:HighlightText();
			end
		end);
		scroll:SetScrollChild(f.Box);
		f.Switch = CreateFrame("Button", nil, f, "UIPanelButtonTemplate");
		f.Switch:SetSize(150, 22);
		f.Switch:SetPoint("BOTTOMLEFT", 20, 16);
		f.Switch:SetScript("OnClick", function() A.ShowExport(not f.comma); end);
		f.Close = CreateFrame("Button", nil, f, "UIPanelButtonTemplate");
		f.Close:SetSize(100, 22);
		f.Close:SetPoint("BOTTOMRIGHT", -20, 16);
		f.Close:SetText("Close");
		f.Close:SetScript("OnClick", function() f:Hide(); end);
	end
	f.comma, f.text = comma, text;
	f.Title:SetText(string.format("Export attendance: %d players, %d nights", players, nights));
	f.Help:SetText("Press Ctrl+C to copy, then " .. (comma and "paste into Notepad and save it as attendance.csv."
		or "paste into cell A1 in Excel or Google Sheets."));
	f.Switch:SetText(comma and "Show for Excel" or "Show as CSV");
	f:Show();
	f.Box:SetText(text);
	f.Box:SetFocus();
	f.Box:HighlightText();
end

-- ------
-- "Attendance" panel, below "Next up": a list with up to six buttons, showing one view at a time
-- ------
local ROWS = 11;
local GREEN, RED, GREY = "|cff40ff40", "|cffff6060", "|cff909090";
local panel;
local view, back = { "players" }, {};

function A.Go(name, arg)
	table.insert(back, view);
	view = { name, arg };
	panel.offset = 0;
	A.UpdatePanel();
end

local function Back()
	view = table.remove(back) or { "players" };
	panel.offset = 0;
	A.UpdatePanel();
end

local function Then(fn, ...)
	-- A button or row that does something and refreshes the panel.
	local args = { ... };
	return function()
		fn(args[1], args[2]);
		A.UpdatePanel();
	end;
end

local BACK = { "Back", Back };

local function UndoButton()
	return { "Undo", Then(A.Undo), #undo == 0, undo[#undo] and ("Undo " .. undo[#undo].label) };
end

local function Minutes(rec, key)
	local minutes = rec.m[key] or 0;
	local text = minutes >= ALL_NIGHT and "yes" or minutes == 0 and "no" or tostring(minutes);
	return (IsPresent(rec, key) and GREEN or RED) .. text .. (rec.e[key] and "*" or "") .. "|r";
end

local picked, taken = {}, {};  -- [night] = true: checked for sending, and for accepting

local function CheckRow(chosen, night, b, c, tip)
	return { NightDate(night), b, c, function()
		chosen[night] = not chosen[night] or nil;
		A.UpdatePanel();
	end, tip, check = chosen[night] or false };
end

local function SelectAll(chosen, list)
	-- A button that checks every night, or clears them if all are checked. Also returns how many are checked.
	local count = 0;
	for i = 1, #list do
		count = count + (chosen[list[i].night] and 1 or 0);
	end
	local all = count == #list and count > 0;
	return { all and "Select none" or "Select all", function()
		for i = 1, #list do
			chosen[list[i].night] = not all or nil;
		end
		A.UpdatePanel();
	end, #list == 0 }, count;
end

-- A row with check = true or false has a checkbox.
-- Each view returns { title, heads, rows = { { a, b, c, click, tip } }, empty, status, buttons = { { text, click, disabled, tip } } }.
local VIEWS = {};

function VIEWS.players()
	local rows, list = {}, A.List();
	for i = 1, #list do
		local e = list[i];
		table.insert(rows, { (e.outside and "* " or "") .. e.name, e.percent .. "%", e.level or "",
			function() A.Go("player", string.lower(e.name)); end,
			e.name .. (e.outside and " (not in guild)" or "") .. "\n" .. A.Summary(e.name) .. "\nClick to see and edit their nights." });
	end
	local empty = "Nothing recorded yet. It fills in while you raid.";
	if (not IsInGuild() and Rule("members") == "guild") then
		empty = "You are not in a guild. To track whoever raids with you, type\n" .. EkWaitList_Slash1 .. " attendance set members everyone";
	end
	local updates = #A.Updates() + (offer and 1 or 0);
	return { "Attendance", { "Name", "Att.%", "iLvl" }, rows, empty, A.IsRaidNight() and "Recording" or "Not recording", {
		{ "Nights", function() A.Go("nights"); end },
		{ "Versions", function() A.Go("versions"); end, false, "Go back to an earlier version" },
		{ "Sync", function() A.Go("pick"); end, false, "Send your attendance to officers, the guild or a player" },
		{ updates > 0 and (GREEN .. "Updates (" .. updates .. ")|r") or "Updates", function() A.CheckUpdates(); A.Go("updates"); end, false, "Attendance others have and you don't" },
		{ "Export", function() A.ShowExport(); end, #rows == 0, "Copy your attendance to Excel or a CSV file" },
	} };
end

function VIEWS.player(key)
	local rows = {};
	for _, e in ipairs(A.Nights()) do
		local rec = Record(e.night);
		table.insert(rows, { NightDate(e.night) .. (e.skip and GREY .. " not counted|r" or ""), Minutes(rec, key), rec.il[key] or "",
			Then(A.TogglePresent, key, e.night), "Click to mark " .. (IsPresent(rec, key) and "absent" or "present") });
	end
	return { NameOf(key), { "Night", "Min.", "iLvl" }, rows, "No raid nights.", "Click a night to change it", {
		BACK, { "Remove", function() A.RemovePlayer(key); Back(); end, false, "Remove this player from all nights" }, UndoButton(),
	} };
end

function VIEWS.nights()
	local rows = {};
	for _, e in ipairs(A.Nights()) do
		table.insert(rows, { NightDate(e.night) .. (e.skip and GREY .. " not counted|r" or ""), e.present, "",
			function() A.Go("night", e.night); end, "Click to see and edit this night" });
	end
	return { "Raid nights", { "Night", "Here", "" }, rows, "No raid nights.", "Click a night to open it", { BACK, UndoButton() } };
end

function VIEWS.night(night)
	local rec, rows = Record(night), {};
	for key in pairs(rec.m) do
		table.insert(rows, { NameOf(key), Minutes(rec, key), rec.il[key] or "", Then(A.TogglePresent, key, night),
			"Click to mark " .. (IsPresent(rec, key) and "absent" or "present") });
	end
	table.sort(rows, function(a, b) return a[1] < b[1]; end);
	return { NightDate(night) .. (rec.skip and " (not counted)" or ""), { "Name", "Min.", "iLvl" }, rows, "No one is recorded.", "Click a player to change it", {
		BACK, UndoButton(),
		{ rec.skip and "Count it" or "Don't count", Then(A.ToggleSkip, night), false, "Whether this night counts for attendance" },
		{ "Delete night", function() A.DeleteNight(night); Back(); end },
	} };
end

function VIEWS.versions()
	local nights, players = Size(Current());
	local rows = { { "Now", nights, players, nil, "The version in use" } };
	for i, file in ipairs(Meta().backups) do
		nights, players = Size(file);
		table.insert(rows, { date("%m/%d %H:%M", file.time), nights, players, Then(A.Revert, i),
			"From " .. file.why .. ".\nClick to go back to it. The version you have now is kept in its place." });
	end
	return { "Versions", { "Version", "Nights", "Players" }, rows, "", #rows > 1 and "Click a version to use it" or "Kept each time you accept", { BACK } };
end

function VIEWS.pick()
	local rows, list = {}, A.Nights();
	for i = 1, #list do
		rows[i] = CheckRow(picked, list[i].night, list[i].present, list[i].skip and GREY .. "skipped|r" or "", "Click to choose this night");
	end
	local all, count = SelectAll(picked, list);
	return { "Choose raids to send", { "Night", "Here", "" }, rows, "No raid nights.", count .. " of " .. #list .. " chosen", {
		BACK, all, { "Next", function() A.Go("send"); end, count == 0, "Choose who to send them to" },
	} };
end

function VIEWS.send()
	local rows = {};
	local nights = Size(Pick(picked));
	local function To(text, to, isPlayer)
		table.insert(rows, { text, "", "", function()
			A.Push(to, isPlayer, picked);
			picked, view, back = {}, { "players" }, {};
			A.UpdatePanel();
		end, "Click to send " .. nights .. " nights to " .. text .. ".\nThey can add it, use it instead of theirs, or decline." });
	end
	if (EkWaitList_Sync.IAmOfficer()) then
		To("Officers", "officers");
		To("Whole guild", "guild");
	end
	local target = UnitIsPlayer("target") and not UnitIsUnit("target", "player") and Names.UnitName("target");
	if (target) then
		To(target, target, true);
	end
	table.insert(rows, { GREY .. "Target a player|r", "", "", nil, "Or type " .. EkWaitList_Slash1 .. " sync attendance <player>" });
	return { "Send " .. nights .. " nights to", { "Click one", "", "" }, rows, "", "They choose what to do", { BACK } };
end

function VIEWS.updates()
	local rows = {};
	if (offer) then
		table.insert(rows, { "All of " .. offer.from .. "'s", offer.nights, "nights", A.ShowOffer, "Click to choose what to do with it" });
	end
	local list = A.Updates();
	for _, e in ipairs(list) do
		local row = CheckRow(taken, e.night, "+" .. e.count, "",
			string.format("%s has %d players present on %s who are not in yours.\nNothing changes until you click Add. Nothing you have is lowered or removed.", e.from, e.count, NightDate(e.night)));
		row[1] = row[1] .. " " .. e.from;
		table.insert(rows, row);
	end
	local all, count = SelectAll(taken, list);
	local function With(fn)
		return function()
			fn(taken);
			taken = {};
			A.UpdatePanel();
		end;
	end
	return { "Updates from others", { "Night", "Players", "" }, rows, "Nothing. Your record has everything other officers have.", count .. " of " .. #list .. " chosen", {
		BACK, all, { "Add", With(A.AcceptUpdates), count == 0, "Add the chosen nights to your record" }, { "Ignore", With(A.IgnoreUpdates), count == 0, "Don't offer the chosen nights again" },
	} };
end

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
	panel:SetSize(230, 318);
	panel:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, 0);
	panel:SetBackdrop(BACKDROP_DIALOG_32_32);
	panel:EnableMouse(true);
	panel:EnableMouseWheel(true);
	panel.offset = 0;

	local function Text(parent, font, justify, left, width, top)
		local fs = parent:CreateFontString(nil, "ARTWORK", font);
		fs:SetPoint("TOPLEFT", left, top);
		fs:SetSize(width, 14);
		fs:SetJustifyH(justify);
		return fs;
	end
	local function Tooltip(frame)
		frame:SetScript("OnEnter", function(self)
			if (self.tip) then
				GameTooltip:SetOwner(self, "ANCHOR_RIGHT");
				GameTooltip:SetText(self.tip, 1, 1, 1);
				GameTooltip:Show();
			end
		end);
		frame:SetScript("OnLeave", function() GameTooltip:Hide(); end);
		frame:SetScript("OnClick", function(self)
			if (self.click) then
				GameTooltip:Hide();
				self.click();
			end
		end);
	end
	panel.Title = panel:CreateFontString(nil, "ARTWORK", "GameFontNormal");
	panel.Title:SetPoint("TOP", 0, -16);
	panel.Heads = {
		Text(panel, "GameFontNormalSmall", "LEFT", 18, 106, -34),
		Text(panel, "GameFontNormalSmall", "RIGHT", 122, 42, -34),
		Text(panel, "GameFontNormalSmall", "RIGHT", 164, 48, -34),
	};
	panel.Rows = {};
	for i = 1, ROWS do
		local row = CreateFrame("Button", nil, panel);
		row:SetSize(194, 15);
		row:SetPoint("TOPLEFT", 18, -50 - (i - 1) * 15);
		row.Cells = {
			Text(row, "GameFontHighlightSmall", "LEFT", 0, 114, 0),
			Text(row, "GameFontHighlightSmall", "RIGHT", 114, 32, 0),
			Text(row, "GameFontHighlightSmall", "RIGHT", 146, 48, 0),
		};
		row.Box = row:CreateTexture(nil, "ARTWORK");
		row.Box:SetTexture("Interface\\Buttons\\UI-CheckBox-Up");
		row.Check = row:CreateTexture(nil, "OVERLAY");
		row.Check:SetTexture("Interface\\Buttons\\UI-CheckBox-Check");
		for _, texture in ipairs({ row.Box, row.Check }) do
			texture:SetSize(18, 18);
			texture:SetPoint("LEFT", -2, 0);
		end
		Tooltip(row);
		panel.Rows[i] = row;
	end
	panel.Buttons = {};
	for i = 1, 6 do
		local button = CreateFrame("Button", nil, panel, "UIPanelButtonTemplate");
		button:SetSize(96, 20);
		button:SetPoint("TOPLEFT", 18 + ((i - 1) % 2) * 98, -218 - math.floor((i - 1) / 2) * 22);
		Tooltip(button);
		panel.Buttons[i] = button;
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

function A.CloseViews()
	view, back, picked, taken = { "players" }, {}, {}, {};
end

function A.TogglePanel()
	EkWaitList_AttendPanel = (EkWaitList_AttendPanel == 1) and 0 or 1;
	if (panel) then
		panel:SetShown(EkWaitList_AttendPanel == 1);
		A.UpdatePanel();
	end
end

function A.OpenSync()
	-- "Sync attendance" on the "Next up" panel.
	if (EkWaitList_AttendPanel ~= 1) then
		A.TogglePanel();
	end
	if (view[1] ~= "pick" and view[1] ~= "send") then
		A.Go("pick");
	end
end

function A.UpdatePanel()
	if (not panel or not panel:IsVisible()) then
		return;
	end
	EkWaitList_GetGuildInfo(1);
	if (view[1] == "night" and not (EkWaitList_Attendance[view[2]] and not EkWaitList_Attendance[view[2]].gone)) then
		view, back = { "players" }, {};  -- the night is gone, for example after changing versions
	end
	local v = VIEWS[view[1]](view[2]);
	local rows, buttons = v[3], v[6];
	panel.Title:SetText(v[1]);
	for i = 1, 3 do
		panel.Heads[i]:SetText(v[2][i]);
	end
	panel.offset = math.max(0, math.min(panel.offset, #rows - ROWS));
	for i = 1, ROWS do
		local row, e = panel.Rows[i], rows[i + panel.offset] or {};
		for c = 1, 3 do
			row.Cells[c]:SetText(e[c] or "");
		end
		row.click, row.tip = e[4], e[5];
		row.Box:SetShown(e.check ~= nil);
		row.Check:SetShown(e.check == true);
		row.Cells[1]:SetPoint("TOPLEFT", e.check ~= nil and 18 or 0, 0);
		row.Cells[1]:SetWidth(e.check ~= nil and 96 or 114);
	end
	for i = 1, 6 do
		local button, b = panel.Buttons[i], buttons[i];
		button:SetShown(b ~= nil);
		if (b) then
			button:SetText(b[1]);
			button:SetEnabled(not b[3]);
			button.click, button.tip = b[2], b[4];
		end
	end
	panel.Empty:SetText(#rows == 0 and v[4] or "");
	panel.Status:SetText(v[5] .. (#rows > ROWS and string.format(", %d-%d of %d", panel.offset + 1, panel.offset + ROWS, #rows) or ""));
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
	TellUpdates();
	if (offer and not offer.asked and not InCombatLockdown()) then
		A.ShowOffer();
	end
	A.ReadItemLevels();
	if (self.minute >= 60) then
		self.minute = math.min(self.minute - 60, 59);
		A.Sample();
		if (dirty and not IsInRaid()) then
			dirty = false;
			Share(A.Night());  -- the raid is over: offer the night to others
		end
	end
end);
