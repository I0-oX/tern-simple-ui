local t = tern.i18n.t

-- simple.css shows these as the names of the sidebar's buttons, of the one that cancels a question
-- and of the one that leaves a helper, and on the mark for what an assistant hasn't checked;
-- plain.css as what a busy chat says.
local function name_buttons()
	local vars = {}
	for _, key in { "new_chat", "files", "settings", "notifications" } do
		table.insert(vars, `--simple-{key}: "{t("sidebar." .. key)}";`)
	end
	table.insert(vars, `--simple-working: "{t("chats.working")}";`)
	table.insert(vars, `--simple-inference: "{t("chats.inference")}";`)
	table.insert(vars, `--simple-cancel: "{t("actions.cancel")}";`)
	table.insert(vars, `--simple-viewing: "{t("chats.viewing")}";`)
	table.insert(vars, `--simple-leave: "← {t("chats.leave")}";`)
	tern.css("names", `:root \{ {table.concat(vars, " ")} \}`)
end

-- Tern leaves a step that was opened by hand showing after its "Worked for…" closes.
-- CSS can't ask which heading a step is under, so this spells out the way down from a
-- closed one, step by step, as far as a long run goes.
local function hide_closed_steps(): string
	local step = " + :is(.sf-work, .sf-work-line, .sf-work-more)"
	local keep = ":not(.ask-card, .ask-strip, .ask-scopes, [data-role^='omp.ask'], [data-role^='omp.approval'])"
		.. ":not(:has([data-role^='omp.ask'], [data-role^='omp.approval']))"
	local paths = {}
	for steps = 1, 60 do
		table.insert(paths, `.sf-main > .sf-work-head:not(.open){string.rep(step, steps)}{keep}`)
	end
	return `{table.concat(paths, ",")} \{ display: none !important; \}`
end

-- Hides technical details unless the user asked for them. Settings tabs have no
-- ids, so they go by name: one that Tern renames shows again.
local function hide_technical()
	if tern.kv.get("technical") then
		-- Tern's own + is back, so ours goes.
		tern.css("plain", "#widgetbar .wg[data-widget='simple-ui/new-chat'] { display: none !important; }")
		return
	end
	local tabs = {}
	for name in string.gmatch(t("technical.tabs"), "[^|]+") do
		table.insert(tabs, `[aria-label='{name}']`)
	end
	-- The last tab's group (System) holds only technical ones, so its heading goes too.
	tern.css(
		"plain",
		tern.fs.read("plain.css")
			.. hide_closed_steps()
			.. `.pf-nav .nav-row:is({table.concat(tabs, ", ")}), .pf-nav .pf-group:has(.nav-row{tabs[#tabs]}) > .nav-head \{ display: none; \}`
	)
end

local function ask(cx, message, done)
	cx.hosts:send("local", message):next(function(answer, err, cx)
		if not cx then
			return
		end
		local problem = err or answer.error
		if problem then
			cx:toast("error", t("projects.title"), problem)
		else
			done(answer, cx)
		end
	end)
end

local windows = tern.runtime.os == "windows"

local function new_project(cx)
	cx:prompt({ placeholder = t("projects.name"), icon = "folder", action = t("projects.name_key") })
		:next(function(typed, _err, cx)
			local name = typed and string.match(typed, "^%s*(.-)%s*$")
			if not cx or not name or name == "" then
				return
			end
			local refused = if windows then '[/\\:%c<>"|?*]' else "[/\\:%c]"
			if string.find(name, refused) or string.sub(name, 1, 1) == "." then
				cx:toast("error", t("projects.bad_name"), t("projects.bad_name_why"))
				return
			end
			cx:prompt({
				placeholder = t("projects.about"),
				icon = "folder",
				action = t("projects.about_key"),
			}):next(function(about, _err, cx)
				if not cx or not about then
					return
				end
				ask(cx, { op = "create", name = name, about = about }, function(project, cx)
					cx.sessions:create({ name = name, cwd = project.dir })
				end)
			end)
		end)
end

-- The page of projects (the "page" block in page.luau). It has a tab of its own, whose row the
-- sidebar hides, so that pressing any chat there leaves the page, the one it was opened from
-- too: Tern says nothing of a press on the tab already shown. That one, `back` in `tab`, comes
-- back when the page closes. Kept for a reload.
type Over = { page: number, view: string, page_tab: number?, tab: number?, back: number? }

local function page_over(cx): Over?
	local over = tern.kv.get("page_over")
	return if over and cx.session:pane(over.page) then over else nil
end

-- The tab on screen or, with the page there, the one it was opened from.
local function tab_here(cx): number?
	local focused, over = cx.session:focused(), page_over(cx)
	local tab = focused and cx.session:tab_of(focused)
	return if over and tab and tab == over.page_tab then over.tab else tab
end

type Chat = { path: string, cwd: string }
type Project = { id: number, name: string, dirs: { string }, chats: { Chat }? }

-- What is emptied on its own is no project's folder, unless it has no other.
local temporary = tern.getenv(if windows then "TEMP" else "TMPDIR") or "/tmp"

local function lasting(dirs: { string }, another: string?): { string }
	local all, kept = {}, {}
	local function add(dir: string)
		table.insert(all, dir)
		if dir ~= temporary and dir ~= "/tmp" then
			table.insert(kept, dir)
		end
	end
	if another then
		add(another)
	end
	for _, dir in dirs do
		if dir ~= another then
			add(dir)
		end
	end
	return if #kept > 0 then kept else all
end

-- Tern forgets a project once its last chat closes. The ones seen open are kept, with the
-- folders their chats run in and the chats they had, so that they can be opened again. Those on
-- another machine are left out: they stay there, and show again once Tern reaches it.
local function remember(cx): { Project }
	local kept: { Project } = tern.kv.get("opened") or {}
	local open, changed = {}, false
	local here = nil
	for _, host in cx.hosts:list() do
		if host.kind == "local" then
			here = host.id
		end
	end
	local sessions = {}
	for _, session in cx.sessions:list() do
		if session.host == here then
			open[session.id] = true
			table.insert(sessions, session)
		end
	end
	local by_id = {}
	for _, project in kept do
		by_id[project.id] = project
	end
	for _, session in sessions do
		local project = by_id[session.id]
		if not project then
			for _, other in kept do
				if other.name == session.name and not open[other.id] then
					project = other
				end
			end
			if not project then
				project = { id = session.id, name = session.name, dirs = {} }
				table.insert(kept, project)
			end
			project.id, by_id[session.id], changed = session.id, project, true
		end
		if project.name ~= session.name then
			project.name, changed = session.name, true
		end
	end
	local session_of = {}
	for _, tab in cx.session:tabs() do
		session_of[tab.id] = tab.session
	end
	local chats = {}
	for _, agent in cx.agents:list() do
		local tab = cx.session:tab_of(agent.pane)
		local project = tab and by_id[session_of[tab]]
		if project and agent.cwd and agent.cwd ~= "" then
			if not table.find(project.dirs, agent.cwd) then
				table.insert(project.dirs, agent.cwd)
				changed = true
			end
			if agent.omp_session_file then
				chats[project] = chats[project] or {}
				table.insert(chats[project], { path = agent.omp_session_file, cwd = agent.cwd })
			end
		end
	end
	for _, project in kept do
		local dirs = lasting(project.dirs)
		if #dirs ~= #project.dirs then
			project.dirs, changed = dirs, true
		end
	end
	for project, now in chats do
		if tern.json.encode(now) ~= tern.json.encode(project.chats or {}) then
			project.chats, changed = now, true
		end
	end
	if changed then
		tern.kv.set("opened", kept)
	end
	return kept
end

-- One types in the chat until pressing inside a file. Tern takes the keys to whatever opens, and
-- to the chat that opened it, even from another tab. Within the same frame they go back to
-- `typing`, the last pane that had them, so nothing of it is seen. This comes before anything
-- else that looks at which pane is in use.
local typing: number? = nil
local lent: { tab: number, at: number }? = nil

local function is_strip(pane: number): boolean
	return (tern.kv.get("file_tabs") or {})[tostring(pane)] ~= nil
end

-- The chat in a tab, rather than the files beside it.
local function chat_in(cx, tab: number): number?
	for _, pane in cx.session:panes() do
		if pane.tab == tab and not pane.floating and pane.kind ~= "files" and not pane.path and not is_strip(pane.pane) then
			return pane.pane
		end
	end
	return nil
end

local function settle(cx)
	local focused = cx.session:focused()
	if lent and (tern.now() - lent.at > 500 or not (typing and cx.session:pane(typing))) then
		lent = nil
	end
	if lent and typing then
		-- The chat keeps the keys in its own tab too, for when one goes there.
		local chat = if lent.tab ~= cx.session:tab_of(typing) then chat_in(cx, lent.tab) else nil
		local layout = chat and cx.session:layout(lent.tab)
		if chat and layout and layout.focus ~= chat then
			cx.layout:focus(chat)
			cx.layout:focus(typing)
		elseif focused ~= typing then
			cx.layout:focus(typing)
		end
	elseif focused and is_strip(focused) and not tern.kv.get("technical") then
		-- Nothing can be typed in the row of file tabs.
		local tab = cx.session:tab_of(focused)
		local known = typing and cx.session:pane(typing)
		local to = if known and known.tab == tab and not known.parked then typing else chat_in(cx, tab)
		if to then
			cx.layout:focus(to)
			typing = to
		end
	else
		typing = focused
	end
end
tern.timer(0, function(cx)
	typing = cx.session:focused()
end)
for _, event in { "focus", "pane_created" } do
	tern.on(event, function(_ev, cx)
		settle(cx)
	end)
end

tern.on("focus", function(_ev, cx)
	remember(cx)
end)

local function forget(name: string)
	local kept = {}
	for _, project in tern.kv.get("opened") or {} do
		if project.name ~= name then
			table.insert(kept, project)
		end
	end
	tern.kv.set("opened", kept)
end

local function resume(cx, chat): number?
	-- PowerShell and cmd both take double quotes, which no Windows path can hold.
	local file = if windows then `"{chat.path}"` else `'{string.gsub(chat.path, "'", "'\\''")}'`
	return cx.layout:new_tab({ cwd = chat.cwd, command = `omp --resume {file}` })
end

-- A new project starts with an empty chat, whose place this one takes.
local function resume_in_new(cx, name: string, chat)
	local session = cx.sessions:create({ name = name, cwd = chat.cwd })
	local pane = resume(cx, chat)
	for _, tab in cx.session:tabs() do
		if pane and tab.session == session.id and tab.pane ~= pane then
			cx.layout:close(tab.pane)
		end
	end
end

local home = tern.getenv(if windows then "USERPROFILE" else "HOME")

-- Opens a chat in the project whose folder it ran in or, failing that, the nearest folder
-- above; the current project goes first, then the open ones.
local function resume_in_its_project(cx, chat)
	local kept = remember(cx)
	local sessions = {}
	for _, session in cx.sessions:list() do
		sessions[session.id] = session
	end
	local best, best_score = nil, 0
	for _, project in kept do
		local session = sessions[project.id]
		for _, dir in project.dirs do
			local above = `{dir}{if windows then "\\" else "/"}`
			if chat.cwd == dir or (dir ~= home and string.sub(chat.cwd, 1, #above) == above) then
				local score = #dir * 3 + (if not session then 0 elseif session.current then 2 else 1)
				if score > best_score then
					best, best_score = project, score
				end
			end
		end
	end
	if best and sessions[best.id] then
		cx.sessions:switch(best.id)
		resume(cx, chat)
	else
		resume_in_new(cx, if best then best.name else string.match(chat.cwd, "([^/\\]+)[/\\]*$") or chat.cwd, chat)
	end
end

local function pick(cx, placeholder: string, icon: string, items, action: string?)
	cx:pick({ placeholder = placeholder, icon = icon, action = action or t("projects.open_key"), items = items }):next(function(item, _err, cx)
		if item and cx then
			item.run(cx)
		end
	end)
end

type Amount = { find: string, bad: string, min: number, max: number, icon: string }

local function ask_amount(cx, opts: Amount, done)
	cx:prompt({ placeholder = opts.find, icon = opts.icon, action = t("closing.key") }):next(function(typed, _err, cx)
		if not typed or not cx then
			return
		end
		local amount = tonumber(string.match(typed, "^%s*(%d+)%s*$"))
		if amount and amount >= opts.min and amount <= opts.max then
			done(cx, amount)
		else
			cx:toast("error", opts.bad)
		end
	end)
end

-- Asks after how long something should happen on its own: never, one of some choices, or
-- another amount. `set` gets nil for never.
local function choose_after(cx, opts: {
	find: string, now: number?, choices: { number }, label: (number) -> string, other: string, amount: Amount, set: (any, number?) -> (),
})
	local function choice(label: string, amount: number?)
		return {
			label = label,
			current = opts.now == amount,
			run = function(cx)
				opts.set(cx, amount)
			end,
		}
	end
	local choices = table.clone(opts.choices)
	if opts.now and not table.find(choices, opts.now) then
		table.insert(choices, opts.now)
		table.sort(choices)
	end
	local items = { choice(t("closing.never"), nil) }
	for _, amount in choices do
		table.insert(items, choice(opts.label(amount), amount))
	end
	table.insert(items, {
		label = opts.other,
		run = function(cx)
			ask_amount(cx, opts.amount, opts.set)
		end,
	})
	pick(cx, opts.find, opts.amount.icon, items, t("closing.key"))
end

local function find_chat(cx)
	ask(cx, { op = "chats" }, function(found, cx)
		if #found.chats == 0 then
			cx:toast("info", t("chats.none"))
			return
		end
		local open = {}
		for _, agent in cx.agents:list() do
			if agent.omp_session_file then
				open[agent.omp_session_file] = agent.pane
			end
		end
		local items = {}
		for _, chat in found.chats do
			local pane = open[chat.path]
			local detail = if pane then t("chats.open") else tern.i18n.ago(chat.at, { form = "prose", now = found.now })
			table.insert(items, {
				label = chat.title,
				detail = `{string.match(chat.cwd, "([^/\\]+)[/\\]*$") or chat.cwd} · {detail}`,
				icon = "message",
				run = function(cx)
					if pane then
						cx.layout:focus(pane)
					else
						resume_in_its_project(cx, chat)
					end
				end,
			})
		end
		pick(cx, t("chats.find"), "message", items)
	end)
end

local function page_pane(cx): number?
	local over = page_over(cx)
	return over and over.page
end

local function close_page(cx)
	local over, focused = page_over(cx), cx.session:focused()
	tern.kv.set("page_over", nil)
	if over then
		if focused == over.page and over.back and cx.session:pane(over.back) then
			cx.layout:focus(over.back)
		end
		cx.layout:close(over.page)
	end
end

-- The chats a project had open that can still be opened.
local function chats_had(project: Project): { Chat }
	local chats = {}
	for _, chat in project.chats or {} do
		if tern.fs.exists(chat.path) then
			table.insert(chats, chat)
		end
	end
	return chats
end

-- Says to the page what only the window knows: what is open. `view` also takes it there. One
-- just started asks for it by its own `page`, as Tern may not know of it yet.
local function tell_page(cx, view: string?, page: number?)
	local pane = page or page_pane(cx)
	if not pane then
		return
	end
	local kept, by_id = remember(cx), {}
	for _, session in cx.sessions:list() do
		by_id[session.id] = session
	end
	local projects = {}
	for _, project in kept do
		table.insert(projects, {
			name = project.name,
			dirs = project.dirs,
			open = by_id[project.id] ~= nil,
			had = #chats_had(project),
		})
	end
	local open = {}
	for _, agent in cx.agents:list() do
		if agent.omp_session_file then
			open[agent.omp_session_file] = agent.state
		end
	end
	local hosts = {}
	for _, host in cx.hosts:list() do
		if host.kind ~= "local" then
			local sessions = {}
			for _, session in by_id do
				if session.host == host.id then
					table.insert(sessions, { id = session.id, name = session.name })
				end
			end
			table.insert(hosts, { name = host.name, connected = host.state == "connected", sessions = sessions })
		end
	end
	ask(cx, { op = "page", pane = pane, view = view, projects = projects, open = open, hosts = hosts }, function() end)
end

-- Draws the sidebar anew; it is further down.
local refresh_list

local function open_page(cx, view: string)
	local focused = cx.session:focused()
	local here = focused and cx.session:tab_of(focused)
	local page = page_pane(cx)
	if not page or cx.session:tab_of(page) ~= here then
		close_page(cx)
		page = cx:new_block("simple-ui.page", { view }, "tab")
		tern.kv.set("page_over", page and { page = page, view = view, page_tab = cx.session:tab_of(page), tab = here, back = focused })
	else
		local over = page_over(cx)
		over.view = view
		tern.kv.set("page_over", over)
		tell_page(cx, view)
	end
	if page then
		cx.layout:focus(page)
	end
	refresh_list(cx)
end

-- What a button does: the page it opened closes on pressing it again.
local function toggle_page(cx, view: string)
	local over, focused = page_over(cx), cx.session:focused()
	if over and focused and over.view == view and cx.session:tab_of(over.page) == cx.session:tab_of(focused) then
		close_page(cx)
	else
		open_page(cx, view)
	end
end

local function unescape(text: string): string
	return (string.gsub(text, "%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end))
end

local function open_session(cx, name: string)
	for _, session in cx.sessions:list() do
		if session.name == name then
			return session
		end
	end
	return nil
end

local page_acts = {}

function page_acts.ready(cx, page: string)
	tell_page(cx, nil, tonumber(page))
end

function page_acts.create(cx)
	new_project(cx)
end

function page_acts.chat(cx, path: string, cwd: string, project: string)
	close_page(cx)
	for _, agent in cx.agents:list() do
		if agent.omp_session_file == path then
			cx.layout:focus(agent.pane)
			return
		end
	end
	local chat = { path = path, cwd = cwd }
	local session = open_session(cx, project)
	if session then
		cx.sessions:switch(session.id)
		resume(cx, chat)
	elseif project ~= "" then
		resume_in_new(cx, project, chat)
	else
		resume_in_its_project(cx, chat)
	end
end

-- The chat in use, or the one beside the file in use.
local function chat_here(cx)
	local focused, here = cx.session:focused(), tab_here(cx)
	local beside = nil
	for _, agent in cx.agents:list() do
		if agent.state ~= "exited" then
			if agent.pane == focused then
				return agent
			elseif here and cx.session:tab_of(agent.pane) == here then
				beside = agent
			end
		end
	end
	return beside
end

-- Opens an empty chat in `dir` or, without one, in the folder of the chat in use. Tern's own
-- command can't be told where, and picks another folder when that chat sleeps.
local function new_chat(cx, dir: string?)
	if not dir then
		local chat, session = chat_here(cx), cx.sessions:current()
		local dirs = {}
		for _, project in remember(cx) do
			if project.id == session.id then
				dirs = project.dirs
			end
		end
		dir = lasting(dirs, chat and chat.cwd)[1]
	end
	cx.layout:new_tab({ cwd = dir, command = "omp" })
end

function page_acts.new(cx, project: string, dir: string)
	close_page(cx)
	local session = open_session(cx, project)
	if project == "" or session then
		if session then
			cx.sessions:switch(session.id)
		end
		new_chat(cx, if dir ~= "" then dir else nil)
	else
		cx.sessions:create({ name = project, cwd = dir })
	end
end

function page_acts.restore(cx, name: string)
	close_page(cx)
	for _, project in remember(cx) do
		if project.name == name then
			for i, chat in chats_had(project) do
				if i == 1 then
					resume_in_new(cx, name, chat)
				else
					resume(cx, chat)
				end
			end
		end
	end
end

-- Says so and returns true when a chat of this session is at work or waiting for an answer.
local function warn_busy(cx, session: number): boolean
	local tabs = {}
	for _, tab in cx.session:tabs() do
		tabs[tab.id] = tab.session == session
	end
	for _, agent in cx.agents:list() do
		local tab = cx.session:tab_of(agent.pane)
		if tab and tabs[tab] and agent.state ~= "idle" and agent.state ~= "exited" then
			cx:toast("warn", t("page.busy"), t("page.busy_hint"))
			return true
		end
	end
	return false
end

function page_acts.close(cx, name: string)
	local session = open_session(cx, name)
	if not session or warn_busy(cx, session.id) then
		return
	end
	pick(cx, t("page.close_sure", { name = name }), "folder", {
		{
			label = t("page.close_project"),
			detail = t("page.close_hint"),
			icon = "x",
			run = function(cx)
				-- One may have started while this was asked.
				if warn_busy(cx, session.id) then
					return
				end
				remember(cx)
				cx.sessions:close(session.id)
				tell_page(cx)
			end,
		},
	}, t("closing.now_key"))
end

function page_acts.forget(cx, name: string)
	forget(name)
	tell_page(cx, "projects")
end

function page_acts.instructions(cx, dir: string)
	close_page(cx)
	ask(cx, { op = "instructions", dir = dir }, function(file, cx)
		cx:open(file.path)
	end)
end

-- Asks for a change to the rules, then shows it, naming the projects it couldn't reach.
local function change_rules(cx, message, title: string?, hint: string?)
	ask(cx, message, function(answer, cx)
		if answer.missed then
			cx:toast("warn", t("rules.missed", { names = answer.missed }), t("rules.missed_hint"))
		elseif title then
			cx:toast("info", title, hint)
		end
		tell_page(cx)
	end)
end

-- `places` are where a rule can go; `message` saves or moves one there.
local function place_rule(cx, places, message, find: string?)
	local items = {}
	for _, place in places do
		table.insert(items, {
			label = place.label,
			current = place.current,
			run = function(cx)
				message.folder = place.folder
				change_rules(cx, message, t("rules.saved"), t("rules.saved_hint"))
			end,
		})
	end
	pick(cx, find or t("rules.where"), "folder", items, t("rules.save_key"))
end

-- Asks for a rule's text and the words it is for and, for a new one, where it applies.
local function write_rule(cx, dir: string, found)
	local rule = found.rule
	cx:prompt({ value = rule and rule.text, placeholder = t("rules.text"), icon = "pencil", action = t("projects.name_key") })
		:next(function(typed, _err, cx)
			local text = typed and string.match(typed, "^%s*(.-)%s*$")
			if not cx or not text or text == "" then
				return
			end
			cx:prompt({ value = rule and rule.words, placeholder = t("rules.words"), icon = "pencil", action = t("projects.name_key") })
				:next(function(words, _err, cx)
					if not cx or not words then
						return
					end
					local message = { op = "rule_save", dir = dir, path = rule and rule.path, text = text, words = words }
					if rule then
						change_rules(cx, message, t("rules.saved"), t("rules.saved_hint"))
					else
						place_rule(cx, found.places, message)
					end
				end)
		end)
end

local function join_group(cx, dir: string, id: string, adds: boolean)
	change_rules(cx, { op = "rule_group_join", dir = dir, id = id, adds = adds }, t(if adds then "rules.now_adds" else "rules.now_uses"), t("rules.saved_hint"))
end

function page_acts.rule(cx, dir: string, path: string?)
	ask(cx, { op = "rule", dir = dir, path = path }, function(found, cx)
		local rule = found.rule
		if not rule then
			write_rule(cx, dir, found)
			return
		end
		local group = rule.group
		if group and group.locked then
			pick(cx, t("rules.locked", { name = group.name }), "folder", {
				{
					label = t("rules.unlock"),
					detail = t("rules.unlock_hint"),
					icon = "pencil",
					run = function(cx)
						join_group(cx, dir, group.id, true)
					end,
				},
			}, t("closing.key"))
			return
		end
		-- What is done to a group's rule is done for all that use it.
		local others = if group and group.others > 0 then { count = group.others } else nil
		pick(cx, rule.title, "pencil", {
			{
				label = t("rules.change"),
				detail = others and t("rules.others", others),
				icon = "pencil",
				run = function(cx)
					if rule.simple then
						write_rule(cx, dir, found)
					else
						page_acts.file(cx, rule.path)
					end
				end,
			},
			{
				label = t("rules.move"),
				detail = rule.where,
				icon = "folder",
				run = function(cx)
					place_rule(cx, found.places, { op = "rule_move", dir = dir, path = rule.path }, others and t("rules.where_shared", others))
				end,
			},
			{
				label = t("rules.remove"),
				detail = others and t("rules.others_remove", others),
				icon = "x",
				run = function(cx)
					change_rules(cx, { op = "rule_remove", dir = dir, path = rule.path })
				end,
			},
		}, t("closing.key"))
	end)
end

local function ask_group_name(cx, name: string?, done)
	cx:prompt({ value = name, placeholder = t("rules.group_name"), icon = "folder", action = t("rules.save_key") }):next(function(typed, _err, cx)
		local text = typed and string.match(typed, "^%s*(.-)%s*$")
		if cx and text and text ~= "" and text ~= name then
			done(cx, text)
		end
	end)
end

-- The groups of rules this project could use, and a new one.
function page_acts.groups(cx, dir: string)
	ask(cx, { op = "rule_groups", dir = dir }, function(found, cx)
		local items = {}
		for _, group in found.groups do
			table.insert(items, {
				label = group.name,
				detail = t("rules.group_size", { rules = group.rules, projects = group.projects }),
				icon = "folder",
				run = function(cx)
					pick(cx, t("rules.join", { name = group.name }), "folder", {
						{
							label = t("rules.only_use"),
							detail = t("rules.only_use_hint"),
							icon = "eye",
							run = function(cx)
								join_group(cx, dir, group.id, false)
							end,
						},
						{
							label = t("rules.use_and_add"),
							detail = t("rules.use_and_add_hint"),
							icon = "pencil",
							run = function(cx)
								join_group(cx, dir, group.id, true)
							end,
						},
					}, t("closing.key"))
				end,
			})
		end
		table.insert(items, {
			label = t("rules.group_new"),
			detail = t("rules.group_new_hint"),
			icon = "plus",
			run = function(cx)
				ask_group_name(cx, nil, function(cx, name)
					change_rules(cx, { op = "rule_group_create", dir = dir, name = name }, t("rules.group_made", { name = name }), t("rules.group_made_hint"))
				end)
			end,
		})
		pick(cx, t(if #items > 1 then "rules.which_group" else "rules.no_groups"), "folder", items, t("closing.key"))
	end)
end

local function remove_group(cx, dir: string, group)
	pick(cx, t("rules.group_remove_sure", { name = group.name }), "x", {
		{ label = t("rules.group_remove_no"), icon = "folder", run = function() end },
		{
			label = t("rules.group_remove_yes"),
			detail = t("rules.group_remove_hint", { count = group.others }),
			icon = "x",
			run = function(cx)
				change_rules(cx, { op = "rule_group_remove", dir = dir, id = group.id }, t("rules.group_removed"))
			end,
		},
	}, t("closing.key"))
end

function page_acts.group(cx, dir: string, id: string)
	ask(cx, { op = "rule_group", dir = dir, id = id }, function(group, cx)
		local items = {
			{
				label = t(if group.adds then "rules.only_use" else "rules.unlock"),
				detail = t(if group.adds then "rules.only_use_hint" else "rules.unlock_hint"),
				icon = if group.adds then "eye" else "pencil",
				run = function(cx)
					join_group(cx, dir, id, not group.adds)
				end,
			},
			{
				label = t("rules.leave"),
				detail = t("rules.leave_hint"),
				icon = "export",
				run = function(cx)
					change_rules(cx, { op = "rule_group_leave", dir = dir, id = id }, t("rules.left", { name = group.name }))
				end,
			},
		}
		-- One that only uses it leaves it as it is for the others.
		if group.adds then
			table.insert(items, 1, {
				label = t("rules.rename"),
				icon = "pencil",
				run = function(cx)
					ask_group_name(cx, group.name, function(cx, name)
						change_rules(cx, { op = "rule_group_rename", dir = dir, id = id, name = name })
					end)
				end,
			})
			table.insert(items, {
				label = t("rules.group_remove"),
				detail = t("rules.group_remove_hint", { count = group.others }),
				icon = "x",
				run = function(cx)
					remove_group(cx, dir, group)
				end,
			})
		end
		pick(cx, t("rules.group_menu", { name = group.name }), "folder", items, t("closing.key"))
	end)
end

function page_acts.file(cx, path: string)
	close_page(cx)
	cx:open(path)
end

function page_acts.session(cx, id: string)
	close_page(cx)
	cx.sessions:switch(tonumber(id))
end

tern.command({
	id = "projects",
	title = t("projects.title"),
	description = t("projects.tooltip"),
	icon = "folder",
	run = function(cx)
		toggle_page(cx, "projects")
	end,
})
tern.command({
	id = "chats",
	title = t("page.all_chats"),
	icon = "message",
	run = function(cx)
		toggle_page(cx, "chats")
	end,
})
tern.command({ id = "find_chat", title = t("sidebar.search"), description = t("chats.find"), icon = "search", run = find_chat })
tern.command({ id = "new_project", title = t("projects.new"), icon = "plus", run = new_project })

tern.command({
	id = "new_chat",
	title = t("sidebar.new_chat"),
	icon = "plus",
	run = function(cx)
		new_chat(cx)
	end,
})

-- These widgets are drawn in the sidebar by simple.css. New chat stands in for
-- Tern's own + button, which turns into Terminal, Git and others under the pointer;
-- that one is back while technical options show.
tern.chrome.widget("new-chat", {
	name = t("sidebar.new_chat"),
	icon = "plus",
	render = function(_pane)
		return { text = t("sidebar.new_chat"), title = t("sidebar.new_chat"), command = "plugin.simple-ui.new_chat" }
	end,
})

tern.chrome.widget("search", {
	name = t("sidebar.search"),
	icon = "search",
	render = function(_pane)
		return { text = t("sidebar.search"), title = t("chats.find"), command = "plugin.simple-ui.find_chat" }
	end,
})

tern.chrome.widget("hide", {
	name = t("sidebar.hide"),
	icon = "sidebar",
	render = function(_pane)
		return { text = t("sidebar.hide"), title = t("sidebar.hide"), command = "toggle_sidebar" }
	end,
})

-- The heading of the chats in the sidebar, with how to show them, and the way to all of them.
tern.chrome.widget("chats", {
	name = t("page.chats"),
	description = t("list.title"),
	icon = "message",
	render = function(_pane)
		return { text = t("page.chats"), title = t("list.title"), command = "plugin.simple-ui.list" }
	end,
})

tern.chrome.widget("see-all", {
	name = t("list.see_all"),
	description = t("page.all_chats"),
	icon = "message",
	render = function(_pane)
		return { text = t("list.see_all"), title = t("page.all_chats"), command = "plugin.simple-ui.chats" }
	end,
})

tern.chrome.widget("projects", {
	name = t("projects.title"),
	description = t("projects.tooltip"),
	icon = "folder",
	render = function(_pane)
		return { text = t("projects.title"), title = t("projects.tooltip"), command = "plugin.simple-ui.projects" }
	end,
})

tern.chrome.widget("carly", {
	name = "Carly",
	description = t("carly.tooltip"),
	icon = "sparkle",
	render = function(_pane)
		return { text = "Carly", title = t("carly.tooltip"), command = "carly" }
	end,
})

-- Memory. Each open chat keeps a few hundred MB, so one left alone for a while sleeps:
-- its program stops, what it says stays on screen, and typing in it wakes it.
local SLEEP_MINUTES = 60
-- "Free up memory" is asked for, so it waits less, but spares the chats just used.
local FREE_MINUTES = 5
local low = false

-- How long a chat is left alone before it sleeps, or nil for never.
local function sleep_minutes(): number?
	local kept = tern.kv.get("sleep_chats")
	if kept == false then
		return nil
	end
	return if type(kept) == "number" then kept else SLEEP_MINUTES
end

local function duration(minutes: number): string
	return if minutes % 60 == 0 then t("memory.hours", { count = minutes // 60 }) else t("memory.minutes", { count = minutes })
end

local function sleeping_now(): string
	local minutes = sleep_minutes()
	return if minutes then t("memory.after", { time = duration(minutes) }) else t("closing.never")
end

-- When each chat was last on screen. Tern counts a chat's quiet time from its last output,
-- so without this one read for an hour would sleep as soon as it's left.
local seen = {}

local function mark_seen(cx)
	local here = tab_here(cx)
	for _, agent in cx.agents:list() do
		if agent.focused or (here and cx.session:tab_of(agent.pane) == here) then
			seen[agent.pane] = tern.now()
		end
	end
end
tern.on("focus", function(_ev, cx)
	mark_seen(cx)
end)

-- Offers the host half every idle chat that isn't on screen; it checks the rest.
local function sleep_chats(cx, minutes: number, done)
	local here = tab_here(cx)
	local idle = {}
	local before = tern.now() - minutes * 60000
	for _, agent in cx.agents:list() do
		local rested = (seen[agent.pane] or 0) <= before
		if agent.state == "idle" and rested and not agent.focused and cx.session:tab_of(agent.pane) ~= here and agent.pid then
			table.insert(idle, { pane = agent.pane, pid = agent.pid })
		end
	end
	ask(cx, { op = "sleep", chats = idle, quiet_ms = minutes * 60000 }, done)
end

local function check_memory(cx)
	ask(cx, { op = "memory" }, function(memory, cx)
		local was = low
		low = memory.low or (low and memory.tight) or false
		if low ~= was then
			tern.chrome.refresh()
			if low then
				cx:toast("warn", t("memory.low"), t("memory.low_hint"))
			end
		end
	end)
end

-- What has been used of each provider's limits, a widget for each, in place of Tern's own: a
-- plugin can't add to their cards, and these also show the saved resets and spend them.
type Limit = { id: string, label: string, window: string?, hours: number?, model: string?, used: number, at: number? }
type Reset = { clears: { string }, at: number?, target: string? }
type Account = { provider: string, who: string?, plan: string?, read: number, limits: { Limit }, resets: { Reset }? }
local usage: { accounts: { Account }, busy: boolean?, read: number?, asking: string?, spending: string? } = { accounts = {} }

-- The names people know them by; others go by omp's id for them, "ollama-cloud" as Ollama Cloud.
local PROVIDERS = {
	anthropic = "Claude",
	["openai-codex"] = "Codex",
	openai = "OpenAI",
	["github-copilot"] = "Copilot",
	["google-gemini-cli"] = "Gemini",
	["google-antigravity"] = "Antigravity",
	["opencode-go"] = "OpenCode Go",
	["opencode-zen"] = "OpenCode Zen",
	openrouter = "OpenRouter",
	xai = "Grok",
	zai = "Z.ai",
}

local function provider_name(id: string): string
	return PROVIDERS[id]
		or string.gsub(string.gsub(id, "%-", " "), "%f[%a]%a", string.upper)
end

local function accounts_of(provider: string): { Account }
	local accounts = {}
	for _, account in usage.accounts do
		if account.provider == provider then
			table.insert(accounts, account)
		end
	end
	return accounts
end

local register_usage
-- Widget ids to providers: an id takes only some characters, and 32 of them.
local usage_widgets: { [string]: string } = {}

local function usage_widget(provider: string): string
	return string.sub("usage-" .. string.gsub(string.lower(provider), "[^%w]", "-"), 1, 32)
end

local function read_usage(cx, fresh: boolean?)
	if usage.busy then
		return
	end
	usage.busy, usage.read = true, tern.now()
	cx.hosts:send("local", { op = "usage", fresh = fresh }):next(function(answer, err, cx)
		usage.busy = false
		local problem = err or answer.error
		if not problem then
			usage.accounts = answer.accounts
			register_usage()
			tern.chrome.refresh()
			return
		end
		-- Tried again on the next tick, as when Tern has just started.
		usage.read = nil
		if fresh and cx then
			cx:toast("error", t("usage.title"), problem)
		end
		tern.chrome.refresh()
	end)
end

local function usage_placed(cx): boolean
	for _, widget in cx.settings:get("widgets") do
		if string.sub(widget.id, 1, 16) == "simple-ui/usage-" then
			return true
		end
	end
	return false
end

-- A moment in this computer's time zone: "today 15:00", "Fri 25 Dec 8:59".
local function moment(at: number): string
	local date = os.date("*t", at)
	local time = string.format("%d:%02d", date.hour, date.min)
	for day, key in { [0] = "usage.today", [1] = "usage.tomorrow" } do
		local then_ = os.date("*t", os.time() + day * 86400)
		if then_.year == date.year and then_.yday == date.yday then
			return t(key, { time = time })
		end
	end
	return t("usage.date", {
		weekday = string.split(t("usage.weekdays"), " ")[date.wday],
		day = date.day,
		month = string.split(t("usage.months"), " ")[date.month],
		time = time,
	})
end

-- "7d Fable", for the bar. One without a window goes by omp's own name for it.
local function limit_name(limit: Limit): string
	if not limit.window then
		return limit.label
	end
	return if limit.model then `{limit.window} {limit.model}` else limit.window
end

-- The same limit in full, for the card: "7-day Fable limit".
local function limit_title(limit: Limit): string
	local hours = limit.hours
	if not hours then
		return limit.label
	end
	local window = if hours % 24 == 0 then t("usage.days", { count = hours // 24 }) else t("usage.hours", { count = hours })
	return if limit.model then t("usage.limit_model", { window = window, model = limit.model }) else t("usage.limit", { window = window })
end

-- What a reset does to the limits on the card; it may also clear some that aren't shown there.
local function clears_text(account: Account, reset: Reset): string
	if #reset.clears == 0 then
		return t("usage.clears_some")
	end
	local cleared = {}
	for _, limit in account.limits do
		if table.find(reset.clears, limit.id) then
			table.insert(cleared, limit_title(limit))
		end
	end
	if #cleared == #account.limits then
		return t("usage.clears_all")
	end
	return t("usage.clears", { limits = tern.i18n.list(cleared) })
end

-- "3d15h", as Tern writes what is left of a limit's window.
local function left(at: number): string
	local minutes = math.max(0, math.ceil((at - os.time()) / 60))
	local hours = minutes // 60
	if hours >= 24 then
		return `{hours // 24}d{hours % 24}h`
	end
	return if hours > 0 then `{hours}h{minutes % 60}m` else `{minutes}m`
end

-- The rows' ids are what simple.css lays them out by, as Tern's own card is.
local function usage_card(accounts: { Account })
	local card = {}
	for i, account in accounts do
		local who = {}
		table.insert(who, account.who)
		table.insert(who, account.plan)
		table.insert(card, {
			id = `who-{i}`,
			heading = i > 1,
			text = if #who > 0 then table.concat(who, " · ") else provider_name(account.provider),
		})
		table.insert(card, {
			id = `read-{i}`,
			text = if usage.busy
				then t("usage.reading")
				else t("usage.read", { ago = tern.i18n.ago(account.read, { form = "prose", now = os.time() }) }),
			actions = { { id = "refresh", label = t("usage.refresh") } },
		})
		table.insert(card, { heading = true, text = t("usage.limits") })
		for n, limit in account.limits do
			table.insert(card, {
				id = `limit-{i}-{n}`,
				label = limit_title(limit),
				text = t("usage.used", { percent = tern.i18n.number(limit.used, { percent = true }) }),
				meter = limit.used,
				tone = if limit.used >= 0.9 then "error" elseif limit.used >= 0.75 then "warn" else nil,
			})
			if limit.used == 0 then
				table.insert(card, { id = `renews-{i}-{n}`, text = t("usage.unused") })
			elseif limit.at then
				table.insert(card, { id = `renews-{i}-{n}`, text = t("usage.renews", { moment = moment(limit.at), left = left(limit.at) }) })
			end
		end
		-- Nothing about resets for a provider that has none to give.
		local resets = account.resets
		if not resets then
			continue
		end
		table.insert(card, { heading = true, text = t("usage.resets"), label = tostring(#resets) })
		for n, reset in resets do
			local id = `reset-{i}-{n}`
			local asking = reset.target and usage.asking == reset.target
			local spending = reset.target and usage.spending == reset.target
			local actions = nil
			if asking then
				actions = { { id = "yes", label = t("usage.yes") }, { id = "no", label = t("usage.no") } }
			elseif reset.target and not usage.spending then
				actions = { { id = "use", label = t("usage.use") } }
			end
			table.insert(card, {
				id = id,
				text = if spending
					then t("usage.spending")
					elseif asking then t("usage.sure")
					else clears_text(account, reset),
				actions = actions,
			})
			if reset.at then
				table.insert(card, { id = `expires-{i}-{n}`, text = t("usage.expires", { moment = moment(reset.at) }) })
			end
		end
		if #resets == 0 then
			table.insert(card, { id = `expires-{i}-0`, text = t("usage.no_resets") })
		end
	end
	return card
end

local function render_usage(provider: string)
	local accounts = accounts_of(provider)
	local account = accounts[1]
	if not account then
		return nil
	end
	local parts, fullest = {}, 0
	for _, limit in account.limits do
		fullest = math.max(fullest, limit.used)
		table.insert(parts, `{limit_name(limit)} {tern.i18n.number(limit.used, { percent = true })}`)
	end
	if account.resets and #account.resets > 0 then
		table.insert(parts, t("usage.saved", { count = #account.resets }))
	end
	return { text = table.concat(parts, "  ·  "), value = fullest, card = usage_card(accounts) }
end

-- A widget for each provider that has reported limits. They are kept, so that one in the bar is
-- there as soon as Tern starts, before its limits are read.
function register_usage()
	local providers = tern.kv.get("usage_providers") or {}
	local known = #providers
	for _, account in usage.accounts do
		if not table.find(providers, account.provider) then
			table.insert(providers, account.provider)
		end
	end
	if #providers > known then
		tern.kv.set("usage_providers", providers)
	end
	for _, provider in providers do
		local id = usage_widget(provider)
		if not usage_widgets[id] then
			usage_widgets[id] = provider
			local function register(icon: string)
				tern.chrome.widget(id, {
					name = provider_name(provider),
					description = t("usage.description"),
					icon = icon,
					styles = { "bar", "text" },
					render = function(_pane)
						return render_usage(provider)
					end,
				})
			end
			-- Tern has no logo for some, and refuses the name.
			if not pcall(register, `provider:{provider}`) then
				register("gauge")
			end
		end
	end
end
register_usage()

local function spend_reset(cx, target: string)
	usage.asking, usage.spending = nil, target
	cx.hosts:send("local", { op = "spend_reset", target = target }):next(function(answer, err, cx)
		usage.spending = nil
		if not cx then
			return
		end
		local problem = err or answer.error
		if problem then
			cx:toast("error", t("usage.not_spent"), problem)
		else
			cx:toast("success", t("usage.spent"))
		end
		-- Even after an error, only a new look tells whether it was spent.
		read_usage(cx, true)
	end)
end

tern.on("widget_action", function(ev, cx)
	local provider = usage_widgets[ev.widget]
	if not provider then
		return false
	end
	if ev.act == "refresh" then
		read_usage(cx, true)
	elseif ev.act == "no" then
		usage.asking = nil
	else
		local i, n = string.match(ev.row, "^reset%-(%d+)%-(%d+)")
		local account = accounts_of(provider)[tonumber(i)]
		local reset = account and account.resets and account.resets[tonumber(n)]
		if reset and reset.target and not usage.spending then
			if ev.act == "use" then
				usage.asking = reset.target
			elseif usage.asking == reset.target then
				spend_reset(cx, reset.target)
			end
		end
	end
	tern.chrome.refresh()
	return true
end)

local ticks = 0
local function tick(cx)
	mark_seen(cx)
	remember(cx)
	-- Read once even with none in the bar, to know which there are to choose from.
	if usage_placed(cx) or not tern.kv.get("usage_providers") then
		if not usage.read or tern.now() - usage.read >= 5 * 60000 then
			read_usage(cx)
		end
		-- How long ago it was read, and today and tomorrow, move on.
		tern.chrome.refresh()
	end
	if not tern.kv.get("technical") then
		check_memory(cx)
		local minutes = sleep_minutes()
		if ticks % 5 == 0 and minutes then
			sleep_chats(cx, minutes, function() end)
		end
	end
	ticks += 1
	tern.timer(60000, tick)
end
tern.timer(5000, tick)

tern.chrome.widget("memory", {
	name = t("memory.free"),
	description = t("memory.low"),
	icon = "memory",
	render = function(_pane)
		if not low then
			return nil
		end
		return { text = t("memory.free"), title = t("memory.low"), tone = "warn", command = "plugin.simple-ui.free_memory" }
	end,
})

tern.command({
	id = "free_memory",
	title = t("memory.free"),
	description = t("memory.free_hint"),
	icon = "moon",
	run = function(cx)
		sleep_chats(cx, FREE_MINUTES, function(answer, cx)
			if answer.slept == 0 then
				cx:toast("info", t("memory.none"), t("memory.none_hint"))
			else
				cx:toast("success", t("memory.slept", { count = answer.slept }), t("memory.slept_hint"))
			end
			tern.timer(5000, check_memory)
		end)
	end,
})

local function choose_sleeping(cx)
	choose_after(cx, {
		find = t("memory.find"),
		now = sleep_minutes(),
		choices = { 15, 30, 60, 180 },
		label = function(minutes)
			return t("memory.after", { time = duration(minutes) })
		end,
		other = t("memory.other"),
		amount = { find = t("memory.other_find"), bad = t("memory.bad"), min = 5, max = 1440, icon = "moon" },
		set = function(cx, minutes)
			tern.kv.set("sleep_chats", minutes or false)
			cx:toast("info", if minutes then t("memory.auto_on", { time = duration(minutes) }) else t("memory.auto_off"))
		end,
	})
end

tern.command({
	id = "sleep_chats",
	title = t("memory.auto"),
	description = t("memory.auto_hint"),
	icon = "moon",
	run = choose_sleeping,
})

-- chat.ts puts the menu and the "/" list in the chats. It is kept as new as the plugin where the
-- simple view is used.
local function write_chat_half(cx)
	ask(cx, { op = "chat_half" }, function() end)
end

tern.timer(0, function(cx)
	local widgets, placed = cx.settings:get("widgets"), {}
	for i, widget in widgets do
		placed[widget.id] = i
	end
	local at = placed["simple-ui/new-chat"]
	if not at then
		return
	end
	write_chat_half(cx)
	-- The button to hide the sidebar came later. Who has the others gets it once.
	if not tern.kv.get("given_buttons") and not placed["simple-ui/hide"] then
		table.insert(widgets, at, { id = "simple-ui/hide" })
		cx.settings:set_many({ widgets = widgets })
	end
	tern.kv.set("given_buttons", 1)
	-- So did keeping the message box as it is while a file is in use.
	if not tern.kv.get("given_open_box") then
		cx.settings:set("keep_composer_open", true)
		tern.kv.set("given_open_box", 1)
	end
end)

tern.command({
	id = "simple_view",
	title = t("view.title"),
	description = t("view.description"),
	icon = "sidebar",
	run = function(cx)
		local widgets = cx.settings:get("widgets")
		local placed = {}
		for _, widget in widgets do
			-- Tern's limits of a provider give way to the ones here, where there are any.
			local id = string.match(widget.id, "^usage:(.+)$")
			if id and usage_widgets[usage_widget(id)] then
				widget.id, widget.style = `simple-ui/{usage_widget(id)}`, nil
			end
			placed[widget.id] = true
		end
		write_chat_half(cx)
		for _, id in { "memory", "see-all", "chats", "carly", "projects", "new-chat", "search", "hide" } do
			id = `simple-ui/{id}`
			if not placed[id] then
				table.insert(widgets, 1, { id = id })
			end
		end
		cx.settings:set_many({
			widgets = widgets,
			widgets_hidden = false,
			layout = "Studio",
			tabs = "Vertical",
			new_blocks = "Agent",
			agent_placement = "new_tab",
			tab_activity = true,
			surface_chat = "Reader",
			surface_fold_work = true,
			surface_fold_finished = true,
			-- Thoughts are already behind "Worked for…"; folding them again would nest.
			surface_fold_thinking = false,
			-- The message box doesn't shrink while the file beside it is in use.
			keep_composer_open = true,
			-- Lets chats sleep, but not by Tern's own clock: it also puts a chat nobody has
			-- written in to sleep, and with nothing saved that one can't wake.
			hibernate = { enabled = true, idle_minutes = 0, visible_idle_minutes = 0 },
		})
	end,
})

-- The chat and the file beside it are the only split: asking for another opens a tab.
for _, split in { "split_right", "split_down" } do
	tern.override(split, function(cx)
		if tern.kv.get("technical") then
			return false
		end
		cx:command("new_tab")
		return true
	end)
end

-- What moves, hides or covers the chat, or the buttons beside it. Pressed by accident, there is
-- nothing in sight to undo it with, so it does nothing.
for _, id in
	{
		"zoom",
		"broadcast_input",
		"park_pane",
		"parked_panes",
		"pip",
		"pip_over",
		"pip_stash_all",
		"new_browser_pip",
		"open_url_in_pip",
		"equalize",
		"grow_pane",
		"shrink_pane",
		"size_pane:third",
		"size_pane:half",
		"size_pane:two_thirds",
		"move_pane:left",
		"move_pane:right",
		"move_pane:up",
		"move_pane:down",
		"move_pane_to_tab",
		"move_pane_to_session",
		"move_pane_to_window",
		"peek",
		"peek_next_waiting",
		"mission_control",
		"next_layout",
		"layout:rail",
		"layout:float",
		"layout:tiles",
		"layout:dock",
		"toggle_tab_orientation",
		"toggle_widget_bar",
	}
do
	tern.override(id, function(_cx)
		return not tern.kv.get("technical")
	end)
end

-- Files show in Tern's own viewers, in one place beside the chat, under a strip of tabs
-- (the "tabs" block in host.luau). One viewer shows; the others are parked. A strip's
-- files are kept by its pane id, so a reload finds them again.
local scattered = { default = true, beside = true, below = true, split = true, preview = true, glimpse = true }

local function decode(url: string): string
	local path = unescape(string.sub(url, 8))
	-- A Windows path comes as file:///C:/Users/….
	return if windows then (string.gsub(string.gsub(path, "^/", ""), "/", "\\")) else path
end

-- The file a pane shows, if any. Web pages on disk open in the browser. Tern's file browser
-- counts as the folder it is in, so it gets a tab too and a file opened from it takes its place.
local function file_of(pane): string?
	if pane.floating then
		return nil
	end
	if pane.kind == "files" then
		return pane.cwd
	end
	return pane.path or (if pane.url and string.sub(pane.url, 1, 7) == "file://" then decode(pane.url) else nil)
end

type Group = { strip: number, tab: number, files: { any }, shown: any }

-- Every strip with its files in order, and the panes they were read from.
local function file_groups(cx): ({ Group }, { any })
	local panes = cx.session:panes()
	local by_id = {}
	for _, pane in panes do
		by_id[pane.pane] = pane
	end
	local groups = {}
	for key, ids in tern.kv.get("file_tabs") or {} do
		local strip = by_id[tonumber(key)]
		if strip and strip.tab then
			local group = { strip = strip.pane, tab = strip.tab, files = {}, shown = nil }
			local known = {}
			for _, id in ids do
				local pane = by_id[id]
				if pane and (pane.parked or pane.tab == strip.tab) then
					known[id] = true
					table.insert(group.files, pane)
				end
			end
			-- Those opened beside the chat rather than over the others: the last takes their place,
			-- unless the one there is being read, and the rest wait behind.
			local held, newest, visible = nil, nil, {}
			for _, pane in panes do
				if pane.tab == strip.tab and not pane.parked and file_of(pane) then
					table.insert(visible, pane)
					if known[pane.pane] then
						held = held or pane
					else
						newest = pane
						table.insert(group.files, pane)
					end
				end
			end
			held = held or visible[1]
			group.shown = if held and held.pane ~= typing and newest then newest else held
			if group.shown ~= held then
				cx.layout:move(group.shown.pane, held.pane, "swap", { focus = false })
			end
			for _, pane in visible do
				if pane ~= group.shown then
					cx.layout:park(pane.pane)
				end
			end
			table.insert(groups, group)
		end
	end
	return groups, panes
end

-- Keeps the strip as thin as Tern lets a pane be; simple.css takes it down to a row.
local function thin(cx, group)
	local function walk(node)
		if node.split then
			if node.split == "down" and node[1].pane == group.strip then
				cx.layout:set_ratio(group.tab, node.id, 0.01)
			end
			walk(node[1])
			walk(node[2])
		end
	end
	local layout = cx.session:layout(group.tab)
	if layout then
		walk(layout.root)
	end
end

-- The keys go to it only when they were in another of its files, or `focus` says so.
local function show_file(cx, group, id: number, focus: boolean?)
	for _, file in group.files do
		focus = focus or file.pane == typing
	end
	if group.shown and group.shown.pane ~= id then
		cx.layout:move(id, group.shown.pane, "swap", { focus = false })
	elseif not group.shown then
		cx.layout:move(id, group.strip, "down", { focus = false })
		thin(cx, group)
	end
	if focus then
		cx.layout:focus(id)
	end
end

-- Tern names a tab after the pane in use, and shows an icon for each. A chat keeps its own name
-- and icon while the file beside it is in use.
local chat_names: { [number]: { pane: number, title: string } } = {}
tern.chrome.tab_title(function(tab)
	local chat = chat_names[tab.id]
	return if chat and not tab.name and tab.pane ~= chat.pane then chat.title else nil
end)

-- omp starts a title with a symbol, which Tern shows as the icon instead.
local function without_symbol(title: string): string
	local symbol, rest = string.match(title, "^(" .. utf8.charpattern .. ") (.+)$")
	return if symbol and utf8.codepoint(symbol) >= 0xE000 then rest else title
end

local function name_chats(panes)
	local striped, names = {}, {}
	for _, pane in panes do
		if pane.tab and is_strip(pane.pane) then
			striped[pane.tab] = true
		end
	end
	for _, pane in panes do
		if pane.tab and striped[pane.tab] and not pane.floating and not is_strip(pane.pane) and not file_of(pane) then
			names[pane.tab] = { pane = pane.pane, title = without_symbol(pane.title) }
		end
	end
	if tern.json.encode(names) ~= tern.json.encode(chat_names) then
		chat_names = names
		local css = ""
		for _, chat in names do
			css ..= `#sidebar .tn-dk:has(> [data-pane='{chat.pane}']) > .tn-dk-c:not([data-pane='{chat.pane}']) \{ display: none; \}\n`
				.. `#sidebar .tn-dk > .tn-dk-c[data-pane='{chat.pane}'] \{ left: 13%; top: 13%; width: 74%; height: 74%; transform: none; filter: none; \}\n`
		end
		tern.css("chat_icons", css)
		tern.chrome.refresh()
	end
end

local refresh_tabs
-- What each strip was last told, so it only draws again for a change.
local said = {}

-- A pane closed from outside this window (the command line, another window) has no event,
-- which would leave its tab behind. While files are open, the panes are looked at twice a second.
local watching = false
local watched = ""

local function watch_files(cx)
	watching = next(tern.kv.get("file_tabs") or {}) ~= nil and not tern.kv.get("technical")
	if not watching then
		name_chats({})
		return
	end
	local now, all = {}, cx.session:panes()
	for _, pane in all do
		table.insert(now, `{pane.pane}{if pane.parked then "p" else ""}`)
	end
	local panes = table.concat(now, " ")
	if panes ~= watched then
		watched = panes
		refresh_tabs(cx)
	end
	name_chats(all)
	tern.timer(500, watch_files)
end

-- A viewer alone beside a chat gets a strip. One whose strip was closed gets its files back.
local function add_strip(cx, panes, old)
	for _, pane in panes do
		if file_of(pane) and pane.tab and not pane.parked then
			-- Several can open at once: one shows and the rest wait behind it.
			local others, behind = 0, {}
			for _, other in panes do
				if other.tab == pane.tab and not other.floating and other.pane ~= pane.pane then
					if file_of(other) then
						table.insert(behind, other)
					else
						others += 1
					end
				end
			end
			if others == 1 then
				for _, other in behind do
					cx.layout:park(other.pane)
				end
				local strip = cx.layout:split(pane.pane, "up", { block = "simple-ui.tabs" }, { focus = false })
				if not strip then
					return nil
				end
				local beside = table.move(behind, 1, #behind, 2, { pane })
				local files = {}
				for _, ids in old do
					local ours = false
					for _, file in beside do
						ours = ours or table.find(ids, file.pane) ~= nil
					end
					if ours then
						for _, id in ids do
							for _, other in panes do
								if other.pane == id and (other.parked or table.find(beside, other)) then
									table.insert(files, other)
								end
							end
						end
					end
				end
				for _, file in beside do
					if not table.find(files, file) then
						table.insert(files, file)
					end
				end
				return { strip = strip, tab = pane.tab, files = files, shown = pane }
			end
		end
	end
	return nil
end

function refresh_tabs(cx)
	local old = tern.kv.get("file_tabs") or {}
	if tern.kv.get("technical") then
		-- The strips go, as nothing keeps them up to date here. Files that waited behind another
		-- show in Tern's own pile of parked panes, and `file_tabs` brings the strips back later.
		for key in old do
			local strip = tonumber(key)
			if strip and cx.session:pane(strip) then
				cx.layout:close(strip)
			end
		end
		return
	end
	local groups, panes = file_groups(cx)
	local striped, kept = {}, {}
	for _, group in groups do
		striped[group.tab] = true
	end
	-- Every one that lacks it at once: what waits behind a file left without a strip closes below.
	while true do
		local bare = {}
		for _, pane in panes do
			if not (pane.tab and striped[pane.tab]) then
				table.insert(bare, pane)
			end
		end
		local added = add_strip(cx, bare, old)
		if not added then
			break
		end
		thin(cx, added)
		striped[added.tab] = true
		table.insert(groups, added)
	end
	for _, group in groups do
		if #group.files == 0 then
			cx.layout:close(group.strip)
			continue
		end
		if not group.shown then
			local last = group.files[#group.files]
			show_file(cx, group, last.pane)
			group.shown = last
		end
		local ids, items = {}, {}
		for _, pane in group.files do
			table.insert(ids, pane.pane)
			table.insert(items, { id = tostring(pane.pane), path = file_of(pane) or pane.title, folder = pane.kind == "files" })
		end
		kept[tostring(group.strip)] = ids
		local says = { op = "tabs", strip = group.strip, items = items, active = tostring(group.shown.pane) }
		local text = tern.json.encode(says)
		if said[group.strip] ~= text then
			said[group.strip] = text
			cx.hosts:send("local", says)
		end
	end
	tern.kv.set("file_tabs", kept)
	if next(kept) and not watching then
		watching = true
		tern.timer(500, watch_files)
	end

	-- A chat closed with its strip leaves its other files parked where nothing shows them.
	local by_id = {}
	for _, pane in panes do
		by_id[pane.pane] = pane
	end
	local tabbed = {}
	for _, ids in kept do
		for _, id in ids do
			tabbed[id] = true
		end
	end
	for key, ids in old do
		if not kept[key] and not by_id[tonumber(key)] then
			for _, id in ids do
				if by_id[id] and by_id[id].parked and not tabbed[id] then
					if cx.session:read(id).dirty then
						cx.layout:move_to_new_tab(id)
					else
						cx.layout:close(id)
					end
				end
			end
		end
	end

	-- Moving files about can leave the keys in one.
	if lent then
		settle(cx)
	end
end

-- Files opens Tern's file browser, with its icons, columns and previews, rather than the tree
-- in the sidebar. Again, it closes.
local function toggle_files(cx): boolean
	if tern.kv.get("technical") then
		return false
	end
	-- They go beside the chat, not beside the page.
	local here = tab_here(cx)
	close_page(cx)
	for _, group in file_groups(cx) do
		if group.tab == here then
			for _, file in group.files do
				if file.kind == "files" then
					if group.shown and group.shown.pane == file.pane then
						cx.layout:close(file.pane)
					else
						show_file(cx, group, file.pane, true)
					end
					refresh_tabs(cx)
					return true
				end
			end
		end
	end
	cx:command("new_files_block")
	return true
end
tern.override("files", toggle_files)
tern.override("focus_files", toggle_files)

-- Closes a strip's files, and the strip with them. One with changes yet to be saved stays, and
-- Tern asks about it.
local function close_files(cx, group)
	local unsaved, clean = nil, {}
	for _, file in group.files do
		if cx.session:read(file.pane).dirty then
			unsaved = unsaved or file.pane
		else
			table.insert(clean, file.pane)
		end
	end
	if unsaved then
		show_file(cx, group, unsaved, true)
	end
	for _, id in clean do
		cx.layout:close(id)
	end
	if unsaved then
		cx:command("close_pane")
	end
	refresh_tabs(cx)
end

tern.command({
	id = "close_files",
	title = t("files.close_all_title"),
	icon = "x",
	run = function(cx)
		local focused = cx.session:focused()
		local here = focused and cx.session:tab_of(focused)
		for _, group in file_groups(cx) do
			if group.tab == here then
				close_files(cx, group)
			end
		end
	end,
})

-- The strip's clicks arrive as links: a block has no other way to reach its window.
tern.route.link(function(link, cx)
	local page_act, rest = string.match(link.url, "^simple%-ui://page/(%a+)/?(.*)$")
	if page_act then
		local args = {}
		for _, arg in string.split(rest, "/") do
			table.insert(args, unescape(arg))
		end
		page_acts[page_act](cx, table.unpack(args))
		return { handled = true }
	end
	local act, id = string.match(link.url, "^simple%-ui://(%a+)/(%d+)$")
	if not act then
		return nil
	end
	local pane = tonumber(id)
	for _, group in file_groups(cx) do
		if act == "all" and group.strip == pane then
			close_files(cx, group)
			break
		end
		for _, file in group.files do
			if file.pane == pane then
				if act == "show" then
					show_file(cx, group, pane)
				elseif cx.session:read(pane).dirty then
					-- Tern asks about unsaved changes only when the user closes the pane shown.
					show_file(cx, group, pane, true)
					cx:command("close_pane")
				else
					cx.layout:close(pane)
				end
				refresh_tabs(cx)
				return { handled = true }
			end
		end
	end
	return { handled = true }
end)

tern.route.open(function(req, cx)
	-- An assistant opens files from its own chat, which may not be the one on screen: Tern goes
	-- to that one before asking here.
	local assistant = req.origin == "cli"
	if tern.kv.get("technical") or not (assistant or scattered[req.how]) then
		return nil
	end
	local asker = cx.session:focused()
	local tab = asker and cx.session:tab_of(asker)
	local reading = typing and cx.session:pane(typing)
	reading = reading and file_of(reading) ~= nil
	if tab and (assistant or ((req.origin == "link" or req.origin == "system") and not reading)) then
		lent = { tab = tab, at = tern.now() }
	end
	for _, group in file_groups(cx) do
		if group.tab == tab then
			for _, file in group.files do
				if file_of(file) == req.path then
					-- Not over the one being read, for an assistant.
					if not (assistant and group.shown and group.shown.pane == typing) then
						show_file(cx, group, file.pane, lent == nil)
					end
					refresh_tabs(cx)
					return { handled = true }
				end
			end
			if group.shown and not assistant then
				cx.layout:focus(group.shown.pane)
				return { path = req.path, how = "over" }
			end
		end
	end
	return { path = req.path, how = "beside" }
end)

-- Anything else that opens beside a chat, such as a terminal or a web page, goes to a tab of its own.
tern.on("pane_created", function(ev, cx)
	local pane = cx.session:pane(ev.pane)
	if tern.kv.get("technical") or not pane or not pane.tab or pane.floating or file_of(pane) or is_strip(pane.pane) then
		return
	end
	local layout = cx.session:layout(pane.tab)
	local function holds(node): boolean
		return if node.split then holds(node[1]) or holds(node[2]) else node.pane == pane.pane
	end
	if layout and layout.root.split and holds(layout.root) then
		cx.layout:move_to_new_tab(pane.pane)
	end
end)

for _, event in { "pane_created", "pane_closed", "focus" } do
	tern.on(event, function(_ev, cx)
		refresh_tabs(cx)
	end)
end

-- Closing. A chat nobody has written in for some days can close on its own; what was said is
-- kept by omp, and Projects opens it again.
local DAY = 86400
-- A chat just read doesn't close on its own, however old its last message.
local SEEN_MINUTES = 60

local function closing_now(): string
	local days = tern.kv.get("close_days")
	return if days then t("closing.after", { days = days }) else t("closing.never")
end

-- What a chat's tab holds, to close it whole: the chat and the files beside it. Nothing when
-- it holds anything else, such as a terminal, or a file with changes yet to be saved.
local function closable(cx, chat: number, tab: number, groups, panes): { number }?
	local closing = {}
	for _, group in groups do
		if group.tab == tab then
			for _, file in group.files do
				table.insert(closing, file.pane)
			end
			table.insert(closing, group.strip)
		end
	end
	for _, pane in panes do
		if pane.tab == tab and pane.pane ~= chat and not table.find(closing, pane.pane) then
			if not file_of(pane) then
				return nil
			end
			table.insert(closing, pane.pane)
		end
	end
	for _, id in closing do
		local read = cx.session:read(id)
		if type(read) == "table" and read.dirty then
			return nil
		end
	end
	table.insert(closing, chat)
	return closing
end

-- The chats that could close: not at work, not on screen, and not in a locked project.
local function off_screen(cx): { [number]: { pid: number?, tab: number } }
	local here = tab_here(cx)
	local locked, held = {}, {}
	for _, session in cx.sessions:list() do
		locked[session.id] = session.locked
	end
	for _, tab in cx.session:tabs() do
		held[tab.id] = locked[tab.session]
	end
	local chats = {}
	for _, agent in cx.agents:list() do
		local tab = cx.session:tab_of(agent.pane)
		if agent.state == "idle" and tab and tab ~= here and not held[tab] then
			chats[agent.pane] = { pid = agent.pid, tab = tab }
		end
	end
	return chats
end

-- The chats that can close, each with the time of its last message and all that closes with it.
local function find_idle(cx, done)
	local chats = {}
	for pane, chat in off_screen(cx) do
		table.insert(chats, { pane = pane, pid = chat.pid })
	end
	ask(cx, { op = "idle", chats = chats }, function(answer, cx)
		local still = off_screen(cx)
		local groups, panes = file_groups(cx)
		local found = {}
		for _, chat in answer.chats do
			local closing = still[chat.pane] and closable(cx, chat.pane, still[chat.pane].tab, groups, panes)
			if closing then
				table.insert(found, { pane = chat.pane, at = chat.at, closing = closing })
			end
		end
		done(found, cx)
	end)
end

local function close_older(cx, days: number, spare_seen: boolean, done)
	find_idle(cx, function(found, cx)
		remember(cx)
		local closed = 0
		for _, chat in found do
			local read = spare_seen and (seen[chat.pane] or 0) > tern.now() - SEEN_MINUTES * 60000
			if chat.at <= os.time() - days * DAY and not read then
				for _, id in chat.closing do
					cx.layout:close(id)
				end
				closed += 1
			end
		end
		if closed > 0 then
			cx:toast("info", t("closing.closed", { count = closed }), t("closing.closed_hint"))
		end
		done(closed, cx)
	end)
end

local function close_hourly(cx)
	local days = tern.kv.get("close_days")
	if days then
		close_older(cx, days, true, function() end)
	end
	tern.timer(3600000, close_hourly)
end
-- By then a window just opened has its chats back.
tern.timer(90000, close_hourly)

local function set_closing(cx, days: number?)
	tern.kv.set("close_days", days)
	if not days then
		cx:toast("info", t("closing.off"))
		return
	end
	close_older(cx, days, true, function(closed, cx)
		if closed == 0 then
			cx:toast("info", t("closing.on", { days = days }))
		end
	end)
end

local CLOSE_CHOICES = { 1, 3, 7, 30 }
local DAYS: Amount = { find = t("closing.other_find"), bad = t("closing.bad"), min = 1, max = 365, icon = "clock" }

local function choose_closing(cx)
	choose_after(cx, {
		find = t("closing.find"),
		now = tern.kv.get("close_days"),
		choices = CLOSE_CHOICES,
		label = function(days)
			return t("closing.after", { days = days })
		end,
		other = t("closing.other"),
		amount = DAYS,
		set = set_closing,
	})
end

-- Closes old chats once, saying first how many each choice would close.
local function choose_old(cx)
	local function close(cx, days: number)
		close_older(cx, days, false, function(closed, cx)
			if closed == 0 then
				cx:toast("info", t("closing.none"))
			end
		end)
	end
	find_idle(cx, function(found, cx)
		local items = {}
		for _, days in CLOSE_CHOICES do
			local count = 0
			for _, chat in found do
				if chat.at <= os.time() - days * DAY then
					count += 1
				end
			end
			table.insert(items, {
				label = t("closing.older", { days = days }),
				detail = t("closing.count", { count = count }),
				run = function(cx)
					close(cx, days)
				end,
			})
		end
		table.insert(items, {
			label = t("closing.other"),
			run = function(cx)
				ask_amount(cx, DAYS, close)
			end,
		})
		pick(cx, t("closing.now_find"), "x", items, t("closing.now_key"))
	end)
end

-- What to do with chats left alone: when they sleep and close, and closing old ones now.
local function idle_items()
	local group = t("closing.group")
	return {
		{ label = t("closing.now_title"), group = group, icon = "x", run = choose_old },
		{ label = t("closing.title"), detail = closing_now(), group = group, icon = "clock", run = choose_closing },
		{ label = t("memory.auto"), detail = sleeping_now(), group = group, icon = "moon", run = choose_sleeping },
	}
end

-- The sidebar's chats: all together, the last used first, or under their projects.
local function by_project(): boolean
	return tern.kv.get("by_project") == true
end

tern.command({
	id = "list",
	title = t("list.title"),
	icon = "message",
	run = function(cx)
		local function way(label: string, grouped: boolean)
			return {
				label = label,
				current = by_project() == grouped,
				group = t("list.show"),
				icon = if grouped then "folder" else "message",
				run = function(cx)
					tern.kv.set("by_project", if grouped then true else nil)
					tern.kv.set("recent_projects", nil)
					refresh_list(cx)
				end,
			}
		end
		local items = { way(t("list.together"), false), way(t("list.by_project"), true) }
		local idle = idle_items()
		table.move(idle, 1, #idle, #items + 1, items)
		pick(cx, t("list.title"), "message", items, t("closing.key"))
	end,
})

tern.command({
	id = "close_old",
	title = t("closing.now_title"),
	description = t("closing.now_description"),
	icon = "x",
	run = choose_old,
})

tern.command({
	id = "close_idle",
	title = t("closing.title"),
	description = t("closing.description"),
	icon = "clock",
	run = choose_closing,
})

tern.command({
	id = "technical",
	title = t("technical.title"),
	description = t("technical.description"),
	icon = "eye",
	run = function(cx)
		local show = not tern.kv.get("technical")
		tern.kv.set("technical", show)
		hide_technical()
		refresh_tabs(cx)
		cx:toast("info", t(if show then "technical.shown" else "technical.hidden"))
	end,
})

-- The last projects used stay open. Going to another folds the rest, and a click on a folded one
-- still looks inside. Tern folds all or none, so folds.css keeps open the ones that should be.
local OPEN_PROJECTS = 3

local function folds_others(): boolean
	return by_project() and tern.kv.get("fold_projects") ~= false
end

-- The groups in the sidebar carry no name, but they are in the sessions' order.
local folds_css = tern.fs.read("folds.css")
local kept_open
local function keep_open(cx)
	local css = ""
	if folds_others() then
		local recent, places = tern.kv.get("recent_projects") or {}, {}
		for place, session in cx.sessions:list() do
			if table.find(recent, session.id) then
				table.insert(places, `:nth-child({place} of .nav-group)`)
			end
		end
		css = if #places > 0 then string.gsub(folds_css, "%.recent,", `{table.concat(places, ", ")},`) else folds_css
	end
	if css ~= kept_open then
		kept_open = css
		tern.css("folds", css)
	end
end

local function fold_projects(cx)
	local current = cx.sessions:current()
	local recent = tern.kv.get("recent_projects") or {}
	if folds_others() and current and current.id ~= recent[1] then
		local exists = {}
		for _, session in cx.sessions:list() do
			exists[session.id] = true
		end
		local now = { current.id }
		for _, id in recent do
			if id ~= current.id and exists[id] and #now < OPEN_PROJECTS then
				table.insert(now, id)
			end
		end
		tern.kv.set("recent_projects", now)
		if not table.find(recent, current.id) then
			cx:command("collapse_all_sessions")
		end
	end
	keep_open(cx)
end

-- With the chats all together, list.css takes Tern's groups apart and this gives each tab its
-- place, by when its chat was last used.
local list_css = tern.fs.read("list.css")
local listed_css
-- By file, when each chat was last used, and by tab, what was last known of it.
local used_at: { [string]: number } = {}
local tab_at: { [number]: number } = {}
local asked_for: { [string]: boolean } = {}

local function list_chats(cx)
	if by_project() then
		if listed_css ~= "" then
			listed_css = ""
			tern.css("list", "")
		end
		return
	end
	local now, unknown = os.time(), {}
	local over = page_over(cx)
	for _, agent in cx.agents:list() do
		local tab = cx.session:tab_of(agent.pane)
		local file = agent.omp_session_file
		local at = nil
		if agent.state == "working" or agent.state == "waiting_input" then
			at = now
			if file then
				used_at[file] = now
			end
		elseif file then
			at = used_at[file]
			if not at and not asked_for[file] then
				asked_for[file] = true
				table.insert(unknown, file)
			end
		elseif agent.pid then
			at = tab and (tab_at[tab] or now)
		end
		if tab and at then
			tab_at[tab] = at
		end
	end
	if #unknown > 0 then
		cx.hosts:send("local", { op = "times", paths = unknown }):next(function(answer, err, cx)
			for _, file in unknown do
				if err or answer.error then
					asked_for[file] = nil
				else
					used_at[file] = answer.at[file]
				end
			end
			if cx and not err then
				list_chats(cx)
			end
		end)
	end

	local here = nil
	for _, host in cx.hosts:list() do
		if host.kind == "local" then
			here = host.id
		end
	end
	local tabs = {}
	for _, tab in cx.session:tabs() do
		tabs[tab.session] = tabs[tab.session] or {}
		table.insert(tabs[tab.session], tab)
	end
	local focused = cx.session:focused()
	local current = focused and cx.session:tab_of(focused)
	local css, rows, away = { list_css }, {}, {}
	for group, session in cx.sessions:list() do
		local own = tabs[session.id] or {}
		table.sort(own, function(a, b)
			return a.position < b.position
		end)
		for place, tab in own do
			local row = {
				at = tab_at[tab.id] or 0,
				order = #rows + #away,
				path = `#sidebar .nav-group:nth-child({group} of .nav-group) > .nav-items > div > :nth-child({place})`,
			}
			if place == 1 then
				table.insert(css, `#sidebar .nav-group:nth-child({group} of .nav-group) \{ --simple-project: {tern.json.encode(session.name)}; \}`)
			end
			table.insert(if session.host == here then rows else away, row)
		end
	end
	table.sort(rows, function(a, b)
		return if a.at == b.at then a.order < b.order else a.at > b.at
	end)
	for i, row in rows do
		table.insert(css, `{row.path} \{ order: {i}; \}`)
	end
	-- Another machine's come after its name.
	for i, row in away do
		table.insert(css, `{row.path} \{ order: {1000 + i}; \}`)
	end
	if over and cx.session:tab_of(over.page) == current then
		local button = if over.view == "chats" then "see-all" else "projects"
		table.insert(css, `#widgetbar .wg[data-widget='simple-ui/{button}'] \{ background: var(--fill-2); \}`)
	end
	local text = table.concat(css, "\n")
	if text ~= listed_css then
		listed_css = text
		tern.css("list", text)
	end
end

-- The page goes once something else is on screen.
local function leave_page(cx)
	local over, focused = page_over(cx), cx.session:focused()
	local tab = focused and cx.session:tab_of(focused)
	if over and tab and tab ~= over.page_tab then
		close_page(cx)
	end
end

-- The page isn't a chat: no row for it among them.
local page_css = ""
local function hide_page_row(cx)
	local over, css = page_over(cx), ""
	if over and over.page_tab then
		local groups = {}
		for group, session in cx.sessions:list() do
			groups[session.id] = group
		end
		for _, tab in cx.session:tabs() do
			if tab.id == over.page_tab and groups[tab.session] then
				css = `#sidebar .nav-group:nth-child({groups[tab.session]} of .nav-group) > .nav-items > div > :nth-child({tab.position}) \{ display: none !important; \}`
			end
		end
	end
	if css ~= page_css then
		page_css = css
		tern.css("page", css)
	end
end

function refresh_list(cx)
	fold_projects(cx)
	hide_page_row(cx)
	list_chats(cx)
end

-- Tern's word of a change of project can come seconds late, so it is looked for as well.
local function watch_project(cx)
	leave_page(cx)
	refresh_list(cx)
	tern.timer(1000, watch_project)
end
tern.timer(0, watch_project)
tern.on("focus", function(_ev, cx)
	leave_page(cx)
end)
-- Closed by itself, with Esc or its ×, Tern shows the tab next to it.
tern.on("tab_closed", function(ev, cx)
	local over = tern.kv.get("page_over")
	if over and over.page_tab == ev.tab then
		tern.kv.set("page_over", nil)
		if over.back and cx.session:pane(over.back) then
			cx.layout:focus(over.back)
		end
	end
end)
for _, event in { "focus", "tab_created", "tab_closed", "session_ended", "agent_state" } do
	tern.on(event, function(_ev, cx)
		refresh_list(cx)
	end)
end
for _, event in { "tab_created", "tab_closed", "session_ended", "agent_state" } do
	tern.on(event, function(_ev, cx)
		tell_page(cx)
	end)
end

tern.command({
	id = "fold_projects",
	title = t("folds.title"),
	description = t("folds.description"),
	icon = "folder",
	run = function(cx)
		local fold = not folds_others()
		tern.kv.set("fold_projects", fold)
		tern.kv.set("recent_projects", nil)
		keep_open(cx)
		if fold then
			fold_projects(cx)
		else
			cx:command("expand_all_sessions")
		end
		cx:toast("info", t(if fold then "folds.on" else "folds.off"))
	end,
})

local function localize()
	name_buttons()
	hide_technical()
	tern.chrome.refresh()
end
localize()
tern.on("locale", localize)
