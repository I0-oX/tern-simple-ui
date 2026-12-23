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

local function new_project(cx)
	cx:prompt({ placeholder = t("projects.name"), icon = "folder", action = t("projects.name_key") })
		:next(function(typed, _err, cx)
			local name = typed and string.match(typed, "^%s*(.-)%s*$")
			if not cx or not name or name == "" then
				return
			end
			if string.find(name, "[/\\:%c]") or string.sub(name, 1, 1) == "." then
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
					local file = string.gsub(item.chat.path, "'", "'\\''")
					cx.layout:new_tab({ cwd = item.chat.cwd, command = `omp --resume '{file}'` })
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
				local own = if folders[session.name] then `{found.root}/{session.name}` else nil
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
						cx.sessions:create({ name = name, cwd = `{found.root}/{name}` })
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

tern.command({
	id = "simple_view",
	title = t("view.title"),
	description = t("view.description"),
	icon = "sidebar",
	run = function(cx)
		local widgets = cx.settings:get("widgets")
		local placed = {}
		for _, widget in widgets do
			placed[widget.id] = true
		end
		for _, id in { "simple-ui/carly", "simple-ui/projects", "simple-ui/new-chat" } do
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

-- Files show in Tern's own viewer, in one place beside the chat: each goes over the last,
-- and closing it brings that one back. (Tern's preview block would split again for tables.)
local scattered = { default = true, beside = true, below = true, split = true, preview = true, glimpse = true }

local function shows_file(pane): boolean
	return not pane.floating and (pane.path ~= nil or (pane.url ~= nil and string.sub(pane.url, 1, 7) == "file://"))
end

tern.route.open(function(req, cx)
	if tern.kv.get("technical") or not scattered[req.how] then
		return nil
	end
	local focused = cx.session:focused()
	local here
	for _, pane in cx.session:panes() do
		if pane.pane == focused then
			here = pane.tab
		end
	end
	for _, pane in cx.session:panes() do
		if here and pane.tab == here and shows_file(pane) then
			cx.layout:focus(pane.pane)
			return if pane.path == req.path then { handled = true } else { path = req.path, how = "over" }
		end
	end
	return { path = req.path, how = "beside" }
end)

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

-- Only the project being used shows its chats: going to another folds the rest, and a
-- click on a folded one still looks inside. Tern folds all or none, so
-- folds.css keeps the current one open.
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
end
localize()
tern.on("locale", localize)
