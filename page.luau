-- The page that shows projects as cards, one project with its chats, instructions and files, or
-- every chat. The window half opens it over the chat on screen, says which projects and chats
-- are open (op "page") and does what is asked here, through simple-ui://page/… links.
local t = tern.i18n.t
local ui = tern.ui

-- Enough to look through; the search finds the rest.
local MOST_CHATS = 100
local MOST_FILES = 8

type Chat = { path: string, cwd: string, title: string, at: number }
type Project = {
	name: string,
	dirs: { string },
	open: boolean?,
	had: number?,
	chats: { Chat }?,
	at: number?,
	about: string?,
	kept: boolean?,
}

local function encode(text: string): string
	return (string.gsub(text, "[^%w%-_.~]", function(char)
		return string.format("%%%02X", string.byte(char))
	end))
end

-- `children` may have gaps, for what doesn't show.
local function el(class: string, props, children)
	props.class = class
	local last, kept = 0, {}
	for i in children or {} do
		last = math.max(last, i)
	end
	for i = 1, last do
		table.insert(kept, children[i])
	end
	return ui.node("el", props, kept)
end

local function icon(name: string)
	return el("sp-icon", { tag = "span" }, { ui.node("icon", { name = name }) })
end

local function button(label: string, act: string, name: string?, class: string?)
	return el(`sp-btn {class or ""}`, { tag = "button", actions = { click = act } }, {
		if name then icon(name) else nil,
		el("sp-btn-l", { tag = "span", text = label }),
	})
end

local function matches(text: string, query: string): boolean
	return query == "" or string.find(string.lower(text), string.lower(query), 1, true) ~= nil
end

local function last_part(path: string): string
	return string.match(path, "([^/\\]+)[/\\]*$") or path
end

return function(env: {
	saved_chats: ({ string }?, ({ Chat }?, string?) -> ()) -> (),
	instructions: (string) -> string,
	projects_dirs: () -> { [string]: string },
	rules: any,
	home: string,
})
	local fs = tern.fs
	local pages = {}

	-- What a project is about: the first lines of its instructions that aren't a heading.
	local function about(dir: string?): string?
		local path = dir and env.instructions(dir)
		if not path or not fs.exists(path) then
			return nil
		end
		for line in string.gmatch(fs.read(path), "[^\r\n]+") do
			if string.match(line, "%w") and not string.match(line, "^%s*[#<`%-|]") then
				return line
			end
		end
		return nil
	end

	-- Puts together the projects the window knows, those in Documents/Projects and every other
	-- folder with chats, each with its own.
	local function gather(state)
		local by_dir, order = {}, {}
		for _, chat in state.chats do
			if not by_dir[chat.cwd] then
				by_dir[chat.cwd] = {}
				table.insert(order, chat.cwd)
			end
			table.insert(by_dir[chat.cwd], chat)
		end
		local projects: { Project }, named, taken = {}, {}, {}
		local owned = env.projects_dirs()
		for _, project in state.told.projects do
			local own = owned[project.name]
			if own and not table.find(project.dirs, own) then
				table.insert(project.dirs, 1, own)
			end
			project.kept = not project.open and not own
			named[project.name] = true
			table.insert(projects, project)
		end
		for name, dir in owned do
			if not named[name] then
				table.insert(projects, { name = name, dirs = { dir } })
			end
		end
		for _, project in projects do
			local chats = {}
			for _, dir in project.dirs do
				taken[dir] = true
				for _, chat in by_dir[dir] or {} do
					table.insert(chats, chat)
				end
			end
			table.sort(chats, function(a, b)
				return a.at > b.at
			end)
			project.chats, project.at = chats, if chats[1] then chats[1].at else 0
			project.about = about(project.dirs[1])
		end
		-- One closed whose folder and chats are gone has nothing to open.
		for i = #projects, 1, -1 do
			local project = projects[i]
			if not project.open and #project.chats == 0 and not (project.dirs[1] and fs.exists(project.dirs[1])) then
				table.remove(projects, i)
			end
		end
		table.sort(projects, function(a, b)
			return if a.at == b.at then a.name < b.name else a.at > b.at
		end)
		local folders: { Project } = {}
		for _, dir in order do
			if not taken[dir] and dir ~= env.home then
				table.insert(folders, { name = last_part(dir), dirs = { dir }, chats = by_dir[dir], at = by_dir[dir][1].at, about = about(dir) })
			end
		end
		state.projects, state.folders = projects, folders
	end

	-- A folder as it is known: inside home, without the way there.
	local function short(dir: string): string
		local inside = string.sub(dir, 1, #env.home) == env.home
		return if inside then string.gsub(string.sub(dir, #env.home + 2), "[/\\]", " › ") else dir
	end

	local function ago(at: number): string
		return tern.i18n.ago(at, { form = "prose", now = os.time() })
	end

	local function search(state, placeholder: string)
		return ui.node("input", {
			key = "search",
			text = state.query,
			cursor = utf8.len(state.query),
			placeholder = placeholder,
			icon = "search",
		})
	end

	local function top(title: string, before, main)
		return el("sp-top", {}, {
			before,
			el("sp-title", { text = title }),
			el("sp-gap", {}),
			main,
			el("sp-btn quiet sp-x", { tag = "button", title = t("page.close"), aria = t("page.close"), actions = { click = "exit" } }, { icon("x") }),
		})
	end

	local function card(project: Project, index: string)
		local facts = { t("projects.chats", { count = #project.chats }) }
		if project.at > 0 then
			table.insert(facts, ago(project.at))
		end
		return el("sp-card", { key = index, actions = { click = `open={index}` } }, {
			el("sp-name", { text = project.name }),
			el("sp-about", { text = project.about or (project.dirs[1] and short(project.dirs[1])) or "" }),
			el("sp-facts", {}, {
				if project.open then el("sp-dot", { tag = "span", title = t("page.open") }) else nil,
				el("sp-fact", { tag = "span", text = table.concat(facts, " · ") }),
			}),
		})
	end

	local function grid(heading: string?, list: { Project }, prefix: string, query: string, wanted: (Project) -> boolean)
		local cards = {}
		for i, project in list do
			if wanted(project) and matches(`{project.name} {project.about or ""}`, query) then
				table.insert(cards, card(project, `{prefix}{i}`))
			end
		end
		if #cards == 0 then
			return nil
		end
		return el("sp-part", {}, {
			if heading then el("sp-h", { text = heading }) else nil,
			el("sp-grid", {}, cards),
		})
	end

	-- Projects on another machine show only while Tern reaches it.
	local function machines(state)
		local rows = {}
		for _, host in state.told.hosts do
			if #host.sessions == 0 then
				table.insert(rows, el("sp-note", { text = t(if host.connected then "page.host_empty" else "page.host_away", { name = host.name }) }))
			end
			for _, session in host.sessions do
				table.insert(rows, el("sp-card", { actions = { click = `link=session/{session.id}` } }, {
					el("sp-name", { text = session.name }),
					el("sp-about", { text = host.name }),
				}))
			end
		end
		return if #rows > 0 then el("sp-part", {}, { el("sp-h", { text = t("page.hosts") }), el("sp-grid", {}, rows) }) else nil
	end

	local function projects_view(state)
		local query = state.query
		local open = grid(nil, state.projects, "p", query, function(project)
			return project.open == true
		end)
		local closed = grid(t("projects.closed_group"), state.projects, "p", query, function(project)
			return not project.open
		end)
		local folders = nil
		if state.all_folders or query ~= "" then
			folders = grid(t("projects.folders_group"), state.folders, "f", query, function()
				return true
			end)
		elseif #state.folders > 0 then
			folders = el("sp-more", {}, { button(t("page.more_folders", { count = #state.folders }), "folders", nil, "quiet") })
		end
		local found = open or closed or folders
		return {
			top(t("projects.title"), nil, button(t("page.new_project"), "link=create", "plus", "main")),
			search(state, t("page.search_projects")),
			if found then nil else el("sp-note", { text = t("page.nothing") }),
			open,
			closed,
			folders,
			if query == "" then machines(state) else nil,
		}
	end

	local function chat_rows(state, chats: { Chat }, foldered: boolean, project: string?)
		local rows = {}
		for _, chat in chats do
			if #rows == MOST_CHATS then
				table.insert(rows, el("sp-note", { text = t("page.more_chats") }))
				break
			end
			local where = last_part(chat.cwd)
			if matches(if foldered then `{chat.title} {where}` else chat.title, state.query) then
				local doing = state.told.open[chat.path]
				local detail = if doing == "working" then t("chats.working") else ago(chat.at)
				local link = `link=chat/{encode(chat.path)}/{encode(chat.cwd)}/{encode(project or "")}`
				table.insert(rows, el("sp-row", { key = chat.path, actions = { click = link } }, {
					icon("message"),
					el("sp-row-l", { text = chat.title }),
					if doing then el("sp-dot", { tag = "span", title = t("chats.open") }) else nil,
					el("sp-fact", { text = if foldered then `{where} · {detail}` else detail }),
				}))
			end
		end
		return if #rows > 0 then el("sp-list", {}, rows) else el("sp-note", { text = t(if state.query == "" then "chats.none" else "page.nothing") })
	end

	local function chats_view(state)
		return {
			top(t("page.chats"), nil, button(t("sidebar.new_chat"), "link=new", "plus", "main")),
			search(state, t("page.search_chats")),
			chat_rows(state, state.chats, true),
		}
	end

	local function instructions_box(dir: string)
		local path = env.instructions(dir)
		local text = if fs.exists(path) then string.match(fs.read(path), "^%s*(.-)%s*$") else ""
		-- Cut at a whole character.
		local cut = utf8.offset(text, 400)
		return el("sp-box", {}, {
			el("sp-box-top", {}, {
				el("sp-h", { text = t("page.instructions") }),
				button(t(if text == "" then "page.add" else "page.edit"), `link=instructions/{encode(dir)}`, "pencil", "quiet"),
			}),
			if text == ""
				then el("sp-about", { text = t("projects.instructions_hint") })
				else el("sp-about", {}, { ui.node("md", { text = if cut then `{string.sub(text, 1, cut - 1)}…` else text }) }),
		})
	end

	local function rules_box(dir: string)
		local function row(rule, detail: string?)
			return el("sp-row sp-rule", { key = rule.path, actions = { click = `link=rule/{encode(dir)}/{encode(rule.path)}` } }, {
				el("sp-rule-l", { text = rule.title }),
				if detail then el("sp-fact", { text = detail }) else nil,
			})
		end
		local rows, groups = {}, {}
		for _, rule in env.rules.list(dir) do
			table.insert(rows, row(rule, env.rules.detail(rule)))
		end
		for _, group in env.rules.groups(dir) do
			local inside = {}
			for _, rule in group.rules do
				table.insert(inside, row(rule, env.rules.when(rule)))
			end
			table.insert(groups, el("sp-group", { key = group.id }, {
				el("sp-row", { actions = { click = `link=group/{encode(dir)}/{encode(group.id)}` } }, {
					icon("folder"),
					el("sp-row-l", {}, {
						el("sp-h", { text = group.name }),
						el("sp-fact", { text = t(if group.adds then "rules.group_adds" else "rules.group_uses") }),
					}),
					icon("settings"),
				}),
				if #inside > 0 then el("sp-list", {}, inside) else el("sp-about", { text = t(if group.adds then "rules.group_empty" else "rules.group_empty_uses") }),
			}))
		end
		return el("sp-box", {}, {
			el("sp-box-top", {}, {
				el("sp-h", { text = t("rules.title") }),
				button(t("rules.add"), `link=rule/{encode(dir)}`, "plus", "quiet"),
			}),
			if #rows > 0 then el("sp-list", {}, rows) elseif #groups == 0 then el("sp-about", { text = t("rules.none") }) else nil,
			if #groups > 0 then el("sp-groups", {}, groups) else nil,
			if env.rules.can_group(dir) then el("sp-group-add", {}, { button(t(if #groups > 0 then "rules.groups_more" else "rules.groups"), `link=groups/{encode(dir)}`, "folder", "quiet") }) else nil,
		})
	end

	local function files_box(dir: string)
		local rows = {}
		for _, name in fs.list(dir) do
			if string.sub(name, 1, 1) ~= "." and name ~= "AGENTS.md" and #rows < MOST_FILES then
				local path = `{dir}{if tern.runtime.os == "windows" then "\\" else "/"}{name}`
				table.insert(rows, el("sp-row", { key = name, actions = { click = `link=file/{encode(path)}` } }, {
					icon(if pcall(fs.list, path) then "folder" else "file"),
					el("sp-row-l", { text = name }),
				}))
			end
		end
		return el("sp-box", {}, {
			el("sp-box-top", {}, {
				el("sp-h", { text = t("sidebar.files") }),
				button(t("page.see_files"), `link=file/{encode(dir)}`, "folder", "quiet"),
			}),
			if #rows > 0 then el("sp-list", {}, rows) else el("sp-about", { text = t("page.no_files") }),
		})
	end

	local function project_view(state, project: Project)
		local dir = project.dirs[1]
		local there = dir and fs.exists(dir)
		local name = encode(project.name)
		local acts = {}
		if not project.open and (project.had or 0) > 0 then
			table.insert(acts, button(t("page.as_it_was", { count = project.had }), `link=restore/{name}`, "repeat"))
		end
		if project.open then
			table.insert(acts, button(t("page.close_project"), `link=close/{name}`, "x", "quiet"))
		elseif project.kept then
			table.insert(acts, button(t("projects.forget"), `link=forget/{name}`, "x", "quiet"))
		end
		return {
			top(project.name, button(t("projects.title"), "view=projects", "arrow-left", "quiet")),
			if project.about then el("sp-about sp-lead", { text = project.about }) else nil,
			el("sp-acts", {}, {
				if there or project.open then button(t("sidebar.new_chat"), `link=new/{name}/{encode(dir or "")}`, "plus", "main") else nil,
				table.unpack(acts),
			}),
			el("sp-cols", { key = "cols" }, {
				el("sp-col", { key = "chats" }, {
					el("sp-h", { text = t("page.chats") }),
					search(state, t("page.search_chats")),
					chat_rows(state, project.chats, false, project.name),
				}),
				if there then el("sp-side", {}, { instructions_box(dir), rules_box(dir), files_box(dir) }) else nil,
			}),
		}
	end

	-- The project on show. Its folder tells it from another of the same name.
	local function shown(state): Project?
		if state.view ~= "project" then
			return nil
		end
		for _, list in { state.projects or {}, state.folders or {} } do
			for _, project in list do
				if project.name == state.name and project.dirs[1] == state.dir then
					return project
				end
			end
		end
		return nil
	end

	-- Reading the chats takes a moment, so it isn't done again for every change on screen.
	local function load(page)
		local state = page.state
		if not state.told then
			return
		end
		local function show()
			gather(state)
			page.cx:render()
		end
		if state.chats and os.time() - state.read < 5 then
			show()
			return
		end
		state.read = os.time()
		env.saved_chats(nil, function(chats, err)
			if chats then
				state.chats, state.problem = chats, nil
			else
				state.chats, state.problem = state.chats or {}, err
			end
			show()
		end)
	end

	-- Each view has its own search field, and without one in focus no key arrives here. It takes
	-- the focus once it is drawn.
	local function go(page, view: string, project: Project?)
		local state = page.state
		state.view, state.query = view, ""
		state.name, state.dir = project and project.name, project and project.dirs[1]
		if project then
			-- A group's rule may have been changed by hand since.
			env.rules.sync()
		end
		tern.timer(0, function()
			if pages[page.cx.pane] == page then
				page.cx:frame({ { "focus", if shown(state) then "main.body.cols.chats.search" else "main.body.search" } })
			end
		end)
	end

	local function tell(page, data)
		page.state.told = data
		if data.view then
			go(page, data.view)
		end
		load(page)
	end

	tern.block.define("page", {
		font = "sans",
		init = function(cx, args, saved)
			local state = saved or { view = args[1] or "projects", query = "" }
			local page = { state = state, cx = cx }
			pages[cx.pane] = page
			cx:frame({ { "focus", "main.body.search" } })
			-- Asked for from here, so that it also comes when this half alone starts over.
			tern.timer(0, function()
				if pages[cx.pane] == page then
					page.cx:open(`simple-ui://page/ready/{cx.pane}`)
				end
			end)
			return state
		end,
		view = function(state, _cx)
			local nodes
			if not state.projects then
				nodes = { el("sp-note", { text = t("page.reading") }) }
			elseif state.view == "chats" then
				nodes = chats_view(state)
			else
				local project = shown(state)
				nodes = if project then project_view(state, project) else projects_view(state)
			end
			local problem = if state.problem then el("sp-note", { text = state.problem }) else nil
			return { main = ui.col({ problem or el("sp-page", { key = "body" }, nodes) }) }
		end,
		title = function(state)
			return if state.view == "chats" then t("page.chats") elseif state.view == "project" then state.name else t("projects.title")
		end,
		key = function(state, key, cx)
			if key.name == "escape" then
				if state.query ~= "" then
					state.query = ""
				elseif state.view == "project" then
					go(pages[cx.pane], "projects")
				else
					cx:exit()
				end
			elseif key.name == "backspace" then
				local at = utf8.offset(state.query, -1)
				if state.query == "" or not at then
					return false
				end
				state.query = string.sub(state.query, 1, at - 1)
			elseif key.text and not (key.ctrl or key.alt or key.meta) and not string.match(key.text, "^%c") then
				state.query ..= string.gsub(key.text, "%c", " ")
			else
				return false
			end
			return true
		end,
		event = function(state, ev, cx)
			if ev.ev ~= "action" then
				return
			end
			if ev.act == "link" then
				cx:open(`simple-ui://page/{ev.value}`)
			elseif ev.act == "view" then
				go(pages[cx.pane], ev.value)
			elseif ev.act == "open" then
				local list = if string.sub(ev.value, 1, 1) == "p" then state.projects else state.folders
				local project = list[tonumber(string.sub(ev.value, 2))]
				if project then
					go(pages[cx.pane], "project", project)
				end
			elseif ev.act == "folders" then
				state.all_folders = true
			elseif ev.act == "clear" then
				state.query = ""
			elseif ev.act == "exit" then
				cx:exit()
			end
		end,
		-- What it shows is told and read again.
		save = function(state)
			return { view = state.view, name = state.name, dir = state.dir, query = state.query }
		end,
		unmount = function(_state, cx)
			pages[cx.pane] = nil
		end,
	})

	return function(data)
		local page = pages[data.pane]
		if page then
			tell(page, data)
		end
		return {}
	end
end
