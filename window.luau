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

type Project = { id: number, name: string, dirs: { string } }

-- Tern forgets a project once its last chat closes. The ones seen open are kept, with the
-- folders their chats run in, so that they can be opened again.
local function remember(cx): { Project }
	local kept: { Project } = tern.kv.get("opened") or {}
	local open, changed = {}, false
	local sessions = cx.sessions:list()
	for _, session in sessions do
		open[session.id] = true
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
	for _, agent in cx.agents:list() do
		local tab = cx.session:tab_of(agent.pane)
		local project = tab and by_id[session_of[tab]]
		if project and agent.cwd and agent.cwd ~= "" and not table.find(project.dirs, agent.cwd) then
			table.insert(project.dirs, agent.cwd)
			changed = true
		end
	end
	if changed then
		tern.kv.set("opened", kept)
	end
	return kept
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

-- A project's folders: its own in Documents/Projects, if it has one, and those of its chats.
local function project_dirs(kept: { Project }, name: string, own: string?): { string }
	local dirs = { own }
	for _, project in kept do
		if project.name == name then
			for _, dir in project.dirs do
				if dir ~= own then
					table.insert(dirs, dir)
				end
			end
		end
	end
	return dirs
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

-- `start` opens a chat that isn't open; `foldered` says which folder each one is from.
local function chat_items(cx, found, start, foldered: boolean?)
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
			detail = if foldered then `{string.match(chat.cwd, "([^/\\]+)[/\\]*$") or chat.cwd} · {detail}` else detail,
			icon = "message",
			run = function(cx)
				if pane then
					cx.layout:focus(pane)
				else
					start(cx, chat)
				end
			end,
		})
	end
	return items
end

-- The earlier chats of some folders or, without any given, of all.
local function past_chats(cx, dirs: { string }?)
	ask(cx, { op = "chats", dirs = dirs }, function(found, cx)
		if #found.chats == 0 then
			cx:toast("info", t("chats.none"))
			return
		end
		pick(cx, t("chats.find"), "message", chat_items(cx, found, if dirs then resume else resume_in_its_project, not dirs))
	end)
end

local function open_closed(cx, name: string, dirs: { string }, forgettable: boolean)
	ask(cx, { op = "chats", dirs = dirs }, function(found, cx)
		local function start_new(cx)
			cx.sessions:create({ name = name, cwd = dirs[1] })
		end
		if #found.chats == 0 then
			start_new(cx)
			return
		end
		local items = chat_items(cx, found, function(cx, chat)
			resume_in_new(cx, name, chat)
		end)
		table.insert(items, 1, { label = t("sidebar.new_chat"), icon = "plus", run = start_new })
		if forgettable then
			table.insert(items, {
				label = t("projects.forget"),
				detail = t("projects.forget_hint"),
				icon = "x",
				run = function()
					forget(name)
				end,
			})
		end
		pick(cx, t("projects.closed_find", { name = name }), "folder", items)
	end)
end

-- What Projects offers for chats left alone: when they sleep and close, and closing old ones now.
local idle_items

local function projects(cx)
	local kept = remember(cx)
	local first_dirs = {}
	for _, project in kept do
		table.insert(first_dirs, project.dirs[1])
	end
	ask(cx, { op = "list", dirs = first_dirs }, function(found, cx)
		local folders = {}
		for _, name in found.names do
			folders[name] = true
		end

		local items = { { label = t("projects.new"), icon = "plus", run = new_project } }
		local open = {}
		local rows = {}
		for _, session in cx.sessions:list() do
			if session.current then
				local dirs = project_dirs(kept, session.name, found.dirs[session.name])
				table.insert(items, {
					label = t("chats.title"),
					detail = t("chats.hint", { name = session.name }),
					icon = "message",
					run = function(cx)
						past_chats(cx, dirs)
					end,
				})
				table.insert(items, {
					label = t("chats.all"),
					detail = t("chats.all_hint"),
					icon = "message",
					run = past_chats,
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
		local function add_closed(name: string, own: string?)
			table.insert(rows, {
				label = name,
				detail = t("projects.closed"),
				group = t("projects.yours"),
				icon = "folder",
				run = function(cx)
					open_closed(cx, name, project_dirs(kept, name, own), not own)
				end,
			})
		end
		for _, name in found.names do
			if not open[name] and string.sub(name, 1, 1) ~= "." then
				add_closed(name, found.dirs[name])
			end
		end
		for _, project in kept do
			if not open[project.name] and not folders[project.name] and found.there[project.dirs[1] or ""] then
				add_closed(project.name)
			end
		end
		table.move(rows, 1, #rows, #items + 1, items)
		local idle = idle_items()
		table.move(idle, 1, #idle, #items + 1, items)
		pick(cx, t("projects.open"), "folder", items)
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
	remember(cx)
	if claude_placed(cx) then
		if not claude.read or tern.now() - claude.read >= 5 * 60000 then
			read_claude(cx)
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
local watched = ""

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
	if panes ~= watched then
		watched = panes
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
	local focused = cx.session:focused()
	local here = focused and cx.session:tab_of(focused)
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

function idle_items()
	local group = t("closing.group")
	return {
		{ label = t("closing.now_title"), group = group, icon = "x", run = choose_old },
		{ label = t("closing.title"), detail = closing_now(), group = group, icon = "clock", run = choose_closing },
		{ label = t("memory.auto"), detail = sleeping_now(), group = group, icon = "moon", run = choose_sleeping },
	}
end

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
		cx:toast("info", t(if show then "technical.shown" else "technical.hidden"))
	end,
})

-- The last projects used stay open. Going to another folds the rest, and a click on a folded one
-- still looks inside. Tern folds all or none, so folds.css keeps open the ones that should be.
local OPEN_PROJECTS = 3

local function folds_others(): boolean
	return tern.kv.get("fold_projects") ~= false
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

-- Tern's word of a change of project can come seconds late, so it is looked for as well.
local function watch_project(cx)
	fold_projects(cx)
	tern.timer(1000, watch_project)
end
tern.timer(0, watch_project)
for _, event in { "focus", "tab_created", "tab_closed", "session_ended" } do
	tern.on(event, function(_ev, cx)
		fold_projects(cx)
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
