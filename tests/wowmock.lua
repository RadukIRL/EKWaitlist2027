-- Minimal WoW client emulator for the tests: enough of the API to load every
-- add-on file and drive it with events. Each client is its own environment.
-- NewClient{ forever=, realm=, player=, roster=, guild=, club=, saved= }
local M = {};
local ROOT = os.getenv("EKWL_ROOT") or ".";
M.clock = 1800000000;
M.net = {};      -- addon messages in flight

local function read(path)
	local f = assert(io.open(ROOT .. "/" .. path)); local s = f:read("*a"); f:close(); return s;
end

local function Widget(env, name)
	local w = { scripts = {}, shown = false, text = "", events = {} };
	local methods = {
		SetScript = function(s, k, f) s.scripts[k] = f; end,
		RegisterEvent = function(s, e) s.events[e] = true; end,
		SetText = function(s, t) s.text = t or ""; end,
		GetText = function(s) return s.text; end,
		Show = function(s) s.shown = true; end, Hide = function(s) s.shown = false; end,
		IsShown = function(s) return s.shown; end, IsVisible = function(s) return s.shown; end,
		GetName = function() return name; end,
		GetFrameLevel = function() return 1; end,
		GetCenter = function() return 1, 1; end, GetValue = function() return 0; end,
		CreateFontString = function() return Widget(env); end, CreateTexture = function() return Widget(env); end,
	};
	return setmetatable(w, { __index = function(t, k)
		if (methods[k]) then return methods[k]; end
		if (type(k) == "string" and k:match("^%u")) then return function() end; end
	end });
end

function M.NewClient(o)
	local env = {}; local c = { env = env, o = o, prints = {}, sent = {}, invites = {}, frames = {}, who = {}, group = {} };
	for k, v in pairs(_G) do env[k] = v; end
	env._G = env;
	local names = {};
	for n in read("EkWaitList.xml"):gmatch('name="(EkWaitList_[%w_]+)"') do names[n] = true; end
	setmetatable(env, { __index = function(t, k)
		if (names[k] or (type(k) == "string" and (k:match("^EkWaitList_WaitFrame_ColumnHeader%d$") or k:match("^EkWaitList_WaitFrame_Button%d+")
			or k:match("ScrollBar$")))) then
			local w = Widget(env, k); rawset(t, k, w); return w;
		end
	end });
	env.strlower, env.strupper, env.strsub, env.strlen, env.strfind = string.lower, string.upper, string.sub, string.len, string.find;
	env.strlenutf8 = function(s) return select(2, s:gsub("[^\128-\191]", "")); end
	env.tinsert, env.tremove, env.sort, env.floor, env.ceil = table.insert, table.remove, table.sort, math.floor, math.ceil;
	env.wipe = function(t) for k in pairs(t) do t[k] = nil; end return t; end
	env.date = os.date; env.time = function(t) return t and os.time(t) or M.clock; end
	env.GetServerTime = function() return M.clock; end; env.GetTime = function() return M.clock; end
	env.CreateFrame = function(_, n) local w = Widget(env, n); if (n) then env[n] = w; end table.insert(c.frames, w); return w; end
	env.DEFAULT_CHAT_FRAME = { AddMessage = function(_, m) table.insert(c.prints, m); end };
	env.SlashCmdList, env.UISpecialFrames, env.SOUNDKIT = {}, {}, {};
	env.UIParent, env.Minimap, env.GameTooltip = Widget(env), Widget(env), Widget(env);
	env.WOW_PROJECT_MAINLINE, env.WOW_PROJECT_CAMELOT, env.WOW_PROJECT_ID = 1, 18, o.forever and 18 or 1;
	env.UNKNOWNOBJECT = "Unknown";
	for _, n in ipairs({ "PlaySound", "ShowUIPanel", "HideUIPanel", "FauxScrollFrame_Update", "UIDropDownMenu_Initialize",
		"UIDropDownMenu_SetWidth", "UIDropDownMenu_SetText", "UIDropDownMenu_SetSelectedID", "PanelTemplates_SetNumTabs",
		"PanelTemplates_SetTab", "PanelTemplates_UpdateTabs" }) do env[n] = function() end; end
	env.FauxScrollFrame_GetOffset = function() return 0; end
	env.GetGameTime = function() return 1, 1; end
	env.issecretvalue = function(v) return v == M.SECRET; end
	-- identity: "Name", second = realm (retail, nil if own) or surname (Forever)
	local function split(full)
		if (o.forever) then return full:match("^(%S+)%s+(.+)$"); end
		local n, r = full:match("^([^-]+)-(.+)$");
		if (r == o.realm) then r = nil; end
		return n or full, r;
	end
	env.UnitName = function(u)
		if (u == "player") then return split(o.player); end
		local m = c.group[tonumber(u:match("%d+$"))]; if (m) then
			if (m == M.SECRET) then return m; end
			return split(m); end
	end
	env.UnitExists = function(u) return env.UnitName(u) ~= nil; end
	env.UnitInRaid = function(n) for _, m in ipairs(c.group) do local a, r = split(m); if (n == a and (not r or o.forever) or n == m) then return 1; end end end
	env.UnitGroupRolesAssigned = function() return "NONE"; end
	env.GetNormalizedRealmName = function() return o.realm or ""; end
	env.GetRealmName = env.GetNormalizedRealmName;
	env.IsInGroup = function(cat) return cat == nil and #c.group > 0; end
	env.GetChannelName = function(n) return n == "bench" and 5 or 0; end
	env.IsInRaid = function() return #c.group > 0; end
	env.GetNumGroupMembers = function() return #c.group; end; env.GetNumSubgroupMembers = function() return 0; end
	env.IsInGuild = function() return o.roster ~= nil; end
	env.UnitFactionGroup = function() return "Horde"; end
	env.GetGuildInfo = function() return o.guild or "Eternal Keggers", "Officer", o.rank or 1; end
	env.GetNumGuildMembers = function() return #o.roster; end
	env.GetGuildRosterInfo = function(i) local r = o.roster[i]; return r[1], "Rank", r[2], 80, r[4] or "Mage", "", r[3] or "", "", true, ""; end
	env.GuildControlGetNumRanks = function() return 5; end
	env.C_GuildInfo = { GuildRoster = function() end, SetGuildRosterShowOffline = function() end,
		GetGuildRosterShowOffline = function() return true; end,
		GuildControlGetRankFlags = function(r) return { true, true, r <= 2, r <= 2 }; end };
	env.C_Club = { GetGuildClubId = function() return o.club or "100"; end };
	env.C_FriendList = { SendWho = function(t) table.insert(c.who, t); end };
	env.C_PartyInfo = { InviteUnit = function(n) table.insert(c.invites, n); end };
	env.C_CVar = { GetCVar = function() return "0"; end, SetCVar = function() end };
	env.C_ChatInfo = { InChatMessagingLockdown = function() return c.lockdown; end, RegisterAddonMessagePrefix = function() end,
		SendChatMessage = function(m, t, _, target) assert(not c.lockdown, "chat during lockdown"); assert(#m <= 255); table.insert(c.sent, { m, t, target }); end,
		SendAddonMessage = function(p, m, ch, to)
			assert(not c.lockdown, "sent during lockdown"); assert(#m <= 255, "addon message too long");
			table.insert(M.net, { from = c, p, m, ch, to }); return 0; end };
	for k, v in pairs(o.saved or {}) do c.savedIn = o.saved; end
	for f in read("EkWaitList.xml"):gmatch('<Script file="([^"]+)"') do
		local fn = assert(loadstring(read(f), "@" .. f)); setfenv(fn, env); fn();
	end
	c.main = { RegisterEvent = function() end };
	env.EkWaitList_OnLoad(c.main);
	env.EkWaitList_Frame_OnLoad(env.EkWaitList_Frame_);
	for k, v in pairs(o.saved or {}) do env[k] = v; end
	env.EkWaitList_Whispers_wlCommands = 1;  -- off by default
	env.EkWaitList_OpenOnLogin, env.EkWaitList_FirstRun = 0, 0;
	env.EkWaitList_MinimapButton_Create = function() end
	function c:fire(e, ...)
		for _, w in ipairs(self.frames) do if (w.events[e]) then w.scripts.OnEvent(w, e, ...); end end
		env.EkWaitList_OnEvent(self.main, e, ...);
	end
	function c:tick() for _, w in ipairs(self.frames) do if (w.scripts.OnUpdate) then w.scripts.OnUpdate(w, 1); end end env.EkWaitList_OnUpdate(self.main, 1); end
	function c:slash(m) env.SlashCmdList.ekwaitlist(m); end
	function c:names() local t = {}; for _, r in ipairs(env.EkWaitList_WaitList) do t[#t + 1] = r.name; end table.sort(t); return table.concat(t, "|"); end
	function c:save()
		self:fire("PLAYER_LOGOUT"); local s = {};
		for n in read("EKWaitlist2027.toc"):gmatch("## SavedVariables: ([%w_]+)") do s[n] = env[n]; end
		return s;
	end
	c:fire("PLAYER_LOGIN"); if (o.roster) then c:fire("GUILD_ROSTER_UPDATE"); end
	return c;
end

-- Run all clients for n seconds. Addon messages reach the clients of the same club.
function M.run(n, ...)
	local cs = { ... };
	for _ = 1, n do
		M.clock = M.clock + 1;
		for _, c in ipairs(cs) do c:tick(); end
		local net = M.net; M.net = {};
		for _, m in ipairs(net) do for _, c in ipairs(cs) do
			if (m[3] == "WHISPER") then
				if (c.o.player == m[4] or c.o.player == m[4] .. "-" .. (m.from.o.realm or "")) then c:fire("CHAT_MSG_ADDON", m[1], m[2], "WHISPER", m.from.o.player); end
			elseif ((c.o.club or "100") == (m.from.o.club or "100")) then
				c:fire("CHAT_MSG_ADDON", m[1], m[2], "GUILD", M.senderName and M.senderName(m.from) or m.from.o.player);
			end
		end end
	end
end
M.SECRET = setmetatable({}, { __tostring = function() error("secret value used"); end });
return M;
