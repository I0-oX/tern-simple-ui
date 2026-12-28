-- Projects are folders in Documents/Projects. A project's instructions are its
-- AGENTS.md, which the agent reads at the start of every chat in the folder.
local fs = tern.fs

-- Windows has no awk, ps or /proc, so windows.ps1 answers for them there.
local windows = tern.runtime.os == "windows"

local function join(...: string): string
	return table.concat({ ... }, if windows then "\\" else "/")
end

local home = tern.getenv(if windows then "USERPROFILE" else "HOME")
local root = join(home, "Documents", "Projects")

local function powershell(op: string): { string }
	return { "powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", join(tern.plugin.dir, "windows.ps1"), op }
end

-- One spelling per folder: Windows takes either slash and ignores case.
local function folder_key(path: string): string
	return if windows then string.lower((string.gsub(path, "/", "\\"))) else path
end


local ops = {}

-- `there` says which of the folders asked about still exist.
function ops.list(data)
	local names = if fs.exists(root) then fs.list(root) else {}
	local dirs, there = {}, {}
	for _, name in names do
		dirs[name] = join(root, name)
	end
	for _, dir in data.dirs do
		there[dir] = fs.exists(dir)
	end
	return { names = names, dirs = dirs, there = there }
end

function ops.create(data)
	local dir = join(root, data.name)
	if fs.exists(dir) then
		return { error = tern.i18n.t("projects.exists", { name = data.name }) }
	end
	fs.mkdir(dir)
	if data.about ~= "" then
		fs.write(join(dir, "AGENTS.md"), `# {data.name}\n\n{data.about}\n`)
	end
	return { dir = dir }
end

function ops.instructions(data)
	local path = join(data.dir, "AGENTS.md")
	if not fs.exists(path) then
		fs.write(path, `# {string.match(data.dir, "[^/\\]+$") or data.dir}\n\n`)
	end
	return { path = path }
end

local sessions = join(home, ".omp", "agent", "sessions")

-- omp keeps a folder's chats in one directory, named after the folder with dashes for
-- slashes and colons: -Documents-Trip inside home, --srv-site-- or --D--Trip-- elsewhere.
local function chat_dir(cwd: string): string
	local base = folder_key(home)
	local inside = folder_key(cwd) == base or folder_key(string.sub(cwd, 1, #home + 1)) == join(base, "")
	local path = string.gsub(string.gsub(if inside then string.sub(cwd, #home + 1) else cwd, "^[/\\]", ""), "[/\\:]", "-")
	return join(sessions, if inside then `-{path}` else `--{path}--`)
end

-- omp's times are UTC, and os.time reads a date as local time, so the zone's offset is put back.
local function unix(iso: string): number?
	local year, month, day, hour, min, sec = string.match(iso, "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	if not year then
		return nil
	end
	local at = os.time({ year = year, month = month, day = day, hour = hour, min = min, sec = sec })
	local utc = os.date("!*t", at)
	utc.isdst = nil
	return at + (at - os.time(utc))
end

-- omp starts a title with an icon from its own font.
local function without_icon(title: string): string
	local first = utf8.codepoint(title, 1)
	if (first >= 0xE000 and first <= 0xF8FF) or first >= 0xF0000 then
		return (string.gsub(string.sub(title, utf8.offset(title, 2)), "^%s+", ""))
	end
	return title
end

-- A chat's file starts with a title line and a session line. One without a title
-- never got a message, and one whose folder is gone can't be opened. `dirs` is nil for any folder.
local function read_chat(path: string, first: string, second: string, dirs)
	local ok, title, session = pcall(function()
		return tern.json.decode(first), tern.json.decode(second)
	end)
	if not ok or title.type ~= "title" or (title.title or "") == "" then
		return nil
	end
	if (dirs and not dirs[folder_key(session.cwd)]) or not fs.exists(session.cwd) then
		return nil
	end
	return { path = path, cwd = session.cwd, title = without_icon(title.title), at = unix(title.updatedAt) or 0 }
end

-- When each file got its last message. Chats run to many megabytes, so only their ends are
-- looked at. Tern and omp write other things there too, as a chat sleeps or wakes.
local LAST_IN_TAILS = [[
tail -c 65536 /dev/null "$@" | LC_ALL=C awk '
/^==> .* <==$/ { file = substr($0, 5, length($0) - 8) }
/^[{]"type":"message"/ && match($0, /"timestamp":"[^"]+"/) { at[file] = substr($0, RSTART + 13, RLENGTH - 14) }
END { for (file in at) { print file; print at[file] } }'
]]

local function last_used(paths: { string }, done: ({ [string]: number }) -> ())
	local argv, stdin
	if windows then
		argv, stdin = powershell("tails"), table.concat(paths, "\n")
	else
		argv = { "sh", "-c", LAST_IN_TAILS, "sh" }
		table.move(paths, 1, #paths, #argv + 1, argv)
	end
	tern.process.run(argv, { stdin = stdin, timeout_ms = 20000 }):next(function(result)
		local at = {}
		for path, iso in string.gmatch(if result then result.stdout else "", "([^\r\n]+)\r?\n([^\r\n]+)") do
			at[path] = unix(iso)
		end
		done(at)
	end)
end

-- The open chats' last use. A new one, with nothing said yet, goes by its name, which starts
-- with the time it was made.
function ops.times(data, ev)
	last_used(data.paths, function(at)
		for _, path in data.paths do
			local day, hour, min, sec = string.match(path, "(%d+%-%d+%-%d+)T(%d+)%-(%d+)%-(%d+)[^/\\]*$")
			at[path] = at[path] or (day and unix(`{day}T{hour}:{min}:{sec}`)) or 0
		end
		ev:reply({ at = at })
	end)
	return nil
end

-- The saved chats of some folders or, without any given, of all, the last used first.
local function saved_chats(folders: { string }?, done)
	local paths = {}
	local function add(dir)
		for _, name in fs.list(dir) do
			if string.match(name, "%.jsonl$") then
				table.insert(paths, join(dir, name))
			end
		end
	end
	local dirs = nil
	if folders then
		dirs = {}
		for _, cwd in folders do
			local key = folder_key(cwd)
			local dir = chat_dir(cwd)
			if not dirs[key] and fs.exists(dir) then
				dirs[key] = true
				add(dir)
			end
		end
	elseif fs.exists(sessions) then
		for _, name in fs.list(sessions) do
			if string.sub(name, 1, 1) == "-" then
				add(join(sessions, name))
			end
		end
	end
	if #paths == 0 then
		done({})
		return
	end
	-- Only their first two lines are read here.
	local argv, stdin
	if windows then
		argv, stdin = powershell("chats"), table.concat(paths, "\n")
	else
		argv = { "awk", "FNR == 1 { first = $0 } FNR == 2 { print FILENAME; print first; print; nextfile }" }
		table.move(paths, 1, #paths, #argv + 1, argv)
	end
	tern.process.run(argv, { stdin = stdin, timeout_ms = 10000 }):next(function(result, err)
		if err or result.status ~= 0 then
			done(nil, tostring(err or result.stderr))
			return
		end
		local chats = {}
		local lines = string.split(result.stdout, "\n")
		for i = 1, #lines - 2, 3 do
			local chat = read_chat(lines[i], lines[i + 1], lines[i + 2], dirs)
			if chat then
				table.insert(chats, chat)
			end
		end
		local titled = {}
		for _, chat in chats do
			table.insert(titled, chat.path)
		end
		last_used(titled, function(at)
			for _, chat in chats do
				chat.at = at[chat.path] or chat.at
			end
			table.sort(chats, function(a, b)
				return a.at > b.at
			end)
			done(chats)
		end)
	end)
end

function ops.chats(data, ev)
	saved_chats(data.dirs, function(chats, err)
		ev:reply(if chats then { chats = chats, now = os.time() } else { error = err })
	end)
	return nil
end

local rules = require("./rules")({ join = join, key = folder_key, home = home })
for name, op in rules.ops do
	ops[name] = op
end

ops.page = require("./page")({
	rules = rules,
	saved_chats = saved_chats,
	instructions = function(dir)
		return join(dir, "AGENTS.md")
	end,
	projects_dirs = function()
		return ops.list({ dirs = {} }).dirs
	end,
	home = home,
})

-- The strip of file tabs over the viewer. The window half says which files there are
-- (op "tabs"), sometimes before the block has started.
local strips = {}
local early = {}

-- Tern's icons for the kinds of file it has its own viewer for.
local icons = {
	csv = "database", tsv = "database", xlsx = "database", xls = "database", ods = "database", db = "database", sqlite = "database",
	md = "markdown", pdf = "file-pdf", html = "globe", htm = "globe", zip = "package", json = "braces",
	png = "file-image", jpg = "file-image", jpeg = "file-image", gif = "file-image", webp = "file-image", svg = "file-image",
}

tern.block.define("tabs", {
	font = "sans",
	init = function(cx, _args, saved)
		local state = early[cx.pane] or saved or { items = {} }
		early[cx.pane] = nil
		strips[cx.pane] = { state = state, cx = cx }
		return state
	end,
	view = function(state)
		local items = {}
		for _, item in state.items do
			local name = if item.folder then tern.i18n.t("sidebar.files") else string.match(item.path, if windows then "([^/\\]+)[/\\]*$" else "([^/]+)/*$") or item.path
			local kind = string.lower(string.match(name, "%.(%w+)$") or "")
			table.insert(items, { id = item.id, label = name, icon = if item.folder then "folder" else icons[kind] or "file", title = name, close = tern.i18n.t("files.close", { name = name }) })
		end
		local row = { tern.ui.node("tabs", { key = "files", items = items, active = state.active }) }
		if #items > 1 then
			local all = tern.i18n.t("files.close_all")
			table.insert(row, tern.ui.node("el", { tag = "button", class = "close-all", title = all, aria = all, actions = { click = "close-all" } }, { tern.ui.node("icon", { name = "x" }) }))
		end
		return { main = tern.ui.node("col", {}, row) }
	end,
	title = function()
		return tern.i18n.t("sidebar.files")
	end,
	event = function(_state, ev, cx)
		if ev.ev == "select" then
			cx:open(`simple-ui://show/{ev.item}`)
		elseif ev.act == "close-tab" then
			cx:open(`simple-ui://close/{ev.value}`)
		elseif ev.act == "close-all" then
			cx:open(`simple-ui://all/{cx.pane}`)
		end
	end,
	save = function(state)
		return state
	end,
	unmount = function(_state, cx)
		strips[cx.pane] = nil
	end,
})

function ops.tabs(data)
	local strip = strips[data.strip]
	if strip then
		strip.state.items, strip.state.active = data.items, data.active
		strip.cx:render()
	else
		early[data.strip] = { items = data.items, active = data.active }
	end
	return {}
end

-- Low: little memory left, or some left but the swap that backs it is used up. Tight is
-- where a warning already showing stays.
local function pressure(meminfo: string)
	local kb = {}
	for name, value in string.gmatch(meminfo, "(%w+):%s+(%d+)") do
		kb[name] = tonumber(value)
	end
	local free = kb.MemAvailable / kb.MemTotal
	local swap_full = kb.SwapTotal > 0 and kb.SwapFree / kb.SwapTotal < 0.1
	return { low = free < 0.1 or (free < 0.2 and swap_full), tight = free < 0.2 }
end

-- macOS has no such figures, so it never warns.
function ops.memory(_data, ev)
	if not windows then
		return if fs.exists("/proc/meminfo") then pressure(fs.read("/proc/meminfo")) else { low = false, tight = false }
	end
	tern.process.run(powershell("memory"), { timeout_ms = 20000 }):next(function(result, err)
		if err or result.status ~= 0 then
			ev:reply({ error = tostring(err or result.stderr) })
		else
			ev:reply(pressure(result.stdout))
		end
	end)
	return nil
end

-- Programs a chat started that still run (a server, a build) would die with it. The
-- assistant's own helpers don't count, nor does the console Windows gives each of them.
local function has_programs(pid: number, children): boolean
	for _, child in children[pid] or {} do
		local helper = string.find(child.args, "__omp_worker", 1, true)
			or string.find(child.args, "[/\\]omp%-python%-runner%-")
			or (windows and string.find(string.lower(child.args), "conhost.exe", 1, true))
		if not helper or has_programs(child.pid, children) then
			return true
		end
	end
	return false
end

-- Tern puts to sleep or closes any chat when told to, even one at work or with nothing saved
-- to come back from, so which of those offered may is decided here.
local function at_rest(chats, ev, done)
	local asked = {}
	for _, chat in chats do
		asked[chat.pane] = chat
	end
	local argv = if windows then powershell("processes") else { "ps", "-eo", "pid=,ppid=,args=" }
	tern.process.run(argv, { timeout_ms = 20000 }):next(function(ps, ps_err)
		tern.process.run({ "tern", "inspect", "--json" }, { timeout_ms = 10000 }):next(function(seen, seen_err)
			local err = ps_err or seen_err
			if err or ps.status ~= 0 or seen.status ~= 0 then
				ev:reply({ error = tostring(err or seen.stderr) })
				return
			end
			local children = {}
			for pid, parent, args in string.gmatch(ps.stdout, "(%d+)%s+(%d+)%s+([^\n]+)") do
				local at = tonumber(parent)
				children[at] = children[at] or {}
				table.insert(children[at], { pid = tonumber(pid), args = args })
			end
			local resting = {}
			for _, pane in tern.json.decode(seen.stdout).panes do
				local chat = asked[pane.pane]
				-- One asleep has no program left.
				if
					chat
					and (pane.hibernated or (pane.can_sleep and chat.pid and not has_programs(chat.pid, children)))
					and not pane.working
					and not pane.keep_awake
					and fs.exists(pane.omp_session_file or "")
				then
					table.insert(resting, pane)
				end
			end
			done(resting)
		end)
	end)
	return nil
end

function ops.sleep(data, ev)
	if #data.chats == 0 then
		return { slept = 0 }
	end
	at_rest(data.chats, ev, function(resting)
		-- Tern still refuses some, such as a chat whose folder is gone, so only its yes counts.
		local slept, waiting = 0, 1
		local function finish()
			waiting -= 1
			if waiting == 0 then
				ev:reply({ slept = slept })
			end
		end
		for _, pane in resting do
			if not pane.hibernated and pane.quiet_ms >= data.quiet_ms then
				waiting += 1
				tern.process.run({ "tern", "hibernate", tostring(pane.pane) }, { timeout_ms = 30000 }):next(function(result)
					if result and result.status == 0 then
						slept += 1
					end
					finish()
				end)
			end
		end
		finish()
	end)
	return nil
end

-- The last message of each file, by its time. Going to sleep and waking write to the file too,
-- and Tern's quiet time starts over when a chat is only drawn again, so neither will do.
local LAST_MESSAGE = [[
/^[{]"type":"message"/ && match($0, /"timestamp":"[^"]+"/) { at[FILENAME] = substr($0, RSTART + 13, RLENGTH - 14) }
END { for (file in at) { print file; print at[file] } }
]]

-- Which of these chats may close, and when each had its last message. One without any stays out.
function ops.idle(data, ev)
	if #data.chats == 0 then
		return { chats = {} }
	end
	at_rest(data.chats, ev, function(resting)
		if #resting == 0 then
			ev:reply({ chats = {} })
			return
		end
		local paths, pane_of = {}, {}
		for _, pane in resting do
			table.insert(paths, pane.omp_session_file)
			pane_of[pane.omp_session_file] = pane.pane
		end
		local argv, stdin
		if windows then
			argv, stdin = powershell("last"), table.concat(paths, "\n")
		else
			argv = { "env", "LC_ALL=C", "awk", LAST_MESSAGE }
			table.move(paths, 1, #paths, #argv + 1, argv)
		end
		tern.process.run(argv, { stdin = stdin, timeout_ms = 60000 }):next(function(result, err)
			if err or result.status ~= 0 then
				ev:reply({ error = tostring(err or result.stderr) })
				return
			end
			local chats = {}
			for path, iso in string.gmatch(result.stdout, "([^\r\n]+)\r?\n([^\r\n]+)") do
				local at = unix(iso)
				if at then
					table.insert(chats, { pane = pane_of[path], at = at })
				end
			end
			ev:reply({ chats = chats })
		end)
	end)
	return nil
end

local function capital(word: string?): string?
	return word and string.upper(string.sub(word, 1, 1)) .. string.sub(word, 2)
end

local function limit_of(provider: string, limit)
	local amount, window = limit.amount, limit.window
	local used = amount.usedFraction or (amount.used and (amount.limit or 0) > 0 and amount.used / amount.limit)
	if not used then
		return nil
	end
	local hours = window and window.durationMs and window.durationMs / 3600000
	local at = window and window.resetsAt
	-- "anthropic:7d:fable" is the 7-day limit of one model.
	local prefix = if window then `{provider}:{window.id}:` else ""
	return {
		id = limit.id,
		label = limit.label,
		window = window and string.match(window.id or "", "^%d+%a$"),
		hours = if hours and hours >= 1 and hours % 1 == 0 then hours else nil,
		model = if window and string.sub(limit.id, 1, #prefix) == prefix then capital(string.sub(limit.id, #prefix + 1)) else nil,
		used = used,
		at = at and at // 1000,
	}
end

-- The resets an account has saved, or nil when its provider has none to give.
local function resets_of(report)
	local saved = report.resetCredits
	if not saved then
		return nil
	end
	local account = `{report.provider}/{report.metadata.credentialId}`
	local resets = {}
	for _, credit in saved.credits or {} do
		if credit.status == "available" then
			-- Where one is offered next, as Claude does, only that one can be spent.
			local offered = if saved.nextCreditId then credit.id == saved.nextCreditId and credit.usable else #resets == 0
			table.insert(resets, {
				clears = credit.clears or {},
				at = credit.expiresAt and unix(credit.expiresAt),
				target = if offered then `{account}:{credit.id}` else nil,
			})
		end
	end
	-- Some say only how many there are.
	for n = #resets + 1, saved.availableCount or 0 do
		table.insert(resets, { clears = {}, target = if n == 1 then account else nil })
	end
	return resets
end

-- Each account's limits and saved resets, as omp reports them. Those without limits are left out.
local function usage_accounts(json: string)
	local accounts = {}
	for _, report in tern.json.decode(json).reports do
		local limits = {}
		for _, limit in report.limits do
			table.insert(limits, limit_of(report.provider, limit))
		end
		if #limits > 0 then
			local who = report.metadata or {}
			table.insert(accounts, {
				provider = report.provider,
				who = who.email,
				plan = capital(who.subscriptionPlan or who.planType),
				read = report.fetchedAt // 1000,
				limits = limits,
				resets = resets_of(report),
			})
		end
	end
	return accounts
end

function ops.usage(data, ev)
	local function read()
		tern.process.run({ "omp", "usage", "--json" }, { timeout_ms = 60000 }):next(function(result, err)
			if err or result.status ~= 0 then
				ev:reply({ error = tostring(err or result.stderr) })
			else
				ev:reply({ accounts = usage_accounts(result.stdout) })
			end
		end)
	end
	if data.fresh then
		tern.process.run({ "omp", "usage", "invalidate" }, { timeout_ms = 60000 }):next(read)
	else
		read()
	end
	return nil
end

function ops.spend_reset(data, ev)
	tern.process.run({ "omp", "usage", "reset", data.target }, { timeout_ms = 120000 }):next(function(result, err)
		if err or result.status ~= 0 then
			ev:reply({ error = tostring(err or result.stderr) })
		else
			ev:reply({})
		end
	end)
	return nil
end

-- Copies chat.ts to omp's extensions, with its words in the user's language. New chats load it.
function ops.chat_half()
	local agent = join(home, ".omp", "agent")
	if not fs.exists(agent) then
		return {}
	end
	local asks = { omfg = true, rename = true, btw = true }
	local commands = {}
	for _, command in {
		{ name = "retry", icon = "redo", needs = "failure" },
		{ name = "omfg", icon = "rule", needs = "messages" },
		{ name = "branch", icon = "branch", needs = "messages" },
		{ name = "copy", icon = "copy", needs = "messages" },
		{ name = "rename", icon = "pencil", needs = "messages" },
		{ name = "btw", icon = "question" },
		{ name = "usage", icon = "gauge" },
		{ name = "tips", icon = "lightbulb" },
		{ name = "compact", icon = "compress", needs = "messages", more = true },
		{ name = "open", icon = "globe", needs = "messages", more = true },
		{ name = "export", icon = "export", needs = "messages", more = true },
		{ name = "advisor", icon = "advisor", more = true },
		{ name = "login", icon = "signIn", more = true },
		{ name = "settings", icon = "settings", more = true },
	} do
		command.label = tern.i18n.t(`actions.{command.name}`)
		if asks[command.name] then
			command.ask = tern.i18n.t(`actions.{command.name}_ask`)
			command.hint = tern.i18n.t(`actions.{command.name}_example`)
		end
		table.insert(commands, command)
	end
	local tips = {}
	for _, tip in {
		{ start = true, name = "aside", command = "btw" },
		{ start = true, name = "steps", say = "->", asks = true },
		{ start = true, name = "continue", say = ".", needs = "messages" },
		{ start = true, name = "deep", say = "ultrathink", asks = true },
		{ name = "quick", say = "chillax", asks = true },
		{ name = "share", say = "orchestrate", asks = true },
		{ name = "research", say = "workflowz", asks = true },
		{ name = "sift", say = "jevify", asks = true },
		{ start = true, name = "file", press = { "@" } },
		{ name = "other_model", press = { "^" } },
		{ start = true, name = "line" },
		{ start = true, name = "image" },
		{ start = true, name = "stop" },
		{ start = true, name = "again", press = { "up" } },
		{ start = true, name = "back", command = "branch" },
		{ name = "model", press = { "alt+p" } },
		{ name = "helpers", press = { "left", "left" } },
	} do
		table.insert(tips, {
			label = tern.i18n.t(`tips.{tip.name}`),
			key = tern.i18n.t(`tips.{tip.name}_key`),
			press = tip.press,
			command = tip.command,
			say = tip.say,
			ask = if tip.asks then tern.i18n.t(`tips.{tip.name}_ask`) else nil,
			hint = if tip.asks then tern.i18n.t(`tips.{tip.name}_example`) else nil,
			next = if tip.name == "steps" then tern.i18n.t("tips.steps_next") else nil,
			needs = tip.needs,
			start = tip.start,
		})
	end
	local words = tern.json.encode(tern.json.encode({
		more = tern.i18n.t("actions.more"),
		commands = commands,
		tips = tips,
		in_menu = tern.i18n.t("tips.in_menu"),
		in_more = tern.i18n.t("tips.in_more"),
		inference = tern.i18n.t("tips.inference"),
	}))
	local source = fs.read(join(tern.plugin.dir, "chat.ts"))
	local from, to = string.find(source, '"WORDS"', 1, true)
	source = string.sub(source, 1, from - 1) .. words .. string.sub(source, to + 1)
	local path = join(agent, "extensions", "simple-ui.ts")
	if not fs.exists(path) or fs.read(path) ~= source then
		fs.mkdir(join(agent, "extensions"))
		fs.write(path, source)
	end
	return {}
end

tern.on("message", function(ev, _cx)
	return ops[ev.data.op](ev.data, ev)
end)
