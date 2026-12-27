--[[
--
--  EkWaitList shared officer list (2026).
--
--  Officers running EkWaitList keep one wait list, and its bench history,
--  in step through addon messages on the guild channel (prefix "EKWL2";
--  12.1.7 used "EKWL1" and sent names without a realm, so the two don't mix)
--
--  * Who may send: a guild member whose rank can speak in officer chat
--    (checked on every received message against the guild roster). Others
--    can receive and view the shared list but never change it.
--  * Conflicts: every wait list entry carries a modified time and author.
--    Removed entries leave a tombstone for 14 days. When two officers change
--    the list at the same time, each entry keeps the newest change, so both
--    edits survive unless they touched the same player. Bench records merge
--    the same way.
--  * Names are sent complete (see Names.lua).
--  * One list per guild: saved data is account-wide, so the list, bench and
--    shared state are put away when you log in to a character in another
--    guild, and brought back when you return. A list is never sent to a
--    guild it does not belong to.
--  * Midnight limits: nothing is sent while chat messaging is locked down
--    (C_ChatInfo.InChatMessagingLockdown, e.g. during instance encounters);
--    changes are sent after the lockdown ends.
--
--  Commands:
--    /ekwl sync        show sync status
--    /ekwl sync on|off turn sharing on or off
--    /ekwl sync now    send the full list to the other officers
--    /ekwl sync attendance ...   see Attendance.lua, which uses this file to send
--
--  Messages to one player: addon whispers only reach your own and connected
--  realms, so other players are reached over the raid or guild channel, with
--  their name in front; every other client ignores those.
--
--]]

EkWaitList_SyncEnabled = 1;  -- Saved: 1 == share the list with officers.
EkWaitList_SyncData = nil;   -- Saved: { entries = {[key] = entry}, lastFrom = name, lastTime = t }

EkWaitList_Sync = {};
local Y = EkWaitList_Sync;

EkWaitList_GuildOwner = nil; -- Saved: { club, name } of the guild the current list belongs to.
EkWaitList_GuildStash = {};  -- Saved: { owner, list, bench, sync, attend, rules, meta } for each other guild.

local Names = EkWaitList_Names;
local IsSecret = EkWaitList_Compat.IsSecret;

local PREFIX = "EKWL2";
local FS, RS, GS = "\031", "\030", "\029";  -- field, record and group separators
local CHUNK = 230;
local TOMBSTONE_DAYS = 14;

local applying = false;      -- true while a received list is being written into the wait list
local pendingSend = nil;     -- time at which to broadcast local changes
local lastSent = 0;
local status = "Sharing: starting";
local inbound = {};          -- [sender .. id] = { total, parts = {}, count }

local function Now()
	return EkWaitList_Rotation and EkWaitList_Rotation.Now() or time();
end

local function Me()
	return Names.UnitName("player");
end

local function Clean(text)
	text = tostring(text or "");
	return (string.gsub(text, "[%z\029\030\031]", ""));
end

-- ------
-- Which guild the list belongs to
-- ------
local guildReady = false;
local guildWait = nil;       -- when we started waiting for the guild's club ID
local queue, budget = {}, 8;

local function CurrentGuild()
	-- Returns { club, name }, or nil while the client does not know yet.
	local name, _, _, realm = GetGuildInfo("player");
	if (not name or name == "") then
		return nil;
	end
	local club = C_Club and C_Club.GetGuildClubId and C_Club.GetGuildClubId();
	if (not club) then
		-- Give the ID time to load; it tells apart guilds with the same name.
		guildWait = guildWait or GetTime();
		if (GetTime() - guildWait < 20) then
			return nil;
		end
	end
	local id = name .. "|" .. (Names.CleanRealm(realm) or Names.OwnRealm() or UnitFactionGroup("player") or "");
	return { club = club and tostring(club) or nil, name = string.lower(id) };
end

local function SameGuild(a, b)
	if (a.club and b.club) then
		return a.club == b.club;
	end
	return a.name == b.name;
end

function Y.CheckGuild()
	-- true once the current list is the one of the guild we are in.
	if (not IsInGuild()) then
		guildReady = false;
		return false;
	end
	if (guildReady) then
		return true;
	end
	local guild = EkWaitList_VarsLoaded and CurrentGuild();
	if (not guild) then
		return false;
	end
	guildReady, guildWait = true, nil;
	local owner = EkWaitList_GuildOwner;
	if (owner and not SameGuild(owner, guild)) then
		EkWaitList_Rotation.Pause();
		table.insert(EkWaitList_GuildStash, {
			owner = owner, list = EkWaitList_WaitList, bench = EkWaitList_Bench, sync = EkWaitList_SyncData,
			attend = EkWaitList_Attendance, rules = EkWaitList_AttendRules, meta = EkWaitList_AttendMeta,
		});
		local new = {};
		for i, s in ipairs(EkWaitList_GuildStash) do
			if (SameGuild(s.owner, guild)) then
				new = table.remove(EkWaitList_GuildStash, i);
				break;
			end
		end
		EkWaitList_WaitList, EkWaitList_Bench, EkWaitList_SyncData = new.list or {}, new.bench or {}, new.sync;
		EkWaitList_Attendance, EkWaitList_AttendRules = new.attend or {}, new.rules or {};
		EkWaitList_AttendMeta = new.meta or {};
		EkWaitList_Attend.Reset();
		wipe(inbound);
		wipe(queue);
		pendingSend = nil;
		EkWaitList_WaitFrame_Selected = {};
		EkWaitList_WaitFrame_Refresh_List(1);
		EkWaitList_Print("Showing the wait list of " .. GetGuildInfo("player") .. ". The other guild's list is kept.");
	end
	EkWaitList_GuildOwner = guild;
	return true;
end

-- ------
-- Permission
-- ------
function Y.IAmOfficer()
	if (not IsInGuild()) then
		return false;
	end
	if (C_GuildInfo and C_GuildInfo.IsGuildOfficer and C_GuildInfo.IsGuildOfficer()) then
		return true;
	end
	return EkCanOfficerChat() and true or false;
end

function Y.SenderIsOfficer(sender)
	local pos = EkWaitList_IsNameInGuild(sender);
	if (not pos or pos <= 0) then
		return false;
	end
	local grec = EkWaitList_GuildInfo[pos];
	local rankIndex = grec and grec["rankIndex"];
	if (rankIndex == nil) then
		return false;
	end
	return EkCanOfficerChat(rankIndex) and true or false;
end

-- ------
-- Entries: the shared form of the wait list
-- ------
local function Data()
	if (type(EkWaitList_SyncData) ~= "table") then
		EkWaitList_SyncData = {};
	end
	EkWaitList_SyncData.entries = EkWaitList_SyncData.entries or {};
	return EkWaitList_SyncData;
end

local function EntryFromRec(rec)
	return {
		name = rec.name or "", class = rec.class or "", alt = rec.altname or "",
		comment = rec.comment or "", added = rec.local_time or 0,
	};
end

local function SameContent(a, b)
	return a.name == b.name and a.class == b.class and a.alt == b.alt and a.comment == b.comment;
end

function Y.CaptureLocal()
	-- Compare the wait list with the last shared state and stamp what changed.
	-- Returns true if anything changed.
	if (applying) then
		return false;
	end
	local entries = Data().entries;
	local now, me = Now(), Names.ToWire(Me());
	local changed = false;
	local seen = {};
	for i = 1, #EkWaitList_WaitList do
		local rec = EkWaitList_WaitList[i];
		local key = string.lower(rec.name or "");
		if (key ~= "") then
			seen[key] = true;
			local e = entries[key];
			local fresh = EntryFromRec(rec);
			if (not e or e.del or not SameContent(e, fresh)) then
				fresh.mod, fresh.by = now, me;
				if (e and not e.del and e.added and e.added > 0) then
					fresh.added = e.added;
				end
				entries[key] = fresh;
				changed = true;
			end
		end
	end
	for key, e in pairs(entries) do
		if (not seen[key] and not e.del) then
			e.del, e.mod, e.by = true, now, me;
			changed = true;
		end
		if (e.del and (now - (e.mod or 0)) > TOMBSTONE_DAYS * 86400) then
			entries[key] = nil;
		end
	end
	return changed;
end

local function Newer(a, b)
	-- Is entry a newer than entry b?
	if (not b) then
		return true;
	end
	if ((a.mod or 0) ~= (b.mod or 0)) then
		return (a.mod or 0) > (b.mod or 0);
	end
	return (a.by or "") > (b.by or "");
end

function Y.ApplyToWaitList()
	-- Write the shared entries into the wait list, keeping existing records
	-- (and their local fields) for players who are still listed.
	local entries = Data().entries;
	local byKey = {};
	for i = 1, #EkWaitList_WaitList do
		local rec = EkWaitList_WaitList[i];
		byKey[string.lower(rec.name or "")] = rec;
	end
	-- Remember which players are selected, not which rows.
	EkWaitList_WaitFrame_SelToTemp();
	local selected = EkWaitList_WaitFrame_SelectedTemp;
	EkWaitList_WaitFrame_Selected = {};
	local newList = {};
	for key, e in pairs(entries) do
		if (not e.del) then
			local rec = byKey[key];
			if (not rec) then
				rec = EkWaitList_WaitFrame_NewPlayer(0, e.name, e.class, e.alt, e.comment, 0, nil);
				if (e.added and e.added > 0) then
					rec.local_time = e.added;
				end
				rec["percent"] = EkWaitList_WaitFrame_LookupPercent(e.name);
			else
				rec["class"], rec["altname"], rec["comment"] = e.class, e.alt, e.comment;
			end
			table.insert(newList, rec);
		end
	end
	table.sort(newList, function(a, b) return (a.local_time or 0) < (b.local_time or 0); end);
	applying = true;
	wipe(EkWaitList_WaitList);
	for i = 1, #newList do
		newList[i]["pos"] = i;
		EkWaitList_WaitList[i] = newList[i];
	end
	EkWaitList_WaitFrame_Sort(EkWaitList_WaitFrame_Order);
	EkWaitList_WaitFrame_SelectedTemp = selected;
	EkWaitList_WaitFrame_TempToSel();
	applying = false;
	-- Close the edit window if the player being edited is gone.
	EkWaitList_WaitFrame_Refresh_List(#EkWaitList_WaitFrame_Selected < #selected and 1 or nil);
	if (EkWaitList_Rotation) then
		EkWaitList_Rotation.Reconcile();
		EkWaitList_Rotation.UpdatePanel();
	end
end

-- ------
-- Serialization
-- ------
local function Serialize()
	local parts = {};
	for key, e in pairs(Data().entries) do
		table.insert(parts, table.concat({
			Clean(Names.ToWire(e.name)), Clean(e.class), Clean(Names.ToWire(e.alt)), Clean(e.comment),
			tostring(e.added or 0), tostring(e.mod or 0), Clean(e.by), e.del and "1" or "0",
		}, FS));
	end
	local bench = {};
	for key, b in pairs(EkWaitList_Bench) do
		table.insert(bench, table.concat({
			Clean(Names.ToWire(key)), Clean(Names.ToWire(b.name)), tostring(math.floor(b.owed or 0)), tostring(b.since or 0),
			tostring(b.played or 0), tostring(math.floor(b.total or 0)), Clean(b.role or ""), tostring(b.mod or 0),
		}, FS));
	end
	return table.concat(parts, RS) .. GS .. table.concat(bench, RS);
end

local function Split(text, sep)
	local out = {};
	if (text == nil or text == "") then
		return out;
	end
	local start = 1;
	while true do
		local i = string.find(text, sep, start, true);
		if (not i) then
			table.insert(out, string.sub(text, start));
			break;
		end
		table.insert(out, string.sub(text, start, i - 1));
		start = i + 1;
	end
	return out;
end

local function Merge(payload, sender)
	local groups = Split(payload, GS);
	local realm = Names.RealmOf(sender);
	local entries = Data().entries;
	local changed = false;
	for _, line in ipairs(Split(groups[1], RS)) do
		local f = Split(line, FS);
		if (#f >= 8 and f[1] ~= "") then
			local e = {
				name = EkWaitList_NormalizeName(f[1], realm), class = f[2], alt = EkWaitList_NormalizeName(f[3], realm), comment = f[4],
				added = tonumber(f[5]) or 0, mod = tonumber(f[6]) or 0, by = f[7], del = (f[8] == "1") or nil,
			};
			local key = string.lower(e.name);
			if (Newer(e, entries[key])) then
				entries[key] = e;
				changed = true;
			end
		end
	end
	for _, line in ipairs(Split(groups[2], RS)) do
		local f = Split(line, FS);
		if (#f >= 8 and f[1] ~= "") then
			local mod = tonumber(f[8]) or 0;
			local key = string.lower(EkWaitList_NormalizeName(f[1], realm));
			local cur = EkWaitList_Bench[key];
			local since = tonumber(f[4]) or 0;
			local owed = (tonumber(f[3]) or 0) + (since > 0 and math.max(0, Now() - since) or 0);
			-- Same change on both sides: whoever was online longer has counted more.
			if (not cur or mod > (cur.mod or 0)
				or (mod == (cur.mod or 0) and owed > EkWaitList_Rotation.Owed(cur) + 1)) then
				EkWaitList_Bench[key] = {
					name = EkWaitList_NormalizeName(f[2], realm), owed = tonumber(f[3]) or 0, since = (since > 0) and since or nil,
					played = tonumber(f[5]) or 0, total = tonumber(f[6]) or 0,
					role = (f[7] ~= "") and f[7] or nil, mod = mod,
				};
			end
		end
	end
	Data().lastFrom, Data().lastTime = sender, Now();
	return changed;
end

-- ------
-- Sending (throttled: a burst of 8, then 1 message a second)
-- ------
local function CanSend(channel, attend)
	if (EkWaitList_Compat.ChatLocked()) then
		return false;
	end
	-- A list sent to one player does not depend on guild sharing.
	if (channel == "GUILD" or channel == "OFFICER") then
		if (attend) then
			return (attend == "file" or EkWaitList_AttendSync ~= "off") and Y.CheckGuild();
		end
		return EkWaitList_SyncEnabled == 1 and Y.CheckGuild();
	end
	return true;
end

local function InMyGroup(name)
	local raid = IsInRaid();
	for i = 1, (raid and GetNumGroupMembers() or GetNumSubgroupMembers()) do
		if (Names.UnitName((raid and "raid" or "party") .. i) == name) then
			return true;
		end
	end
	return false;
end

local function Queue(msg, target, channel, attend)
	-- target: a player, or nil for everyone on the channel (default GUILD).
	local private;
	if (target) then
		channel = "WHISPER";
		if (string.find(target, "-", 1, true)) then
			-- Another realm.
			if (InMyGroup(target)) then
				channel = "RAID";  -- the game uses the party channel in a party
			elseif (EkWaitList_IsNameInGuild(target) > 0) then
				channel = "GUILD";
			end
		end
		if (channel ~= "WHISPER") then
			msg = "@" .. FS .. Names.ToWire(target) .. FS .. msg;
			target, private = nil, true;
		end
	end
	table.insert(queue, { msg = msg, channel = channel or "GUILD", target = target, attend = attend, private = private });
end

function Y.QueueSize()
	return #queue;
end

local function SendChunks(kind, payload, target, channel, attend)
	local id = tostring(Now()) .. tostring(math.random(100, 999));
	-- Cut into chunks without splitting a UTF-8 character.
	local size = CHUNK - (target and #Names.ToWire(target) + 3 or 0);
	local chunks, pos = {}, 1;
	while (pos <= #payload) do
		local stop = math.min(#payload, pos + size - 1);
		while (stop < #payload and stop > pos) do
			local nextByte = string.byte(payload, stop + 1);
			if (nextByte < 128 or nextByte >= 192) then
				break;
			end
			stop = stop - 1;
		end
		table.insert(chunks, string.sub(payload, pos, stop));
		pos = stop + 1;
	end
	if (#chunks == 0) then
		chunks[1] = "";
	end
	local total = #chunks;
	for i = 1, total do
		Queue(kind .. FS .. id .. FS .. i .. FS .. total .. FS .. chunks[i], target, channel, attend);
	end
end

function Y.Broadcast()
	if (not Y.IAmOfficer()) then
		return;
	end
	-- Settle the bench clocks first, so that a removal and "played" / "still owed" travel together.
	EkWaitList_Rotation.Reconcile();
	SendChunks("S", Serialize());
	lastSent = Now();
	status = "Sharing: sent list at " .. date("%H:%M");
end

function Y.SendAttend(kind, payload, target)
	-- Send attendance data to one player, or to the guild as set by the user.
	-- Returns true if it was queued.
	if (target) then
		SendChunks(kind, payload, target, nil, true);
		return true;
	end
	local mode = EkWaitList_AttendSync;
	if (mode == "off" or not Y.CheckGuild() or (mode == "officers" and not Y.IAmOfficer())) then
		return false;
	end
	SendChunks(kind, payload, nil, mode == "guild" and "GUILD" or "OFFICER", true);
	return true;
end

function Y.SendFile(kind, payload, target, channel)
	-- Send a whole attendance record. Everything else goes ahead of it.
	-- Returns the number of messages, or nil and why it can't be sent.
	for i = 1, #queue do
		if (queue[i].attend == "file") then
			return nil, "Still sending the last one. Try again in a minute.";
		end
	end
	if (#payload > 400 * CHUNK) then
		return nil, "Your attendance is too large to send. Prune old nights first.";
	end
	local before = #queue;
	SendChunks(kind, payload, target, not target and channel or nil, "file");
	return #queue - before;
end

function Y.RequestSend()
	-- Share a change that is not in the wait list itself, such as a role.
	if (Y.IAmOfficer()) then
		pendingSend = GetTime() + 3;
	end
end

-- ------
-- Sending the list to one player, who is asked whether to use it
-- ------
local function ClassField(from, to, value)
	for i = 1, #EkWaitList_ClassList do
		if (EkWaitList_ClassList[i][from] == value) then
			return EkWaitList_ClassList[i][to];
		end
	end
	return EkWaitList_ClassList[1][to];  -- Unknown
end

function Y.SendList(target)
	local parts = {};
	for i = 1, #EkWaitList_WaitList do
		local rec = EkWaitList_WaitList[i];
		parts[i] = table.concat({
			Clean(Names.ToWire(rec.name)), ClassField("name", "type", rec.class), Clean(Names.ToWire(rec.altname)),
			Clean(rec.comment), tostring(rec.local_time or 0), tostring(rec.pos or i),
		}, FS);
	end
	SendChunks("L", table.concat(parts, RS), target);
end

local function ReceiveList(payload, sender)
	if (EkWaitList_SentList_WaitList) then
		return;  -- Already asking about another list.
	end
	local realm = Names.RealmOf(sender);
	local list = {};
	for _, line in ipairs(Split(payload, RS)) do
		local f = Split(line, FS);
		local name = EkWaitList_NormalizeName(f[1], realm);
		if (#f >= 6 and name ~= "") then
			local pos = EkWaitList_IsNameInGuild(name);
			local rec = EkWaitList_WaitFrame_NewPlayer(tonumber(f[6]) or #list + 1, name, ClassField("type", "name", f[2]),
				EkWaitList_NormalizeName(f[3], realm), f[4], EkWaitList_WaitFrame_LookupPercent(name),
				pos > 0 and EkWaitList_GuildInfo[pos]["rankIndex"] or nil);
			rec.local_time = tonumber(f[5]) or rec.local_time;
			table.insert(list, rec);
		end
	end
	Queue("A", sender);
	if (#list > 0) then
		EkWaitList_SentList_WaitList, EkWaitList_SentList_From = list, sender;
		EkWaitList_ShowPrompts[EkWaitList_PROMPT_WAITLIST_SENT] = 1;
	end
end

local function Receive(text, channel, sender)
	sender = EkWaitList_NormalizeName(sender);
	if (sender == Me()) then
		return;
	end
	local f = Split(text, FS);
	if (f[1] == "@") then
		-- For one player only. Treated like a whisper from here on.
		if (not f[3] or EkWaitList_NormalizeName(f[2]) ~= Me()) then
			return;
		end
		table.remove(f, 1);
		table.remove(f, 1);
		channel = "WHISPER";
	elseif (channel ~= "WHISPER" and channel ~= "GUILD" and channel ~= "OFFICER") then
		return;
	end
	local kind = f[1];
	local list = (kind == "H" or kind == "S");
	if (list and (channel ~= "GUILD" or EkWaitList_SyncEnabled ~= 1)) then
		return;
	end
	if (kind == "H") then
		-- Another officer came online: send them our list if we have one.
		if (Y.IAmOfficer() and next(Data().entries) and (Now() - lastSent) > 30) then
			pendingSend = GetTime() + 2 + math.random() * 4;
		end
		return;
	end
	if (kind == "A" and channel == "WHISPER") then
		EkWaitList_Print(string.format(EkWaitList_TEXT_Msg_Send_WaitList_Received, sender));
		return;
	end
	-- S: shared list, L: list for one player, E / N / R / F / B: attendance digest, night,
	-- rules, whole record, answer to one. (12.1.8 used D and T, and applied them unasked.)
	local attend = (kind == "E" or kind == "N" or kind == "R" or kind == "F" or kind == "B");
	if (#f < 5 or not (list or attend or (kind == "L" and channel == "WHISPER"))) then
		return;
	end
	if (list and not Y.SenderIsOfficer(sender)) then
		return;  -- Only officers may change the shared list.
	end
	local id, seq, total = f[2], tonumber(f[3]), tonumber(f[4]);
	local chunk = table.concat(f, FS, 5);
	if (not seq or not total or total > 500 or seq < 1 or seq > total) then
		return;
	end
	local k = kind .. sender .. id;
	local buf = inbound[k];
	if (not buf) then
		buf = { total = total, parts = {}, count = 0, last = 0 };
		inbound[k] = buf;
	end
	buf.last = GetTime();
	if (not buf.parts[seq]) then
		buf.parts[seq] = chunk;
		buf.count = buf.count + 1;
	end
	if (buf.count >= buf.total) then
		inbound[k] = nil;
		if (kind == "L") then
			ReceiveList(table.concat(buf.parts), sender);
			return;
		elseif (attend) then
			EkWaitList_Attend.Receive(kind, table.concat(buf.parts), sender, channel == "WHISPER");
			return;
		end
		Y.CaptureLocal();  -- stamp our own unsent edits first so they can win
		if (Merge(table.concat(buf.parts), sender)) then
			Y.ApplyToWaitList();
		end
		status = "Sharing: updated from " .. sender .. " at " .. date("%H:%M");
		EkWaitList_Print("Wait list updated from " .. sender .. ".");
	end
end

function Y.StatusText()
	if (EkWaitList_SyncEnabled ~= 1) then
		return "Sharing: off";
	end
	if (not IsInGuild()) then
		return "Sharing: not in a guild";
	end
	if (not Y.IAmOfficer()) then
		return "Sharing: view only (not an officer)";
	end
	return status;
end

function Y.Command(command, rest)
	if (command ~= "sync") then
		return false;
	end
	local arg, more = string.match(rest or "", "^%s*(%S*)(.*)$");
	arg = string.lower(arg);
	if (arg == "attendance" or arg == "att") then
		EkWaitList_Attend.SyncCommand(more);
		return true;
	end
	if (arg == "on") then
		EkWaitList_SyncEnabled = 1;
		if (IsInGuild()) then
			Queue("H");
		end
	elseif (arg == "off") then
		EkWaitList_SyncEnabled = 0;
		for i = #queue, 1, -1 do
			if (queue[i].channel == "GUILD" and not queue[i].attend and not queue[i].private) then
				table.remove(queue, i);
			end
		end
	elseif (arg == "now") then
		if (Y.CheckGuild()) then
			Y.CaptureLocal();
			Y.Broadcast();
		end
	end
	EkWaitList_Print(Y.StatusText());
	return true;
end

-- ------
-- Events and timer
-- ------
local frame = CreateFrame("Frame");
frame:RegisterEvent("PLAYER_LOGIN");
frame:RegisterEvent("CHAT_MSG_ADDON");
EkWaitList_Compat.RegisterEventIfValid(frame, "PLAYER_GUILD_UPDATE");
frame.elapsed, frame.scan = 0, 0;
frame:SetScript("OnEvent", function(self, event, ...)
	if (event == "PLAYER_LOGIN") then
		Names.Login();
		if (C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix) then
			C_ChatInfo.RegisterAddonMessagePrefix(PREFIX);
		end
		self.hello = GetTime() + 10;
	elseif (event == "CHAT_MSG_ADDON") then
		local prefix, text, channel, sender = ...;
		if (IsSecret(prefix) or IsSecret(text) or IsSecret(channel) or IsSecret(sender)) then
			return;
		end
		if (prefix == PREFIX and EkWaitList_VarsLoaded
			and ((channel ~= "GUILD" and channel ~= "OFFICER") or Y.CheckGuild())
			and type(text) == "string" and type(sender) == "string") then
			Receive(text, channel, sender);
		end
	else
		guildReady = false;  -- PLAYER_GUILD_UPDATE: joined, left or changed guild
	end
end);
frame:SetScript("OnUpdate", function(self, elapsed)
	self.elapsed = self.elapsed + elapsed;
	if (self.elapsed < 0.25) then
		return;
	end
	local step = self.elapsed;
	self.elapsed = 0;
	local t = GetTime();
	Y.CheckGuild();  -- show the right guild's list as soon as the guild is known

	budget = math.min(8, budget + step);

	if (self.hello and t >= self.hello and not EkWaitList_Compat.ChatLocked() and Y.CheckGuild()) then
		self.hello = nil;
		if (EkWaitList_SyncEnabled == 1) then
			Queue("H");
		end
		EkWaitList_Attend.Hello();
		if (status == "Sharing: starting") then
			status = "Sharing: on";
		end
	end

	-- Look for local edits every 3 seconds; send them 3 seconds later.
	self.scan = self.scan + step;
	if (self.scan >= 3) then
		self.scan = 0;
		if (Y.CheckGuild() and Y.CaptureLocal() and Y.IAmOfficer()) then
			pendingSend = t + 3;
		end
		for k, buf in pairs(inbound) do
			if (t - buf.last > (string.sub(k, 1, 1) == "F" and 1200 or 60)) then  -- a boss fight can interrupt a long one
				inbound[k] = nil;  -- incomplete transfer
			end
		end
	end

	if (pendingSend and t >= pendingSend and CanSend("GUILD")) then
		pendingSend = nil;
		Y.Broadcast();
	end

	while (budget >= 1) do
		-- The first message that may go out now; one that can't must not hold up the rest.
		local m, pos;
		for i = 1, #queue do
			if (CanSend(queue[i].channel, queue[i].private and "file" or queue[i].attend)) then
				if (queue[i].attend ~= "file") then
					pos = i;
					break;
				end
				pos = pos or i;  -- a whole record waits for everything else
			end
		end
		if (pos) then
			m = table.remove(queue, pos);
		end
		if (not m) then
			break;
		end
		local result = C_ChatInfo.SendAddonMessage(PREFIX, m.msg, m.channel, m.target);
		if (result == 3 or result == 8 or result == 11) then  -- AddonMessageThrottle / ChannelThrottle / AddOnMessageLockdown: retry later
			table.insert(queue, 1, m);
			budget = 0;
			break;
		end
		budget = budget - 1;
	end
end);
