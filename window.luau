local t = tern.i18n.t

-- simple.css shows these as the sidebar buttons' names, plain.css as what a busy chat says.
local function name_buttons()
	local vars = {}
	for _, key in { "new_chat", "files", "settings", "notifications" } do
		table.insert(vars, `--simple-{key}: "{t("sidebar." .. key)}";`)
	end
	table.insert(vars, `--simple-working: "{t("chats.working")}";`)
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

local function open_instructions(cx, name)
	ask(cx, { op = "instructions", name = name }, function(file, cx)
		cx:open(file.path, "tab")
	end)
end

-- The folders the current project's chats run in.
local function project_dirs(cx, session, own: string?): { string }
	local dirs, seen = {}, {}
	local function add(dir)
		if dir and dir ~= "" and not seen[dir] then
			seen[dir] = true
			table.insert(dirs, dir)
		end
	end
	add(own)
	for _, tab in cx.session:tabs() do
		if tab.session == session.id then
			add(tab.cwd)
		end
	end
	return dirs
end

local function past_chats(cx, dirs)
	ask(cx, { op = "chats", dirs = dirs }, function(found, cx)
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
			table.insert(items, {
				label = chat.title,
				detail = if open[chat.path] then t("chats.open") else tern.i18n.ago(chat.at, { form = "prose", now = found.now }),
				icon = "message",
				chat = chat,
			})
		end
		cx:pick({ placeholder = t("chats.find"), icon = "message", action = t("projects.open_key"), items = items })
			:next(function(item, _err, cx)
				if not item or not cx then
					return
				end
				local pane = open[item.chat.path]
				if pane then
					cx.layout:focus(pane)
				else
					-- PowerShell and cmd both take double quotes, which no Windows path can hold.
					local file = if windows then `"{item.chat.path}"` else `'{string.gsub(item.chat.path, "'", "'\\''")}'`
					cx.layout:new_tab({ cwd = item.chat.cwd, command = `omp --resume {file}` })
				end
			end)
	end)
end

local function projects(cx)
	ask(cx, { op = "list" }, function(found, cx)
		local folders = {}
		for _, name in found.names do
			folders[name] = true
		end

		local items = { { label = t("projects.new"), icon = "plus", run = new_project } }
		local open = {}
		local rows = {}
		for _, session in cx.sessions:list() do
			if session.current then
				local own = found.dirs[session.name]
				table.insert(items, {
					label = t("chats.title"),
					detail = t("chats.hint", { name = session.name }),
					icon = "message",
					run = function(cx)
						past_chats(cx, project_dirs(cx, session, own))
					end,
				})
			end
			if session.current and folders[session.name] then
				table.insert(items, {
					label = t("projects.instructions"),
					detail = t("projects.instructions_hint"),
					icon = "pencil",
					run = function(cx)
						open_instructions(cx, session.name)
					end,
				})
			end
			open[session.name] = true
			table.insert(rows, {
				label = session.name,
				detail = t("projects.chats", { count = session.tabs }),
				group = t("projects.yours"),
				icon = "folder",
				current = session.current,
				run = function(cx)
					cx.sessions:switch(session.id)
				end,
			})
		end
		for _, name in found.names do
			if not open[name] and string.sub(name, 1, 1) ~= "." then
				table.insert(rows, {
					label = name,
					group = t("projects.yours"),
					icon = "folder",
					run = function(cx)
						cx.sessions:create({ name = name, cwd = found.dirs[name] })
					end,
				})
			end
		end
		table.move(rows, 1, #rows, #items + 1, items)

		cx:pick({ placeholder = t("projects.open"), icon = "folder", action = t("projects.open_key"), items = items })
			:next(function(item, _err, cx)
				if item and cx then
					item.run(cx)
				end
			end)
	end)
end

tern.command({ id = "projects", title = t("projects.title"), icon = "folder", run = projects })
tern.command({ id = "new_project", title = t("projects.new"), icon = "plus", run = new_project })

tern.command({
	id = "new_chat",
	title = t("sidebar.new_chat"),
	icon = "plus",
	run = function(cx)
		cx:command("new_agent_block")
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
local IDLE_MINUTES = 60
-- "Free up memory" is asked for, so it waits less, but spares the chats just used.
local FREE_MINUTES = 5
local low = false

local function sleeps(): boolean
	return tern.kv.get("sleep_chats") ~= false
end

-- When each chat was last on screen. Tern counts a chat's quiet time from its last output,
-- so without this one read for an hour would sleep as soon as it's left.
local seen = {}

local function mark_seen(cx)
	local focused = cx.session:focused()
	local here = focused and cx.session:tab_of(focused)
	for _, agent in cx.agents:list() do
		if agent.focused or (here and agent.tab == here) then
			seen[agent.pane] = tern.now()
		end
	end
end
tern.on("focus", function(_ev, cx)
	mark_seen(cx)
end)

-- Offers the host half every idle chat that isn't on screen; it checks the rest.
local function sleep_chats(cx, minutes: number, done)
	local focused = cx.session:focused()
	local here = focused and cx.session:tab_of(focused)
	local idle = {}
	local before = tern.now() - minutes * 60000
	for _, agent in cx.agents:list() do
		local rested = (seen[agent.pane] or 0) <= before
		if agent.state == "idle" and rested and not agent.focused and agent.tab ~= here and agent.pid then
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

-- Claude's limits, in place of Tern's own widget for them: a plugin can't add to that one's
-- card, and this one also shows the saved resets and spends them.
local claude = { accounts = {} }

local function read_claude(cx, fresh: boolean?)
	if claude.busy then
		return
	end
	claude.busy, claude.read = true, tern.now()
	cx.hosts:send("local", { op = "claude", fresh = fresh }):next(function(answer, err, cx)
		claude.busy = false
		local problem = err or answer.error
		if not problem then
			claude.accounts = answer.accounts
			tern.chrome.refresh()
			return
		end
		-- Tried again on the next tick, as when Tern has just started.
		claude.read = nil
		if fresh and cx then
			cx:toast("error", "Claude", problem)
		end
		tern.chrome.refresh()
	end)
end

local function claude_placed(cx): boolean
	for _, widget in cx.settings:get("widgets") do
		if widget.id == "simple-ui/claude" then
			return true
		end
	end
	return false
end

-- A moment in this computer's time zone: "today 15:00", "Fri 25 Dec 8:59".
local function moment(at: number): string
	local date = os.date("*t", at)
	local time = string.format("%d:%02d", date.hour, date.min)
	for day, key in { [0] = "claude.today", [1] = "claude.tomorrow" } do
		local then_ = os.date("*t", os.time() + day * 86400)
		if then_.year == date.year and then_.yday == date.yday then
			return t(key, { time = time })
		end
	end
	return t("claude.date", {
		weekday = string.split(t("claude.weekdays"), " ")[date.wday],
		day = date.day,
		month = string.split(t("claude.months"), " ")[date.month],
		time = time,
	})
end

-- "anthropic:7d:fable" reads "7d Fable"; other names are omp's own.
local function limit_name(id: string): string?
	local window, model = string.match(id, "^anthropic:(%d+%a):?(%a*)$")
	return window and (if model == "" then window else `{window} {string.upper(string.sub(model, 1, 1))}{string.sub(model, 2)}`)
end

-- The same limit in full, for the card: "7-day Fable limit".
local function limit_title(id: string): string
	local count, unit, model = string.match(id, "^anthropic:(%d+)([hd]):?(%a*)$")
	if not count then
		return limit_name(id) or id
	end
	local window = t(if unit == "h" then "claude.hours" else "claude.days", { count = tonumber(count) })
	if model == "" then
		return t("claude.limit", { window = window })
	end
	return t("claude.limit_model", { window = window, model = string.upper(string.sub(model, 1, 1)) .. string.sub(model, 2) })
end

-- What a reset does to the limits on the card; it may also clear some that aren't shown there.
local function clears_text(account, reset): string
	local cleared = {}
	for _, limit in account.limits do
		if table.find(reset.clears, limit.id) then
			table.insert(cleared, limit_title(limit.id))
		end
	end
	if #cleared == #account.limits then
		return t("claude.clears_all")
	end
	return t("claude.clears", { limits = tern.i18n.list(cleared) })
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
local function claude_card()
	local card = {}
	for i, account in claude.accounts do
		table.insert(card, {
			id = `who-{i}`,
			heading = i > 1,
			text = if account.plan then `{account.email} · {account.plan}` else account.email,
		})
		table.insert(card, {
			id = `read-{i}`,
			text = if claude.busy
				then t("claude.reading")
				else t("claude.read", { ago = tern.i18n.ago(account.read, { form = "prose", now = os.time() }) }),
			actions = { { id = "refresh", label = t("claude.refresh") } },
		})
		table.insert(card, { heading = true, text = t("claude.limits") })
		for n, limit in account.limits do
			table.insert(card, {
				id = `limit-{i}-{n}`,
				label = limit_title(limit.id),
				text = t("claude.used", { percent = tern.i18n.number(limit.used, { percent = true }) }),
				meter = limit.used,
				tone = if limit.used >= 0.9 then "error" elseif limit.used >= 0.75 then "warn" else nil,
			})
			if limit.used == 0 then
				table.insert(card, { id = `renews-{i}-{n}`, text = t("claude.unused") })
			elseif limit.at then
				table.insert(card, { id = `renews-{i}-{n}`, text = t("claude.renews", { moment = moment(limit.at), left = left(limit.at) }) })
			end
		end
		table.insert(card, { heading = true, text = t("claude.resets"), label = tostring(#account.resets) })
		for n, reset in account.resets do
			local id = `reset-{i}-{n}`
			local asking = reset.target and claude.asking == reset.target
			local spending = reset.target and claude.spending == reset.target
			local actions = nil
			if asking then
				actions = { { id = "yes", label = t("claude.yes") }, { id = "no", label = t("claude.no") } }
			elseif reset.target and not claude.spending then
				actions = { { id = "use", label = t("claude.use") } }
			end
			table.insert(card, {
				id = id,
				text = if spending
					then t("claude.spending")
					elseif asking then t("claude.sure")
					else clears_text(account, reset),
				actions = actions,
			})
			if reset.at then
				table.insert(card, { id = `expires-{i}-{n}`, text = t("claude.expires", { moment = moment(reset.at) }) })
			end
		end
		if #account.resets == 0 then
			table.insert(card, { id = `expires-{i}-0`, text = t("claude.no_resets") })
		end
	end
	return card
end

tern.chrome.widget("claude", {
	name = "Claude",
	description = t("claude.description"),
	icon = "provider-anthropic",
	styles = { "bar", "text" },
	render = function(_pane)
		local account = claude.accounts[1]
		if not account then
			return nil
		end
		local parts, fullest = {}, 0
		for _, limit in account.limits do
			fullest = math.max(fullest, limit.used)
			table.insert(parts, `{limit_name(limit.id) or limit.id} {tern.i18n.number(limit.used, { percent = true })}`)
		end
		if #account.resets > 0 then
			table.insert(parts, t("claude.saved", { count = #account.resets }))
		end
		return { text = table.concat(parts, "  ·  "), value = fullest, card = claude_card() }
	end,
})

local function spend_reset(cx, target: string)
	claude.asking, claude.spending = nil, target
	cx.hosts:send("local", { op = "spend_reset", target = target }):next(function(answer, err, cx)
		claude.spending = nil
		if not cx then
			return
		end
		local problem = err or answer.error
		if problem then
			cx:toast("error", t("claude.not_spent"), problem)
		else
			cx:toast("success", t("claude.spent"))
		end
		-- Even after an error, only a new look tells whether it was spent.
		read_claude(cx, true)
	end)
end

tern.on("widget_action", function(ev, cx)
	if ev.widget ~= "claude" then
		return false
	end
	if ev.act == "refresh" then
		read_claude(cx, true)
	elseif ev.act == "no" then
		claude.asking = nil
	else
		local i, n = string.match(ev.row, "^reset%-(%d+)%-(%d+)")
		local account = claude.accounts[tonumber(i)]
		local reset = account and account.resets[tonumber(n)]
		if reset and reset.target and not claude.spending then
			if ev.act == "use" then
				claude.asking = reset.target
			elseif claude.asking == reset.target then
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
	if claude_placed(cx) then
		if not claude.read or tern.now() - claude.read >= 5 * 60000 then
			read_claude(cx)
		end
		-- How long ago it was read, and today and tomorrow, move on.
		tern.chrome.refresh()
	end
	if not tern.kv.get("technical") then
		check_memory(cx)
		if ticks % 5 == 0 and sleeps() then
			sleep_chats(cx, IDLE_MINUTES, function() end)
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

tern.command({
	id = "sleep_chats",
	title = t("memory.auto"),
	description = t("memory.auto_hint", { minutes = IDLE_MINUTES }),
	icon = "moon",
	run = function(cx)
		local on = not sleeps()
		tern.kv.set("sleep_chats", on)
		cx:toast("info", t(if on then "memory.auto_on" else "memory.auto_off"))
	end,
})

tern.command({
	id = "simple_view",
	title = t("view.title"),
	description = t("view.description"),
	icon = "sidebar",
	run = function(cx)
		local widgets = cx.settings:get("widgets")
		local placed = {}
		for _, widget in widgets do
			if widget.id == "usage:anthropic" then
				widget.id, widget.style = "simple-ui/claude", nil
			end
			placed[widget.id] = true
		end
		for _, id in { "simple-ui/memory", "simple-ui/carly", "simple-ui/projects", "simple-ui/new-chat" } do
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

-- Files show in Tern's own viewers, in one place beside the chat, under a strip of tabs
-- (the "tabs" block in host.luau). One viewer shows; the others are parked. A strip's
-- files are kept by its pane id, so a reload finds them again.
local scattered = { default = true, beside = true, below = true, split = true, preview = true, glimpse = true }

local function decode(url: string): string
	local path = string.gsub(string.sub(url, 8), "%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end)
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
			for _, pane in panes do
				if pane.tab == strip.tab and not pane.parked and file_of(pane) then
					-- One opened beside the chat rather than over the others takes their place.
					local before = group.shown
					if before then
						local new, old = pane, before
						if not known[before.pane] then
							new, old = before, pane
						end
						cx.layout:move(new.pane, old.pane, "swap", { focus = false })
						cx.layout:park(old.pane)
						group.shown = new
					else
						group.shown = pane
					end
					if not known[pane.pane] then
						table.insert(group.files, pane)
					end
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

local function show_file(cx, group, id: number)
	if group.shown and group.shown.pane ~= id then
		cx.layout:move(id, group.shown.pane, "swap")
	elseif not group.shown then
		cx.layout:move(id, group.strip, "down")
		thin(cx, group)
	end
	cx.layout:focus(id)
end

local refresh_tabs
-- What each strip was last told, so it only draws again for a change.
local said = {}

-- A pane closed from outside this window (the command line, another window) has no event,
-- which would leave its tab behind. While files are open, the panes are looked at twice a second.
local watching = false
local seen = ""

local function watch_files(cx)
	watching = next(tern.kv.get("file_tabs") or {}) ~= nil and not tern.kv.get("technical")
	if not watching then
		return
	end
	local now = {}
	for _, pane in cx.session:panes() do
		table.insert(now, `{pane.pane}{if pane.parked then "p" else ""}`)
	end
	local panes = table.concat(now, " ")
	if panes ~= seen then
		seen = panes
		refresh_tabs(cx)
	end
	tern.timer(500, watch_files)
end

-- A viewer alone beside a chat gets a strip. One whose strip was closed gets its files back.
local function add_strip(cx, panes, old)
	for _, pane in panes do
		if file_of(pane) and pane.tab and not pane.parked then
			local beside = 0
			for _, other in panes do
				if other.tab == pane.tab and not other.floating then
					beside += 1
				end
			end
			if beside == 2 then
				local strip = cx.layout:split(pane.pane, "up", { block = "simple-ui.tabs" }, { focus = false })
				if not strip then
					return nil
				end
				local files = { pane }
				for _, ids in old do
					if table.find(ids, pane.pane) then
						files = {}
						for _, id in ids do
							for _, other in panes do
								if other.pane == id and (other.parked or id == pane.pane) then
									table.insert(files, other)
								end
							end
						end
					end
				end
				return { strip = strip, tab = pane.tab, files = files, shown = pane }
			end
		end
	end
	return nil
end

function refresh_tabs(cx)
	if tern.kv.get("technical") then
		return
	end
	local old = tern.kv.get("file_tabs") or {}
	local groups, panes = file_groups(cx)
	local striped, kept = {}, {}
	for _, group in groups do
		striped[group.tab] = true
	end
	local bare = {}
	for _, pane in panes do
		if not (pane.tab and striped[pane.tab]) then
			table.insert(bare, pane)
		end
	end
	local added = add_strip(cx, bare, old)
	if added then
		thin(cx, added)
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
end

-- Files opens Tern's file browser, with its icons, columns and previews, rather than the tree
-- in the sidebar. Again, it closes.
tern.override("files", function(cx)
	if tern.kv.get("technical") then
		return false
	end
	local focused = cx.session:focused()
	local here = focused and cx.session:tab_of(focused)
	for _, group in file_groups(cx) do
		if group.tab == here then
			for _, file in group.files do
				if file.kind == "files" then
					if group.shown and group.shown.pane == file.pane then
						cx.layout:close(file.pane)
					else
						show_file(cx, group, file.pane)
					end
					refresh_tabs(cx)
					return true
				end
			end
		end
	end
	cx:command("new_files_block")
	return true
end)

-- The strip's clicks arrive as links: a block has no other way to reach its window.
tern.route.link(function(link, cx)
	local act, id = string.match(link.url, "^simple%-ui://(%a+)/(%d+)$")
	if not act then
		return nil
	end
	local pane = tonumber(id)
	for _, group in file_groups(cx) do
		for _, file in group.files do
			if file.pane == pane then
				if act == "show" then
					show_file(cx, group, pane)
				elseif cx.session:read(pane).dirty then
					-- Tern asks about unsaved changes only when the user closes the pane shown.
					show_file(cx, group, pane)
					cx:command("close_pane")
				else
					cx.layout:close(pane)
					if group.shown and group.shown.pane ~= pane then
						cx.layout:focus(group.shown.pane)
					end
				end
				refresh_tabs(cx)
				return { handled = true }
			end
		end
	end
	return { handled = true }
end)

tern.route.open(function(req, cx)
	if tern.kv.get("technical") or not scattered[req.how] then
		return nil
	end
	-- An assistant opens files from its own chat, which may not be the one on screen. Tern
	-- knows which it was, so it places a new file, and the strip there takes it in.
	local anywhere = req.origin == "cli"
	local focused = cx.session:focused()
	local here = focused and cx.session:tab_of(focused)
	for _, group in file_groups(cx) do
		if anywhere or group.tab == here then
			for _, file in group.files do
				if file_of(file) == req.path then
					show_file(cx, group, file.pane)
					refresh_tabs(cx)
					return { handled = true }
				end
			end
			if group.shown and not anywhere then
				cx.layout:focus(group.shown.pane)
				return { path = req.path, how = "over" }
			end
		end
	end
	return { path = req.path, how = "beside" }
end)

for _, event in { "pane_created", "pane_closed", "focus" } do
	tern.on(event, function(_ev, cx)
		refresh_tabs(cx)
	end)
end

tern.command({
	id = "technical",
	title = t("technical.title"),
	description = t("technical.description"),
	icon = "eye",
	run = function(cx)
		local show = not tern.kv.get("technical")
		tern.kv.set("technical", show)
		hide_technical()
		cx:toast("info", t(if show then "technical.shown" else "technical.hidden"))
	end,
})

-- Going to a project folds the others, and a click on a folded one still looks inside.
-- Tern folds all or none, so folds.css keeps open the current one and those with a chat at work.
local shown_project

local function folds_others(): boolean
	return tern.kv.get("fold_projects") ~= false
end

local function fold_projects(cx)
	local current = cx.sessions:current()
	if folds_others() and current and current.id ~= shown_project then
		shown_project = current.id
		cx:command("collapse_all_sessions")
	end
end

local function keep_current_open()
	tern.css("folds", if folds_others() then tern.fs.read("folds.css") else "")
end
keep_current_open()

tern.on("window_start", fold_projects)
tern.on("focus", function(_ev, cx)
	fold_projects(cx)
end)
tern.on("tab_created", function(_ev, cx)
	fold_projects(cx)
end)

tern.command({
	id = "fold_projects",
	title = t("folds.title"),
	description = t("folds.description"),
	icon = "folder",
	run = function(cx)
		local fold = not folds_others()
		tern.kv.set("fold_projects", fold)
		keep_current_open()
		shown_project = nil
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
