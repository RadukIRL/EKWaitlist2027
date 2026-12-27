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

-- ------ Attendance ------
M.clock = 1800000000 - 1800000000 % 86400 + 20 * 3600;  -- 20:00
local function att(c, name) local p, n, of = c.env.EkWaitList_Attend.Percent(name); return p .. "% " .. n .. "/" .. of; end
local function raid(c, ...) c.group = { ... }; c.instance = "raid"; c:fire("GROUP_ROSTER_UPDATE"); end
local function nextday() M.clock = M.clock - M.clock % 86400 + 86400 + 20 * 3600; end
test("attendance: raiders and the online bench get credit; offline and absent don't", function()
	local c = retail("Off-Alpha", "Alpha"); c:slash("add Bob"); c:slash("add Zed"); c.offline = { ["Zed-Beta"] = true }; for _ = 1, 3 do c:fire("GUILD_ROSTER_UPDATE"); end
	raid(c, "Off-Alpha", "Lead-Beta"); M.run(20 * 60, c);
	eq(att(c, "Off"), "33% 1/1"); eq(att(c, "Lead-Beta"), "33% 1/1"); eq(att(c, "Bob"), "33% 1/1", "bench"); eq(att(c, "Zed-Beta"), "0% 0/0", "offline"); eq(att(c, "Tank-Beta"), "0% 0/0");
end);
test("attendance: under 15 minutes is no credit; raid and bench minutes add up", function()
	local c = retail("Off-Alpha", "Alpha"); raid(c, "Off-Alpha", "Lead-Beta", "Zed-Beta"); c:slash("add Bob"); M.run(10 * 60, c);
	raid(c, "Off-Alpha", "Lead-Beta", "Bob-Alpha"); M.run(10 * 60, c); eq(att(c, "Bob"), "33% 1/1"); eq(att(c, "Zed-Beta"), "0% 0/0");
end);
test("attendance: an alt counts for its main", function()
	local c = retail("Off-Alpha", "Alpha"); raid(c, "Off-Alpha", "Alt-Alpha"); M.run(20 * 60, c); eq(att(c, "Tank-Beta"), "33% 1/1"); eq(att(c, "Alt"), "33% 1/1");
end);
test("attendance: not in the open world, matchmade groups or pug raids", function()
	for _, how in ipairs({ "world", "matchmade", "pug" }) do
		local c = retail("Off-Alpha", "Alpha"); raid(c, "Off-Alpha", "Lead-Beta");
		if (how == "world") then c.instance = "none"; elseif (how == "matchmade") then c.matchmade = true; else raid(c, "Off-Alpha", "P-X", "Q-X", "R-X"); end
		M.run(20 * 60, c); eq(att(c, "Off"), "0% 0/0", how);
	end
end);
test("attendance: a regular beats an occasional raider; midnight stays one night", function()
	local c = retail("Off-Alpha", "Alpha");
	for n = 1, 5 do nextday(); raid(c, "Off-Alpha", "Bob-Alpha", (n == 1) and "Zed-Beta" or "Lead-Beta"); M.run(20 * 60, c); M.clock = M.clock + 4 * 3600; M.run(20 * 60, c); end
	eq(att(c, "Bob"), "100% 5/5"); eq(att(c, "Zed-Beta"), "20% 1/5"); eq(att(c, "Lead-Beta"), "100% 4/4");
	c.group = {}; c.instance = nil; c:slash("add Zed"); c:slash("add Bob"); c.env.EkWaitList_Bench = {}; M.run(60, c);
	eq(c.env.EkWaitList_Rotation.Ranked()[1].name, "Bob", "equal bench time");
	c.env.EkWaitList_Bench["zed-beta"].owed = 3600; eq(c.env.EkWaitList_Rotation.Ranked()[1].name, "Zed-Beta", "bench time still comes first");
	M.clock = M.clock + 61 * 86400; c.env.EkWaitList_Attend.Changed(); eq(att(c, "Bob"), "0% 0/0", "old nights drop off");
end);
test("attendance: secret names in an encounter don't cost credit", function()
	local c = retail("Off-Alpha", "Alpha"); raid(c, "Off-Alpha", "Bob-Alpha"); M.run(60, c);
	c.lockdown = true; c.group = { M.SECRET, M.SECRET }; M.run(20 * 60, c); eq(att(c, "Bob"), "33% 1/1");
end);


test("command: attendance, att, <name>, add, skip", function()
	nextday(); local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b);
	a.prints = {}; a:slash("attendance"); eq(has(a.prints, "No attendance yet"), true); a:slash("attendance skip"); eq(has(a.prints, "Nothing is recorded"), true);
	a:slash("attendance add Bob"); a.prints = {}; a:slash("att"); eq(has(a.prints, "Bob: 33% (1 of 1 nights since"), true);
	a.prints = {}; a:slash("attendance bob"); eq(has(a.prints, "Bob: 33%"), true); 
	a:slash("attendance skip"); eq(att(a, "Bob"), "0% 0/0", "skipped"); a:slash("attendance skip"); eq(att(a, "Bob"), "33% 1/1", "counted again");
	a.prints = {}; a:slash("attendance nobody"); eq(has(a.prints, "not in the guild"), true); a.prints = {}; a:slash("help"); eq(has(a.prints, "attendance"), true);
end);
test("attendance: kept per guild, and follows a change of realm", function()
	nextday(); local a = retail("Off-Alpha", "Alpha"); M.run(5, a); a:slash("attendance add Bob"); local saved = a:save();
	local b = retail("Lead-Beta", "Beta", { saved = saved }); M.run(2, b); eq(att(b, "Bob-Alpha"), "33% 1/1"); eq(att(b, "Bob"), "0% 0/0"); saved = b:save();
	b = retail("Lead-Beta", "Beta", { saved = saved, club = "200", guild = "Other" }); M.run(2, b); eq(att(b, "Bob-Alpha"), "0% 0/0"); saved = b:save();
	b = retail("Lead-Beta", "Beta", { saved = saved }); M.run(2, b); eq(att(b, "Bob-Alpha"), "33% 1/1");
end);
test("forever: attendance with surnames is recorded and shared", function()
	nextday(); local a, b = forever("Off Icer"), forever("Off Duty"); M.run(15, a, b); raid(a, "Off Icer", "Bob Smith"); a:slash("add Alt Stone"); M.run(20 * 60, a, b); a.group = {}; M.run(120, a, b); eq(att(b, "Bob Smith"), "0% 0/0", "not before accepting"); b:slash("attendance updates add");
	eq(att(b, "Bob Smith"), "33% 1/1"); eq(att(b, "Bob Jones"), "0% 0/0"); eq(att(b, "Zed Stone"), "33% 1/1", "main of the benched alt");
	a.prints = {}; a:slash("attendance bob smith"); eq(has(a.prints, "Bob Smith: 33%"), true); a:slash("attendance add bob jones"); eq(att(a, "Bob Jones"), "33% 1/1");
end);

-- ------ Rules, recruits, item level, sync ------
local function said(c, cmd, text) c.prints = {}; c:slash(cmd); eq(has(c.prints, text), true, cmd .. " says " .. text); end
local PUG = { "Off-Alpha", "P-X", "Q-X", "R-X" };
test("rules: every rule shows, changes, turns off and goes back to its default", function()
	nextday(); local c = retail("Off-Alpha", "Alpha"); M.run(3, c);
	for _, r in ipairs({ { "record", "off" }, { "members", "everyone" }, { "guildshare", "80" }, { "guildshare", "off" }, { "place", "anywhere" }, { "matchmade", "on" }, { "minutes", "30" }, { "minutes", "off" },
		{ "bench", "off" }, { "online", "off" }, { "days", "off" }, { "nights", "off" }, { "newcomers", "off" }, { "reset", "off" }, { "ties", "off" }, { "itemlevel", "off" } }) do
		said(c, "attendance set " .. r[1] .. " " .. r[2], r[1] .. " = " .. r[2]); said(c, "attendance rules", "* " .. r[1] .. " = " .. r[2]);
		c:slash("attendance set " .. r[1] .. " default"); c.prints = {}; c:slash("attendance rules"); eq(has(c.prints, "* " .. r[1]), false, r[1]);
	end
	said(c, "attendance set minutes 9999", "1 to 600, or off"); said(c, "attendance set members off", "guild or everyone"); said(c, "attendance set bogus 1", "Attendance rules");
	c:slash("attendance set minutes 30"); c:slash("attendance set default"); c.prints = {}; c:slash("attendance rules"); eq(has(c.prints, "* minutes"), false);
end);
test("rules: each one changes what is recorded", function()
	local function go(set, setup, who, want) nextday(); local c = retail("Off-Alpha", "Alpha"); M.run(3, c); for _, s in ipairs(set) do c:slash("attendance set " .. s); end
		raid(c, "Off-Alpha", "Lead-Beta"); setup(c); M.run(20 * 60, c); eq(att(c, who), want, table.concat(set, ",") .. " " .. who); return c; end
	local none = function() end;
	go({ "record off" }, none, "Off", "0% 0/0");
	go({ "guildshare off" }, function(c) raid(c, unpack(PUG)); end, "Off", "33% 1/1"); go({ "guildshare off" }, function(c) raid(c, unpack(PUG)); end, "P-X", "0% 0/0");
	go({ "members everyone" }, function(c) raid(c, unpack(PUG)); end, "P-X", "33% 1/1");
	go({ "place anywhere" }, function(c) c.instance = "none"; end, "Off", "33% 1/1"); go({ "matchmade on" }, function(c) c.matchmade = true; end, "Off", "33% 1/1");
	go({ "bench off" }, function(c) c:slash("add Bob"); end, "Bob", "0% 0/0"); go({ "nights off" }, none, "Off", "100% 1/1"); go({ "minutes 30" }, none, "Off", "0% 0/0");
	go({ "online off" }, function(c) c.offline = { ["Zed-Beta"] = true }; c:slash("add Zed"); for _ = 1, 3 do c:fire("GUILD_ROSTER_UPDATE"); end end, "Zed-Beta", "33% 1/1");
	local c = go({ "minutes 30" }, none, "Off", "0% 0/0"); c:slash("attendance set minutes 15"); eq(att(c, "Off"), "33% 1/1", "applies to recorded nights");
	c:slash("attendance set newcomers off"); c:slash("attendance set nights off"); nextday(); raid(c, "Off-Alpha", "Bob-Alpha"); M.run(20 * 60, c); eq(att(c, "Bob"), "50% 1/2");
	M.clock = M.clock + 70 * 86400; c.env.EkWaitList_Attend.Changed(); eq(att(c, "Bob"), "0% 0/0"); c:slash("attendance set days off"); eq(att(c, "Bob"), "50% 1/2", "days off counts everything");
end);
test("rules: ties off ranks by bench time alone", function()
	nextday(); local c = retail("Off-Alpha", "Alpha"); M.run(3, c); c:slash("attendance add Bob"); c:slash("add Bob"); c:slash("add Zed"); M.run(5, c); c.env.EkWaitList_Rotation.Reconcile();
	c.env.EkWaitList_Bench["zed-beta"].owed = 60; eq(c.env.EkWaitList_Rotation.Ranked()[1].name, "Bob"); c:slash("attendance set ties off"); eq(c.env.EkWaitList_Rotation.Ranked()[1].name, "Zed-Beta");
end);
test("no guild: list, attendance, item level and status work for a list of raiders", function()
	nextday(); local c = M.NewClient({ player = "Solo-Alpha", realm = "Alpha" }); M.run(15, c); said(c, "attendance", "members everyone"); c:slash("attendance set members everyone");
	c.ilvl = { ["Solo-Alpha"] = 640.7, ["Ann-X"] = 633.2 }; c:slash("add Benchy-Y"); eq(c:names(), "Benchy-Y"); raid(c, "Solo-Alpha", "Ann-X"); M.run(20 * 60, c);
	eq(att(c, "Solo"), "33% 1/1"); eq(att(c, "Ann-X"), "33% 1/1"); eq(att(c, "Benchy-Y"), "33% 1/1", "bench"); said(c, "attendance", "Ann-X: 33% (1 of 1 nights since"); eq(has(c.prints, "item level 633"), true); eq(has(c.prints, "item level 640"), true);
	c.sent = {}; c.env.EkWaitList_Rotation.PostStatus(); eq(c.sent[1][2], "RAID"); said(c, "sync attendance guild", "needs a guild"); said(c, "sync", "not in a guild");
end);
test("recruits: tracked by name before they join, history kept when they do", function()
	nextday(); local c = retail("Off-Alpha", "Alpha"); M.run(3, c); said(c, "attendance add Newbie-X", "attendance track Newbie-X"); said(c, "attendance track Newbie-X", "Tracking Newbie-X"); said(c, "attendance", "Newbie-X (not in guild): 0% (not seen yet)");
	raid(c, "Off-Alpha", "Lead-Beta", "Newbie-X", "Pug-X"); c.ilvl = { ["Newbie-X"] = 610 }; M.run(20 * 60, c); eq(att(c, "Newbie-X"), "33% 1/1"); eq(att(c, "Pug-X"), "0% 0/0", "others are not tracked");
	local roster = { unpack(RETAIL) }; roster[#roster + 1] = { "Newbie-X", 4 }; local saved = c:save(); nextday(); c = retail("Off-Alpha", "Alpha", { saved = saved, roster = roster }); M.run(3, c);
	raid(c, "Off-Alpha", "Newbie-X"); c.ilvl = { ["Newbie-X"] = 625 }; M.run(20 * 60, c); said(c, "attendance", "Newbie-X: 67% (2 of 2 nights since"); eq(has(c.prints, "item level 610 -> 625"), true);
	c.prints = {}; c:slash("attendance newbie-x"); eq(has(c.prints, "min, item level 610"), true); eq(has(c.prints, "min, item level 625"), true);
end);
test("item level: one baseline a night, mains only, not in combat or while the player inspects", function()
	nextday(); local c = retail("Off-Alpha", "Alpha"); c.ilvl = { ["Lead-Beta"] = 600, ["Alt-Alpha"] = 400 }; c.combat = true; raid(c, "Off-Alpha", "Lead-Beta", "Alt-Alpha"); M.run(120, c); eq(c.inspects, nil, "combat");
	c.combat = false; c.env.InspectFrame = { unit = "target", IsShown = function() return false; end }; M.run(60, c); eq(c.inspects, nil, "player is inspecting"); c.env.InspectFrame = nil;
	c.far = { ["Lead-Beta"] = true }; M.run(60, c); eq(c.inspects, nil, "out of range"); c.far = nil; M.run(60, c); eq(c.inspects, 1, "alt is not inspected"); c.ilvl["Lead-Beta"] = 650; M.run(120, c); eq(c.inspects, 1);
	local rec = c.env.EkWaitList_Attendance[c.env.EkWaitList_Attend.Night()]; eq(rec.il["lead-beta"], 600); eq(rec.il["tank-beta"], nil);
end);

test("sync: rules follow the latest officer, also at login", function()
	nextday(); local a, b = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); M.run(15, a, b); a:slash("attendance set minutes 25"); M.run(10, a, b); eq(b.env.EkWaitList_Attend.Rule("minutes"), 25);
	local late = retail("Lead-Beta", "Beta"); M.run(30, a, late); eq(late.env.EkWaitList_Attend.Rule("minutes"), 25); late:slash("attendance set minutes default"); M.run(10, a, late); eq(a.env.EkWaitList_Attend.Rule("minutes"), 15);
end);


test("send list to a player on another realm goes over the raid channel, to that player only", function()
	local a, b, x = retail("Off-Alpha", "Alpha"), M.NewClient({ player = "Solo-Gamma", realm = "Gamma" }), M.NewClient({ player = "Other-Gamma", realm = "Gamma" }); a:slash("add Bob"); a.group = { "Off-Alpha", "Solo-Gamma", "Other-Gamma" };
	a.env.EkWaitList_Whisper_WaitList_Send("Solo-Gamma"); M.run(10, a, b, x); eq(b.env.EkWaitList_SentList_WaitList[1].name, "Bob-Alpha"); eq(x.env.EkWaitList_SentList_WaitList, nil);
end);
test("forever: rules, recruits, item level and player sync with surnames", function()
	nextday(); local a, b = forever("Off Icer"), M.NewClient({ forever = true, player = "Solo Raider" }); M.run(15, a, b); said(a, "attendance track new face", "Tracking New Face"); raid(a, "Off Icer", "New Face"); a.ilvl = { ["New Face"] = 61 }; M.run(20 * 60, a, b);
	said(a, "attendance new face", "33% (1 of 1 nights since"); eq(has(a.prints, "item level 61"), true); a:slash("sync attendance solo raider"); M.run(20, a, b); eq(b.popup ~= nil, true); b.popup.d.OnAccept(); eq(att(b, "New Face"), "33% 1/1"); said(b, "attendance", "New Face: 33%"); M.run(5, a, b); eq(has(a.prints, "Solo Raider added what they lacked"), true);
end);



-- ------ Managing attendance ------
-- Everything in the record in use, as text, to see that it did not change.
local function dump(v) if (type(v) ~= "table") then return tostring(v); end local k = {}; for key in pairs(v) do k[#k + 1] = key; end table.sort(k, function(a, b) return tostring(a) < tostring(b); end);
	local o = {}; for _, key in ipairs(k) do local d = dump(v[key]); if (d ~= "{}") then o[#o + 1] = tostring(key) .. "=" .. d; end end return "{" .. table.concat(o, ",") .. "}"; end
local function master(c) return dump(c.env.EkWaitList_Attendance) .. dump(c.env.EkWaitList_AttendMeta.cuts or {}); end
local function night(c) return c.env.EkWaitList_Attend.Night(); end
local function day(c, n) return os.date("!%m/%d", (n or night(c)) * 86400); end
local function raidnight(c, ...) nextday(); raid(c, ...); M.run(20 * 60, c); c.group = {}; M.run(61, c); return night(c); end
local OFFICERS = function() return retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"); end
local function panel(c) local p = c.env.EkWaitList_AttendanceFrame; c.env.EkWaitList_Attend.UpdatePanel(); return p; end
local function press(c, text) local p = panel(c); for _, b in ipairs(p.Buttons) do if (b.shown and b.text:find(text, 1, true)) then eq(b.enabled, true, text .. " enabled"); b.scripts.OnClick(b); return; end end error("no button " .. text, 2); end
local function pick(c, text) local p = panel(c); for _, r in ipairs(p.Rows) do if (r.Cells[1].text:find(text, 1, true)) then r.scripts.OnClick(r); return; end end error("no row " .. text, 2); end
local function cell(c, text, n) for _, r in ipairs(panel(c).Rows) do if (r.Cells[1].text:find(text, 1, true)) then return r.Cells[n].text, r; end end end

test("updates: a raid I missed is offered, changes nothing until accepted, then only adds", function()
	nextday(); local a, b = OFFICERS(); M.run(15, a, b); raidnight(a, "Off-Alpha", "Lead-Beta", "Bob-Alpha"); a:slash("attendance remove Zed");
	nextday(); raid(b, "Lead-Beta", "Bob-Alpha", "Zed-Beta"); M.run(20 * 60, b); local before = master(a); b.group = {}; a.prints = {}; M.run(120, a, b);
	eq(master(a), before, "master untouched"); eq(has(a.prints, "Lead-Beta has attendance you don't: " .. day(b)), true); said(a, "attendance updates", "from Lead-Beta: 3 players"); eq(att(a, "Zed-Beta"), "0% 0/0");
	a:slash("attendance updates add"); eq(att(a, "Zed-Beta"), "33% 1/1"); eq(att(a, "Bob"), "67% 2/2"); said(a, "attendance updates", "no updates"); a:slash("attendance revert"); eq(master(a), before, "reverted exactly");
end);
test("updates: found at login too, across realms; both directions; no chatter once settled", function()
	nextday(); local a = retail("Off-Alpha", "Alpha"); M.run(15, a); a:slash("attendance add Bob"); nextday(); local b = retail("Lead-Beta", "Beta"); M.run(15, b); b:slash("attendance add Zed"); M.net = {}; M.run(90, a, b);
	local sa, sb = a:save(), b:save(); a, b = retail("Off-Alpha", "Alpha", { saved = sa }), nil; b = retail("Lead-Beta", "Beta", { saved = sb }); M.run(200, a, b);
	eq(att(a, "Zed-Beta"), "0% 0/0"); eq(att(b, "Bob-Alpha"), "0% 0/0"); a:slash("attendance updates add"); b:slash("attendance updates add"); eq(att(a, "Zed-Beta"), "33% 1/1"); eq(att(b, "Bob-Alpha"), "33% 1/2");
	sa = a:save(); a = retail("Off-Alpha", "Alpha", { saved = sa }); a.prints = {}; M.run(100, a, b); eq(has(a.prints, "has attendance you don't"), false); M.run(60, a, b); eq(#M.net, 0);
end);
test("updates: two officers at the same raid aren't bothered by a minute's difference", function()
	nextday(); local a, b = OFFICERS(); M.run(15, a, b); raid(a, "Off-Alpha", "Lead-Beta", "Bob-Alpha"); M.run(61, a); raid(b, "Off-Alpha", "Lead-Beta", "Bob-Alpha"); M.run(20 * 60, a, b); a.group, b.group = {}, {}; a.prints, b.prints = {}, {}; M.run(120, a, b);
	eq(has(a.prints, "attendance you don't"), false); eq(has(b.prints, "attendance you don't"), false); eq(att(a, "Bob"), "33% 1/1");
end);
test("updates: ignored ones stay away, also after a relog; edits, removed players and deleted nights stay as they are", function()
	nextday(); local a, b = OFFICERS(); M.run(15, a, b); local n = raidnight(b, "Lead-Beta", "Bob-Alpha", "Zed-Beta"); a:slash("attendance updates"); M.run(200, a, b); said(a, "attendance updates", "from Lead-Beta"); a:slash("attendance updates ignore"); said(a, "attendance updates", "no updates");
	local sa, sb = a:save(), b:save(); a = retail("Off-Alpha", "Alpha", { saved = sa }); b = retail("Lead-Beta", "Beta", { saved = sb }); M.run(120, a, b); said(a, "attendance updates", "no updates");
	n = raidnight(b, "Lead-Beta", "Bob-Alpha", "Zed-Beta"); a:slash("attendance updates"); M.run(200, a, b); a:slash("attendance updates add"); eq(att(a, "Bob"), "33% 1/1", "only the second night"); said(a, "attendance edit Bob " .. day(a, n) .. " absent", "absent"); a:slash("attendance remove Zed"); local before = master(a);
	sb = b:save(); b = retail("Lead-Beta", "Beta", { saved = sb }); M.run(120, a, b); said(a, "attendance updates", "no updates"); eq(master(a), before); a:slash("attendance delete " .. day(a, n)); sb = b:save(); b = retail("Lead-Beta", "Beta", { saved = sb }); M.run(120, a, b); said(a, "attendance updates", "no updates"); eq(att(a, "Lead-Beta"), "0% 0/0");
end);
test("updates: an officer with an empty record is offered everything", function()
	nextday(); local a = retail("Off-Alpha", "Alpha"); M.run(15, a); raidnight(a, "Off-Alpha", "Bob-Alpha"); raidnight(a, "Off-Alpha", "Bob-Alpha"); local b = retail("Lead-Beta", "Beta"); M.run(200, a, b); eq(#b.env.EkWaitList_Attend.Updates(), 2); eq(next(b.env.EkWaitList_Attendance), nil); b:slash("attendance updates add"); eq(att(b, "Bob-Alpha"), "67% 2/2");
end);
test("updates: only officers' unless set to guild; off means none", function()
	nextday(); local a, m = retail("Off-Alpha", "Alpha"), retail("Member-Beta", "Beta", { rank = 4 }); m:slash("sync attendance updates guild"); M.run(15, a, m); raidnight(m, "Member-Beta", "Bob-Alpha"); M.run(90, a, m); said(a, "attendance updates", "no updates");
	said(a, "sync attendance updates guild", "updates: guild"); M.run(120, a, m); said(a, "attendance updates", "from Member-Beta"); eq(att(a, "Bob"), "0% 0/0"); a:slash("attendance updates ignore"); said(a, "sync attendance updates off", "updates: off");
	raidnight(m, "Member-Beta", "Zed-Beta"); M.run(90, a, m); said(a, "attendance updates", "no updates"); said(m, "attendance set minutes 1", "Only officers");
end);
test("send: add, replace, decline; nothing changes before the answer; sender hears back", function()
	nextday(); local a, b = OFFICERS(); M.run(15, a, b); raidnight(a, "Off-Alpha", "Bob-Alpha"); M.run(60, a, b); b:slash("attendance updates ignore"); raidnight(b, "Lead-Beta", "Zed-Beta"); M.run(60, a, b);
	a:slash("attendance updates ignore"); local before = master(b); said(a, "sync attendance officers", "1 nights, 2 players"); M.run(30, a, b); eq(master(b), before); eq(b.popup.text:find("Off%-Alpha sent you") ~= nil, true); eq(b.popup.d.button3, "Replace mine");
	b.popup.d.OnCancel(nil, nil, "override"); eq(has(b.prints, "Declined"), false); b.popup.d.OnCancel(nil, nil, "clicked"); M.run(5, a, b); eq(master(b), before, "declined"); eq(has(a.prints, "Lead-Beta declined"), true);
	a:slash("sync attendance officers"); M.run(30, a, b); b.popup.d.OnAccept(); eq(att(b, "Bob-Alpha"), "33% 1/2"); eq(att(b, "Zed"), "33% 1/1", "kept"); b:slash("attendance revert 1"); eq(master(b), before);
	a:slash("sync attendance officers"); M.run(30, a, b); b.popup.d.OnAlt(); eq(att(b, "Bob-Alpha"), "33% 1/1"); eq(att(b, "Zed"), "0% 0/0", "replaced"); M.run(5, a, b); eq(has(a.prints, "Lead-Beta now uses"), true); b:slash("attendance revert 1"); eq(master(b), before, "exactly as before");
end);
test("send: my edits, removed players and deleted nights go along with the whole record", function()
	nextday(); local a, b = OFFICERS(); M.run(15, a, b); local n1 = raidnight(a, "Off-Alpha", "Bob-Alpha", "Zed-Beta"); local n2 = raidnight(a, "Off-Alpha", "Bob-Alpha"); a:slash("attendance updates"); b:slash("attendance updates"); M.run(200, a, b); b:slash("attendance updates add"); eq(att(b, "Bob-Alpha"), "67% 2/2");
	a:slash("attendance remove Zed"); a:slash("attendance edit Bob " .. day(a, n1) .. " absent"); a:slash("attendance delete " .. day(a, n2)); a:slash("sync attendance guild"); M.run(30, a, b); b.popup.d.OnAlt(); eq(att(b, "Zed"), "0% 0/0"); eq(att(b, "Bob-Alpha"), "0% 0/0"); eq(att(b, "Off-Alpha"), "33% 1/1");
	eq(b.env.EkWaitList_Attendance[n2].gone, true); eq(b.env.EkWaitList_Attendance[n1].e["bob-alpha"], true);
end);
test("send: only the chosen raids; 'replace' then touches only those", function()
	nextday(); local a, b = OFFICERS(); b:slash("sync attendance updates off"); M.run(15, a, b); local n = {}; for i = 1, 3 do n[i] = raidnight(a, "Off-Alpha", "Bob-Alpha"); end nextday(); b:slash("attendance add Zed"); local own = night(b); b:slash("attendance edit Tank " .. day(b, own) .. " present");
	said(a, "sync attendance Lead-Beta " .. day(a, n[1]) .. " " .. day(a, n[3]), "2 nights, 2 players"); M.run(30, a, b); eq(b.popup.d.button3, "Replace these"); b.popup.d.OnAlt(); eq(b.env.EkWaitList_Attendance[n[2]], nil, "not sent"); eq(b.env.EkWaitList_Attendance[n[3]].m["bob-alpha"] >= 15, true); eq(att(b, "Zed"), "33% 1/1", "own night kept");
	said(a, "sync attendance officers 1/99", "There is no raid night");
end);
test("send: who may send, and only one answer at a time", function()
	nextday(); local a, b, m = retail("Off-Alpha", "Alpha"), retail("Lead-Beta", "Beta"), retail("Member-Beta", "Beta", { rank = 4 }); M.run(15, a, b, m); said(a, "sync attendance officers", "no attendance to send"); a:slash("attendance add Bob"); m:slash("attendance add Zed"); said(m, "sync attendance guild", "Only officers");
	m.env.EkWaitList_Sync.IAmOfficer = function() return true; end; m:slash("sync attendance guild"); M.run(20, a, b, m); eq(b.popup, nil, "a member can't push to the guild"); a:slash("sync attendance officers"); said(a, "sync attendance officers", "Still sending"); M.run(20, a, b, m);
	eq(b.popup ~= nil, true); eq(m.popup, nil, "officer channel"); m:slash("sync attendance Lead"); M.run(20, a, b, m); eq(has(b.prints, "Answer Off-Alpha's first"), true); b:slash("attendance offer decline"); said(b, "attendance offer add", "No one has sent"); said(a, "sync attendance Off-Alpha", "That is you");
end);
test("send: with a player of another guild and realm", function()
	nextday(); local a, b = retail("Off-Alpha", "Alpha"), M.NewClient({ player = "Solo-Gamma", realm = "Gamma" }); M.run(15, a, b); b:slash("attendance track Newbie-X"); b:slash("attendance add Newbie-X"); raid(a, "Off-Alpha", "Solo-Gamma"); raid(b, "Off-Alpha", "Solo-Gamma"); a.instance, b.instance = "none", "none";
	b:slash("sync attendance Off-Alpha"); M.run(20, a, b); eq(att(a, "Newbie-X"), "0% 0/0"); a:slash("attendance offer"); a.popup.d.OnAccept(); eq(att(a, "Newbie-X"), "33% 1/1"); M.run(5, a, b); eq(has(b.prints, "Off-Alpha added what they lacked"), true);
end);
test("versions: two accepts by mistake can both be undone, mid-raid minutes are kept, and going back is reversible", function()
	nextday(); local a, b = OFFICERS(); b:slash("sync attendance updates off"); a:slash("sync attendance updates off"); M.run(15, a, b); a:slash("attendance add Bob"); b:slash("attendance add Zed"); nextday(); raid(b, "Lead-Beta", "Tank-Beta"); M.run(10 * 60, a, b); local first = dump(b.env.EkWaitList_Attendance[night(b) - 1]);
	for i = 1, 2 do a:slash("sync attendance officers"); M.run(30, a, b); b.popup.d.OnAlt(); eq(att(b, "Zed"), "0% 0/0"); end M.run(10 * 60, a, b); eq(att(b, "Tank"), "33% 1/1", "the raid in progress is kept in the new record too"); said(b, "attendance versions", "2: ");
	b:slash("attendance revert 2"); eq(dump(b.env.EkWaitList_Attendance[night(b) - 1]), first); eq(att(b, "Zed"), "33% 1/2"); eq(att(b, "Tank"), "33% 1/1", "20 minutes, though the mistake was in between"); b:slash("attendance revert 2"); eq(att(b, "Zed"), "0% 0/0", "swapped back"); b:slash("attendance revert 2");
	local saved = b:save(); b = retail("Lead-Beta", "Beta", { saved = saved }); M.run(3, b); eq(#b.env.EkWaitList_AttendMeta.backups, 2, "kept over a relog"); b:slash("attendance clear"); eq(att(b, "Zed"), "0% 0/0"); b:slash("attendance revert 1"); eq(att(b, "Zed"), "33% 1/2"); said(b, "attendance revert 7", "no such version");
end);
test("versions follow a change of realm, and stay with their guild", function()
	nextday(); local a = retail("Off-Alpha", "Alpha"); M.run(3, a); a:slash("attendance add Bob"); a:slash("attendance remove Zed"); a:slash("attendance clear"); local b = retail("Lead-Beta", "Beta", { saved = a:save() }); M.run(3, b); eq(b.env.EkWaitList_AttendMeta.backups[1].cuts["zed"] ~= nil, true); b:slash("attendance revert"); eq(att(b, "Bob-Alpha"), "33% 1/1"); eq(att(b, "Bob"), "0% 0/0");
	b = retail("Lead-Beta", "Beta", { saved = b:save(), club = "200", guild = "Other" }); M.run(3, b); eq(#(b.env.EkWaitList_AttendMeta.backups or {}), 0); b = retail("Lead-Beta", "Beta", { saved = b:save() }); M.run(3, b); eq(#b.env.EkWaitList_AttendMeta.backups, 1); eq(att(b, "Bob-Alpha"), "33% 1/1");
end);
test("edit, remove, delete, prune: each does its job and undo puts back exactly what was there", function()
	nextday(); local c = retail("Off-Alpha", "Alpha"); c.ilvl = { ["Lead-Beta"] = 600 }; M.run(3, c); local n1 = raidnight(c, "Off-Alpha", "Lead-Beta", "Bob-Alpha"); M.clock = M.clock + 30 * 86400; local n2 = raidnight(c, "Off-Alpha", "Lead-Beta"); local before = master(c);
	local function step(cmd, who, want) c:slash("attendance " .. cmd); eq(att(c, who), want, cmd); eq(master(c) ~= before, true, cmd); c:slash("attendance undo"); eq(master(c), before, "undo " .. cmd); end
	step("edit Bob " .. day(c, n2) .. " present", "Bob", "67% 2/2"); step("edit Lead " .. day(c, n1) .. " absent", "Lead-Beta", "33% 1/1"); step("edit Lead " .. day(c, n1) .. " 5", "Lead-Beta", "33% 1/1"); step("remove Lead", "Lead-Beta", "0% 0/0"); step("delete " .. day(c, n2), "Off", "33% 1/1"); step("prune 10", "Bob", "0% 0/0"); step("add Tank", "Tank-Beta", "33% 1/1");
	said(c, "attendance undo", "Nothing to undo"); said(c, "attendance edit Bob", "Usage"); said(c, "attendance prune x", "Usage"); said(c, "attendance delete 13/45", "There is no raid night"); said(c, "attendance remove Nobody", "no attendance"); said(c, "attendance nights", day(c, n1) .. ": 3 present");
	raid(c, "Off-Alpha", "Lead-Beta"); c:slash("attendance edit Lead " .. day(c) .. " absent"); M.run(20 * 60, c); eq(att(c, "Lead-Beta"), "33% 1/2", "recording leaves an edit alone");
end);
test("panel: list, player, night, versions, checkboxes for sending and accepting", function()
	nextday(); local a, b = OFFICERS(); eq(a.env.EkWaitList_AttendanceFrame.shown, true); M.run(15, a, b); eq(panel(a).Empty.text:find("Nothing recorded") ~= nil, true); local n1 = raidnight(a, "Off-Alpha", "Bob-Alpha"); local n2 = raidnight(a, "Off-Alpha", "Bob-Alpha", "Zed-Beta");
	eq(cell(a, "Bob", 2), "67%"); pick(a, "Bob"); eq(panel(a).Title.text, "Bob"); pick(a, day(a, n1)); eq(cell(a, day(a, n1), 2):find("no%*") ~= nil, true); press(a, "Undo"); press(a, "Back"); eq(cell(a, "Bob", 2), "67%"); pick(a, "Zed"); press(a, "Remove"); eq(cell(a, "Zed", 1), nil); eq(panel(a).Title.text, "Attendance");
	press(a, "Nights"); pick(a, day(a, n2)); press(a, "Don't count"); eq(att(a, "Off"), "33% 1/1"); press(a, "Count it"); press(a, "Delete night"); eq(panel(a).Title.text, "Raid nights"); press(a, "Undo"); press(a, "Back");
	press(a, "Sync"); local _, row = cell(a, day(a, n1), 1); eq(row.Box.shown, true); eq(row.Check.shown, false); eq(panel(a).Buttons[3].enabled, false, "nothing chosen"); pick(a, day(a, n1)); _, row = cell(a, day(a, n1), 1); eq(row.Check.shown, true); eq(panel(a).Status.text, "1 of 2 chosen"); press(a, "Select all"); eq(panel(a).Status.text, "2 of 2 chosen"); press(a, "Select none"); pick(a, day(a, n2)); press(a, "Next"); eq(panel(a).Title.text, "Send 1 nights to"); a.target = "Lead-Beta"; eq(cell(a, "Lead-Beta", 1), "Lead-Beta"); pick(a, "Officers"); eq(panel(a).Title.text, "Attendance"); _, row = cell(a, "Bob", 1); eq(row.Box.shown, false);
	M.run(30, a, b); local p = b.popup; b.popup = nil; press(b, "Updates ("); pick(b, "All of Off-Alpha's"); eq(b.popup ~= nil, true, "asked again"); p.d.OnCancel(nil, nil, "clicked"); M.run(200, a, b); b:slash("attendance updates"); eq(panel(b).Buttons[3].enabled, false);
	local sb = b:save(); b = retail("Lead-Beta", "Beta", { saved = sb }); M.run(100, a, b); press(b, "Updates ("); pick(b, day(a, n1)); press(b, "Add"); eq(att(b, "Bob-Alpha"), "33% 1/1"); press(b, "Select all"); press(b, "Ignore"); eq(panel(b).Empty.text:find("Nothing. Your") ~= nil, true); press(b, "Back"); press(b, "Versions"); local at = panel(b).Rows[2]; at.scripts.OnClick(at); eq(att(b, "Bob-Alpha"), "0% 0/0"); at.scripts.OnEnter(at);
	b.env.EkWaitList_WaitFrame_ViewButton_OnClick(); eq(b.env.EkWaitList_AttendanceFrame.shown, false); b.env.EkWaitList_NextUpAttend.scripts.OnClick(); eq(b.env.EkWaitList_AttendanceFrame.shown, true); eq(panel(b).Title.text, "Choose raids to send");
end);
test("panel: scrolls; upgrading from a version without attendance shows Att.%", function()
	nextday(); local c = retail("Off-Alpha", "Alpha", { saved = { EkWaitList_ShowRank = 1 } }); eq(c.env.EkWaitList_ShowRank, 0); M.run(5, c); for i = 1, 18 do c:slash("attendance track Extra" .. string.char(64 + i) .. "-X"); end local p = panel(c); eq(p.Status.text, "Not recording, 1-11 of 18"); for _ = 1, 9 do p.scripts.OnMouseWheel(p, -1); end eq(p.Status.text, "Not recording, 8-18 of 18"); eq(p.Rows[1].Cells[1].text, "* Extrah-X");
	c.env.EkWaitList_ShowRank = 1; c = retail("Off-Alpha", "Alpha", { saved = c:save() }); eq(c.env.EkWaitList_ShowRank, 1, "own choice is kept");
end);
test("updates: adding a night leaves my edits on that night alone", function()
	nextday(); local a, b = OFFICERS(); M.run(15, a, b); raid(a, "Off-Alpha", "Bob-Alpha"); raid(b, "Lead-Beta", "Bob-Alpha", "Zed-Beta"); M.run(20 * 60, a, b); a:slash("attendance edit Bob " .. day(a) .. " absent"); a.group, b.group = {}, {}; M.run(120, a, b);
	a:slash("attendance updates add"); eq(att(a, "Zed-Beta"), "33% 1/1"); eq(att(a, "Bob"), "0% 0/0"); a:slash("sync attendance updates off"); b:slash("sync attendance Off-Alpha"); M.run(20, a, b); a.popup.d.OnAccept(); eq(att(a, "Bob"), "0% 0/0", "nor by adding a whole record");
end);
test("export: a table for Excel, and as CSV", function()
	nextday(); local c = retail("Off-Alpha", "Alpha"); c.ilvl = { ["Lead-Beta"] = 600 }; said(c, "attendance export", "no attendance to export"); M.run(3, c); local n1 = raidnight(c, "Off-Alpha", "Lead-Beta"); local n2 = raidnight(c, "Off-Alpha", "Bob-Alpha"); c.env.EkWaitList_Attendance[n2].m["=cmd,\"x"] = 60; c:slash("attendance skip"); c.env.EkWaitList_Attend.Changed();
	local d1, d2 = os.date("!%Y-%m-%d", n1 * 86400), os.date("!%Y-%m-%d", n2 * 86400); press(c, "Export"); local f = c.env.EkWaitList_ExportFrame; local lines = {}; for l in (f.Box.text .. "\n"):gmatch("(.-)\n") do lines[#lines + 1] = l; end
	eq(lines[1], table.concat({ "Name", "In guild", "Attendance %", "Present", "Nights", "First iLvl", "Last iLvl", d1, d2 .. " (not counted)", d1 .. " iLvl", d2 .. " iLvl" }, "\t")); eq(#lines, 5);
	local bob, lead; for _, l in ipairs(lines) do eq(select(2, l:gsub("\t", "")), 10, "columns"); eq(l:find("^[=+@-]"), nil, "no formula"); if (l:find("^Bob")) then bob = l; elseif (l:find("^Lead")) then lead = l; end end
	eq(bob, "Bob\tyes\t0\t0\t0\t\t\t\tpresent\t\t"); eq(lead, "Lead-Beta\tyes\t33\t1\t1\t600\t600\tpresent\tabsent\t600\t"); f.Switch.scripts.OnClick(); eq(f.Box.text:find("Bob,yes,0,0,0,,,,present,,", 1, true) ~= nil, true); c:slash("attendance export"); eq(f.Box.text:find(",", 1, true), nil); f.Box.scripts.OnTextChanged(f.Box, true); f.Close.scripts.OnClick(); eq(f.shown, false);
end);
test("a 12.1.8 record is used as it is", function()
	nextday(); local c = retail("Off-Alpha", "Alpha"); local n = night(c); c = retail("Off-Alpha", "Alpha", { saved = { EkWaitList_Attendance = { [n - 1] = { m = { bob = 40, ["zed-beta"] = 1440 }, il = { bob = 600 }, it = { bob = 5 }, n = {} } }, EkWaitList_AttendRules = {} } }); M.run(3, c); eq(att(c, "Bob"), "33% 1/1"); c:slash("attendance remove Bob"); eq(att(c, "Bob"), "0% 0/0"); c:slash("attendance undo"); eq(att(c, "Bob"), "33% 1/1");
end);
test("a big record is sent within the limits, and list changes go ahead of it", function()
	nextday(); local roster = { unpack(RETAIL) }; for i = 1, 35 do roster[#roster + 1] = { "Raider" .. string.char(64 + i % 26 + 1) .. string.char(97 + math.floor(i / 26)) .. "-Burninglegion", 3 }; end local a, b = retail("Off-Alpha", "Alpha", { roster = roster }), retail("Lead-Beta", "Beta", { roster = roster }); b:slash("sync attendance updates off"); M.run(15, a, b);
	for d = 1, 26 do local rec = { m = {}, il = {}, it = {}, n = {} }; for i = 10, #roster do local k = roster[i][1]:lower(); rec.m[k], rec.il[k], rec.it[k] = 180, 650, (night(a) - d) * 86400 + 70000; end a.env.EkWaitList_Attendance[night(a) - d] = rec; end a.env.EkWaitList_Attend.Changed();
	said(a, "sync attendance officers", "26 nights, 35 players"); print("        " .. a.prints[1]:match("It takes.-%.")); a:slash("add Bob"); M.run(20, a, b); eq(b:names(), "Bob-Alpha", "the list did not wait"); a.lockdown = true; M.run(400, a, b); a.lockdown = false; M.run(200, a, b); b.popup.d.OnAlt(); eq(att(b, "Raiderba-Burninglegion"), "100% 26/26");
end);
print(string.format("\n%d passed, %d failed", pass, fail));
os.exit(fail == 0 and 0 or 1);
