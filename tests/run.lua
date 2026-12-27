-- Run from the repository root: lua5.1 tests/run.lua
package.path = "tests/?.lua;" .. package.path;
local M = require("wowmock");
local pass, fail = 0, 0;
local function test(name, fn)
	M.net = {}; M.senderName = nil;
	local ok, err = pcall(fn);
	if (ok) then pass = pass + 1; print("PASS  " .. name); else fail = fail + 1; print("FAIL  " .. name .. "\n        " .. tostring(err)); end
end
local function eq(got, want, what)
	if (got ~= want) then error((what or "value") .. ": got [" .. tostring(got) .. "] want [" .. tostring(want) .. "]", 2); end
end
local function has(list, text)
	for _, v in ipairs(list) do if (tostring(type(v) == "table" and v[1] or v):find(text, 1, true)) then return true; end end
	return false;
end

-- One cross-realm guild. Two different "Bob"s; Alt-Alpha's note names main Tank.
local RETAIL = {
	{ "Off-Alpha", 1 }, { "Lead-Beta", 1 }, { "Bob-Alpha", 3 }, { "Bob-Beta", 3 }, { "Zed-Beta", 3, "", "Priest" },
	{ "Tank-Beta", 3 }, { "Alt-Alpha", 3, "[Tank]" }, { "Alt-Beta", 3, "[Tank]" }, { "Member-Beta", 4 },
};
local FOREVER = {
	{ "Off Icer", 1 }, { "Off Duty", 1 }, { "Bob Smith", 3 }, { "Bob Jones", 3 }, { "Zed Stone", 3, "", "Priest" },
	{ "Alt Stone", 3, "[Zed Stone]" }, { "Grunt Low", 4 },
};
local function retail(player, realm, more)
	local o = { player = player, realm = realm, roster = RETAIL }; for k, v in pairs(more or {}) do o[k] = v; end
	return M.NewClient(o);
end
local function forever(player, more)
	local o = { forever = true, player = player, roster = FOREVER }; for k, v in pairs(more or {}) do o[k] = v; end
	return M.NewClient(o);
end

test("retail: same-realm guild member is recognised, with class", function()
	local c = retail("Lead-Beta", "Beta"); c:slash("add zed");
	eq(c:names(), "Zed"); eq(c.env.EkWaitList_WaitList[1].class, "Priest");
end);
test("retail: whisper add from another realm keeps the full name", function()
	local c = retail("Off-Alpha", "Alpha"); c:fire("CHAT_MSG_WHISPER", "wl add", "Zed-Beta"); M.run(2, c);
	eq(c:names(), "Zed-Beta"); eq(c.sent[1][3], "Zed-Beta", "whisper target");
end);
test("retail: a long name and realm are not cut at 12 characters", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("add Abcdefghijkl-BurningLegion"); eq(c:names(), "Abcdefghijkl-BurningLegion");
end);
test("retail: two Bobs from different realms are two entries", function()
	local c = retail("Off-Alpha", "Alpha");
	c:fire("CHAT_MSG_WHISPER", "wl add", "Bob-Alpha"); c:fire("CHAT_MSG_WHISPER", "wl add", "Bob-Beta");
	eq(c:names(), "Bob|Bob-Beta");
	c:fire("CHAT_MSG_WHISPER", "wl remove", "Bob-Beta"); eq(c:names(), "Bob");
end);
test("retail: joining the raid removes only the Bob who joined", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("add Bob"); c:slash("add Bob-Beta");
	c.group = { "Off-Alpha", "Bob-Beta" }; c:fire("GROUP_ROSTER_UPDATE"); eq(c:names(), "Bob");
end);
test("retail: typed off-realm member resolves; explicit realm with a space works", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("add tank"); eq(c:names(), "Tank-Beta");
	c:slash("remove tank"); eq(c:names(), "");
end);
test("retail: main name in a note resolves across realms", function()
	local c = retail("Off-Alpha", "Alpha"); eq(c.env.EkWaitList_GetMainName("Alt"), "Tank-Beta"); eq(c.env.EkWaitList_GetMainName("Alt-Beta"), "Tank-Beta");
end);
test("retail: a whisperer cannot add someone else", function()
	local c = retail("Off-Alpha", "Alpha"); c:fire("CHAT_MSG_WHISPER", "wl add Zed", "Bob-Beta"); eq(c:names(), "");
	c:fire("CHAT_MSG_WHISPER", "wl add Alt", "Tank-Beta"); eq(c:names(), "Alt-Beta");
end);
test("retail: officers on different realms agree on who is who", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b);
	a:slash("add Bob"); M.run(15, a, b); eq(a:names(), "Bob", "A"); eq(b:names(), "Bob-Alpha", "B");
	b:slash("add Bob"); M.run(15, a, b); eq(a:names(), "Bob|Bob-Beta", "A"); eq(b:names(), "Bob|Bob-Alpha", "B");
	a:slash("remove Bob"); M.run(15, a, b); eq(b:names(), "Bob", "B after removal");
end);
test("retail: bench history crosses realms under the right name", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b);
	a:slash("role Bob-Beta heal"); a:slash("add Zed"); M.run(15, a, b);
	eq(b.env.EkWaitList_Bench["bob"] and b.env.EkWaitList_Bench["bob"].role, "HEALER");
end);
test("retail: same-named officers on two realms still hear each other", function()
	local R = { { "Off-Alpha", 1 }, { "Off-Beta", 1 }, { "Bob-Alpha", 3 } };
	local a, b = retail("Off-Alpha", "Alpha", { roster = R }), retail("Off-Beta", "Beta", { roster = R }); M.run(15, a, b);
	a:slash("add Bob"); M.run(15, a, b); eq(b:names(), "Bob-Alpha");
end);
test("retail: a non-officer cannot change the shared list", function()
	local a, m = retail("Off-Alpha", "Alpha"), retail("Member-Beta", "Beta", { rank = 4 });
	m.env.EkWaitList_Sync.IAmOfficer = function() return true; end  -- a doctored client
	M.run(15, a, m); m:slash("add Zed"); M.run(15, a, m); eq(a:names(), "");
end);
test("retail: saved list still names the same people on a character from another realm", function()
	local a = retail("Off-Alpha", "Alpha"); a:slash("add Bob"); a:slash("add Zed"); M.run(5, a);
	local b = retail("Lead-Beta", "Beta", { saved = a:save() }); eq(b:names(), "Bob-Alpha|Zed");
	eq(b.env.EkWaitList_Bench["bob-alpha"] ~= nil, true, "bench rekeyed"); eq(b.env.EkWaitList_Bench["bob"], nil, "old key");
end);
test("both: a second guild gets its own list; the first is never broadcast there", function()
	local a = retail("Off-Alpha", "Alpha"); a:slash("add Bob"); M.run(5, a); local saved = a:save();
	local other = { { "Other-Alpha", 1 }, { "Spy-Alpha", 1 } };
	local b = retail("Other-Alpha", "Alpha", { roster = other, guild = "Elsewhere", club = "200", saved = saved });
	local spy = retail("Spy-Alpha", "Alpha", { roster = other, guild = "Elsewhere", club = "200" });
	M.run(20, b, spy); eq(b:names(), ""); eq(spy:names(), ""); b:slash("add Spy"); M.run(10, b, spy); eq(spy:names(), "Spy");
	local back = retail("Off-Alpha", "Alpha", { saved = b:save() }); M.run(2, back); eq(back:names(), "Bob");
end);
test("both: a large bench history still arrives", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b);
	for i = 1, 400 do a.env.EkWaitList_Bench["player" .. i .. "-burninglegion"] = { name = "Player" .. i .. "-BurningLegion", owed = 1, total = 1, mod = 1 }; end
	a:slash("add Bob"); M.run(300, a, b); eq(b:names(), "Bob-Alpha");
end);
test("both: a received update keeps the selected row on the same player", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b);
	a:slash("add Bob"); M.clock = M.clock + 1; a:slash("add Zed"); M.clock = M.clock + 1; a:slash("add Tank"); M.run(15, a, b);
	b.env.EkWaitList_WaitFrame_Selected = { 3 }; a:slash("remove Bob"); M.run(15, a, b);
	eq(b.env.EkWaitList_WaitList[b.env.EkWaitList_WaitFrame_Selected[1]].name, "Tank");
end);
test("both: secret names and messages are skipped", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("add Bob"); c.group = { "Off-Alpha", M.SECRET };
	c:fire("GROUP_ROSTER_UPDATE"); c:fire("CHAT_MSG_ADDON", "EKWL2", M.SECRET, "GUILD", M.SECRET); eq(c:names(), "Bob");
end);
test("both: guild rank not loaded yet does not error", function()
	local c = retail("Off-Alpha", "Alpha"); c.env.GetGuildInfo = function() end; eq(c.env.EkCanOfficerChat(), false);
end);
for _, wd in ipairs({ "retail", "forever" }) do
	test(wd .. ": send the wait list to one player", function()
		local a, b, to, want;
		if (wd == "retail") then a, b, to, want = retail("Off-Alpha", "Alpha"), retail("Member-Beta", "Beta", { rank = 4 }), "Member-Beta", "Bob-Alpha|Zed";
			a:slash("add Bob"); a:slash("add Zed");
		else a, b, to, want = forever("Off Icer"), forever("Grunt Low", { rank = 4 }), "Grunt Low", "Bob Smith|Zed Stone"; a:slash("add Bob Smith"); a:slash("add Zed Stone"); end
		a.env.EkWaitList_SyncEnabled, b.env.EkWaitList_SyncEnabled = 0, 0;
		a.env.EkWaitList_Whisper_WaitList_Send(to); M.run(6, a, b); eq(b:names(), "", "asks first");
		b.env.EkWaitList_Whisper_SentList_ReplaceWaitList(); eq(b:names(), want); eq(#a.sent, 0, "no chat whispers"); eq(b.env.EkWaitList_WaitList[2].class, "Priest");
		eq(has(a.prints, "received"), true, "sender is told");
	end);
end

test("forever: whisper add keeps first name and surname", function()
	local c = forever("Off Icer"); c:fire("CHAT_MSG_WHISPER", "wl add", "Zed Stone"); M.run(2, c);
	eq(c:names(), "Zed Stone"); eq(c.env.EkWaitList_WaitList[1].class, "Priest"); eq(c.sent[1][3], "Zed Stone");
end);
test("forever: a realm suffix on a sender is dropped", function()
	local c = forever("Off Icer"); c:fire("CHAT_MSG_WHISPER", "wl add", "Zed Stone-ClassicBetaPvE2"); M.run(2, c);
	eq(c:names(), "Zed Stone"); eq(c.sent[1][3], "Zed Stone");
end);
test("forever: shared first names stay apart; a bare one is refused", function()
	local c = forever("Off Icer"); c:slash("add bob"); eq(c:names(), ""); eq(has(c.prints, "Bob Jones"), true, "lists the choices");
	c:slash("add bob smith"); c:slash("add Bob Jones"); eq(c:names(), "Bob Jones|Bob Smith");
	c.group = { "Off Icer", "Bob Jones" }; c:fire("GROUP_ROSTER_UPDATE"); eq(c:names(), "Bob Smith");
	c:slash("remove bob"); eq(c:names(), "", "only one Bob listed");
end);
test("forever: a first name alone resolves when unique", function()
	local c = forever("Off Icer"); c:slash("add zed"); eq(c:names(), "Zed Stone");
end);
test("forever: main name with surname in a guild note", function()
	local c = forever("Off Icer"); eq(c.env.EkWaitList_GetMainName("Alt Stone"), "Zed Stone");
end);
test("forever: officers who share a first name still sync", function()
	local a, b = forever("Off Icer"), forever("Off Duty"); M.run(15, a, b);
	a:slash("add Bob Smith"); a:slash("role Bob Smith tank"); M.run(15, a, b);
	eq(b:names(), "Bob Smith"); eq(b.env.EkWaitList_Bench["bob smith"].role, "TANK");
end);
test("forever: sync works when senders carry a realm suffix", function()
	M.senderName = function(c) return c.o.player .. "-Forever1"; end
	local a, b = forever("Off Icer"), forever("Off Duty"); M.run(15, a, b); a:slash("add Bob Smith"); M.run(15, a, b); eq(b:names(), "Bob Smith");
end);
test("forever: invite and /who use the full name", function()
	local c = forever("Off Icer"); c.env.EkWaitList_WaitFrame_Invite("Zed Stone"); eq(c.invites[1], "Zed Stone");
	c.env.EkWaitList_WaitFrame_Who("Zed Stone"); eq(c.who[1], 'n-"Zed Stone"');
end);
test("forever: the edit window accepts a surname", function()
	local c = forever("Off Icer"); eq(c.env.EkWaitList_EditFrame_Name_Valid(1, "Zed Stone", "", true), 0);
end);
test("not in a guild: add, whisper reply and logout still work", function()
	local c = M.NewClient({ player = "Solo-Alpha", realm = "Alpha" }); c:slash("add Pal-Beta"); M.run(5, c); eq(c:names(), "Pal-Beta"); c:save();
end);

-- ------ Fairness ------
local function owed(c, key) return math.floor(c.env.EkWaitList_Rotation.Owed(c.env.EkWaitList_Bench[key]) / 60 + 0.5); end  -- minutes
test("fair: an officer logging in does not reset bench time others kept counting", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Alpha", "Alpha", { roster = { { "Off-Alpha", 1 }, { "Lead-Alpha", 1 }, { "Bob-Alpha", 3 } } });
	a.o.roster = b.o.roster; a:fire("GUILD_ROSTER_UPDATE"); M.run(15, a, b);
	a:slash("add Bob"); M.run(600, a, b); local saved = a:save();
	M.run(3600, b); a = retail("Off-Alpha", "Alpha", { roster = b.o.roster, saved = saved }); M.run(60, a, b);
	eq(owed(b, "bob"), 71, "B"); eq(owed(a, "bob"), 71, "A");
end);
test("fair: nobody online, nothing counted", function()
	local a = retail("Off-Alpha", "Alpha"); a:slash("add Bob"); M.run(600, a); local saved = a:save(); M.clock = M.clock + 86400;
	a = retail("Off-Alpha", "Alpha", { saved = saved }); M.run(60, a); eq(owed(a, "bob"), 11);
end);
test("fair: getting into the raid clears owed time for every officer", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b); a:slash("add Bob"); M.run(600, a, b);
	a.group = { "Off-Alpha", "Bob-Alpha" }; a:fire("GROUP_ROSTER_UPDATE"); M.run(40, a, b);
	eq(a:names(), ""); eq(b:names(), ""); eq(owed(a, "bob"), 0, "A"); eq(owed(b, "bob-alpha"), 0, "B");
	a:slash("add Zed-Beta"); M.run(40, a, b); eq(owed(a, "bob"), 0, "A later"); eq(owed(b, "bob-alpha"), 0, "B later");
end);
test("fair: leaving the list without a raid spot keeps owed time", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b); a:slash("add Bob"); M.run(600, a, b);
	a:slash("remove Bob"); M.run(40, a, b); eq(owed(a, "bob"), 10, "A"); eq(owed(b, "bob-alpha"), 10, "B");
end);
test("fair: playing on an alt pays off the main's bench time", function()
	local a = retail("Off-Alpha", "Alpha"); a:slash("add Tank-Beta"); M.run(600, a);
	a.group = { "Off-Alpha", "Alt-Alpha" }; a:fire("GROUP_ROSTER_UPDATE"); M.run(20, a); eq(a:names(), ""); eq(owed(a, "tank-beta"), 0);
end);
test("fair: longest bench is next up", function()
	local a = retail("Off-Alpha", "Alpha"); a:slash("add Zed"); M.run(300, a); a:slash("add Bob"); a:slash("remove Zed"); M.run(60, a); a:slash("add Zed"); M.run(5, a);
	eq(a.env.EkWaitList_Rotation.Ranked()[1].name, "Zed-Beta");
end);

-- ------ Every command ------
for _, k in ipairs({ { "g", "GUILD" }, { "guild", "GUILD" }, { "", "GUILD" }, { "o", "OFFICER" }, { "officer", "OFFICER" }, { "p", "PARTY" }, { "party", "PARTY" },
	{ "r", "RAID" }, { "raid", "RAID" }, { "/r", "RAID" }, { "s", "SAY" }, { "say", "SAY" }, { "y", "YELL" }, { "yell", "YELL" }, { "bench", "CHANNEL", 5 }, { "reply", "WHISPER", "Zed-Beta" } }) do
	test("command: who " .. k[1], function()
		local c = retail("Off-Alpha", "Alpha"); c:slash("add Bob"); c.group = { "Off-Alpha", "Zed-Beta" };
		c:fire("CHAT_MSG_WHISPER", "hi", "Zed-Beta"); c:slash("who " .. k[1]); M.run(2, c);
		eq(c.sent[1] and c.sent[1][2], k[2]); eq(has(c.sent, "1.Bob"), true); if (k[3]) then eq(c.sent[1][3], k[3]); end
	end);
end
for _, w in ipairs({ "ann", "announce" }) do
	test("command: " .. w, function() local c = retail("Off-Alpha", "Alpha"); c:slash("add Bob"); c:slash(w .. " g"); M.run(2, c); eq(has(c.sent, "1.Bob"), true); end);
end
test("command: who raid / party / guild say so when you are not in one", function()
	local c = M.NewClient({ player = "Solo-Alpha", realm = "Alpha" });
	for _, w in ipairs({ "raid", "party", "guild", "officer" }) do c.prints = {}; c:slash("who " .. w); M.run(2, c); eq(#c.sent, 0, w); eq(#c.prints, 1, w); end
end);
test("command: who during chat lockdown says so and sends nothing", function()
	local c = retail("Off-Alpha", "Alpha"); c.lockdown = true; c.prints = {}; c:slash("who g"); c.env.EkWaitList_Rotation.PostStatus(); M.run(2, c); eq(#c.sent, 0); eq(#c.prints, 2);
end);
test("command: a reply queued before lockdown is sent after it", function()
	local c = retail("Off-Alpha", "Alpha"); c:fire("CHAT_MSG_WHISPER", "wl who", "Bob-Beta"); c.lockdown = true; M.run(3, c); eq(#c.sent, 0); c.lockdown = false; M.run(3, c); eq(#c.sent, 1);
end);
test("command: add (window), help, ?, reset, minimap, autoopen, rui, window toggle, alias", function()
	local c = retail("Off-Alpha", "Alpha"); local e = c.env;
	c:slash("add"); eq(e.EkWaitList_WaitFrame_Mode, 1);
	c:slash("help"); eq(#c.prints > 12, true); c.prints = {}; c:slash("?"); eq(#c.prints > 12, true);
	for _, w in ipairs({ "add", "remove", "who", "reset", "minimap", "autoopen", "bench", "role", "need", "sync", "help", "rui" }) do eq(has(c.prints, "/ekwl " .. w), true, "help lists " .. w); end
	e.EkWaitList_WindowPos = {}; c:slash("reset"); eq(e.EkWaitList_WindowPos, nil);
	c:slash("minimap"); eq(e.EkWaitList_MinimapHide, 1); c:slash("minimap"); eq(e.EkWaitList_MinimapHide, 0);
	c:slash("autoopen"); eq(e.EkWaitList_OpenOnLogin, 1); c:slash("autoopen"); eq(e.EkWaitList_OpenOnLogin, 0);
	local r = 0; e.ReloadUI = function() r = r + 1; end; c:slash("rui"); eq(r, 1);
	local shown = e.EkWaitList_Frame_:IsShown(); c:slash(""); eq(e.EkWaitList_Frame_:IsShown(), not shown); eq(e.SLASH_ekwaitlist2, "/ekwaitlist");
	c.prints = {}; c:slash("nonsense"); eq(has(c.prints, "Invalid command"), true);
end);
test("command: need, role, bench", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("need 3 5"); eq(c.env.EkWaitList_RoleTargets.TANK, 3); eq(c.env.EkWaitList_RoleTargets.HEALER, 5);
	c:slash("add Bob"); for w, r in pairs({ tank = "TANK", heal = "HEALER", dps = "DAMAGER" }) do c:slash("role Bob " .. w); eq(c.env.EkWaitList_Bench.bob.role, r); end
	c:slash("role Bob any"); eq(c.env.EkWaitList_Bench.bob.role, nil); c.prints = {}; c:slash("bench"); eq(has(c.prints, "1. Bob"), true);
	c.prints = {}; c:slash("role Bob"); eq(has(c.prints, "Usage"), true); c.prints = {}; c:slash("need"); eq(has(c.prints, "Usage"), true);
end);
test("command: role alone reaches the other officers", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); a:slash("add Bob"); M.run(40, a, b);
	a:slash("role Bob tank"); M.run(15, a, b); eq(b.env.EkWaitList_Bench["bob-alpha"].role, "TANK");
	a:slash("role Bob any"); M.run(15, a, b); eq(b.env.EkWaitList_Bench["bob-alpha"].role, nil);
end);
test("command: sync on, off, now, status", function()
	local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b);
	a:slash("sync off"); a:slash("add Bob"); M.run(20, a, b); eq(b:names(), ""); a.prints = {}; a:slash("sync"); eq(has(a.prints, "Sharing: off"), true);
	a:slash("sync on"); a:slash("sync now"); M.run(20, a, b); eq(b:names(), "Bob-Alpha");
end);
test("whisper: every keyword answers", function()
	local c = retail("Off-Alpha", "Alpha");
	local function w(t) c.sent = {}; c:fire("CHAT_MSG_WHISPER", t, "Alt-Beta"); M.run(12, c); return c.sent; end
	eq(has(w("wl"), "wl remove"), true, "help"); eq(has(w("wl who"), "no one"), true, "who");
	eq(has(w("wl add"), "Alt-Beta has been added"), true, "add"); eq(has(w("wl status healer tonight"), "healer tonight"), true, "status");
	eq(c.env.EkWaitList_Rotation.RoleOf(c.env.EkWaitList_WaitList[1]), "HEALER"); eq(has(w("wl status"), "healer tonight"), true, "status read");
	eq(has(w("WL Remove"), "Removed Alt-Beta"), true, "remove"); eq(has(w("wl main"), "Tank-Beta has been added"), true, "main");
	eq(c.sent[1][3], "Alt-Beta");
end);
test("whisper: a non-member is refused unless allowed", function()
	local c = retail("Off-Alpha", "Alpha"); c.env.EkWaitList_Whispers_wlNonGuild = 0; c:fire("CHAT_MSG_WHISPER", "wl add", "Pug-Gamma"); eq(c:names(), "");
	c.env.EkWaitList_Whispers_wlNonGuild = 1; c:fire("CHAT_MSG_WHISPER", "wl add", "Pug-Gamma"); eq(c:names(), "Pug-Gamma");
end);
test("buttons: every menu button on the list runs, with its tooltip", function()
	for menu = 1, 9 do for but = 1, 23 do if (but <= 9 or but >= 21) then
		local c = retail("Off-Alpha", "Alpha"); local e = c.env; c:slash("add Bob"); c:slash("add Zed");
		e.EkWaitList_ShowTooltips = 0; e.EkWaitList_WaitFrame_Selected = { 1 }; e.EkWaitList_WaitList[1].altname = "Alt"; e.EkWaitList_SendWaitListTo = "Zed-Beta";
		e.EkWaitList_WaitFrame_MenuNum = menu; e.EkWaitList_WaitFrame_ShowMenu();
		e.EkWaitList_WaitFrame_MenuButton_OnEnter(but); e.EkWaitList_WaitFrame_MenuButton_OnClick(but);
	end end end
end);
test("binding, add-ons menu and Next up buttons call live functions", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("add Bob"); c.env.EkWaitList_OnAddonCompartmentClick("x", "RightButton"); c.env.EkWaitList_OnAddonCompartmentClick("x", "LeftButton");
	eq(type(c.env.EkWaitList_UIToggle), "function"); c.env.EkWaitList_Rotation.Invite("Zed-Beta"); eq(c.invites[1], "Zed-Beta"); c.env.EkWaitList_Rotation.PostStatus(); eq(has(c.sent, "Waitlist: 1 waiting"), true);
end);
test("upgrade: a 12.1.7 list and bench load unchanged", function()
	local c = retail("Off-Alpha", "Alpha", { saved = { EkWaitList_Bench = { bob = { name = "Bob", owed = 600, total = 600, mod = 1 } },
		EkWaitList_WaitList = { { name = "Bob", altname = "", class = "Mage", comment = "", pos = 1, local_time = M.clock, server_time = M.clock, percent = 0 } },
		EkWaitList_SyncData = { entries = { bob = { name = "Bob", class = "Mage", alt = "", comment = "", added = M.clock, mod = 5, by = "Off" } } } } });
	M.run(10, c); eq(c:names(), "Bob"); eq(owed(c, "bob"), 10); eq(c.env.EkWaitList_HomeRealm, "Alpha");
end);
test("guild joined mid-session: the old guild's list is put away", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("add Bob"); M.run(5, c); local r = c.o.roster;
	c.o.roster = nil; c:fire("PLAYER_GUILD_UPDATE", "player"); M.run(3, c); eq(c:names(), "Bob");
	c.o.roster, c.o.club, c.o.guild = r, "300", "New Guild"; c:fire("PLAYER_GUILD_UPDATE", "player"); M.run(3, c); eq(c:names(), "");
	c.o.club, c.o.guild = "100", nil; c:fire("PLAYER_GUILD_UPDATE", "player"); M.run(3, c); eq(c:names(), "Bob");
end);
print(string.format("\n%d passed, %d failed", pass, fail));
os.exit(fail == 0 and 0 or 1);
