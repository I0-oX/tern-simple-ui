-- Projects are folders in Documents/Projects. A project's instructions are its
-- AGENTS.md, which the agent reads at the start of every chat in the folder.
local fs = tern.fs

local home = tern.getenv("HOME") or tern.getenv("USERPROFILE")
local root = `{home}/Documents/Projects`

local function instructions(name: string): string
	return `{root}/{name}/AGENTS.md`
end

local ops = {}

function ops.list()
	return { root = root, names = if fs.exists(root) then fs.list(root) else {} }
end

function ops.create(data)
	local dir = `{root}/{data.name}`
	if fs.exists(dir) then
		return { error = tern.i18n.t("projects.exists", { name = data.name }) }
	end
	fs.mkdir(dir)
	if data.about ~= "" then
		fs.write(instructions(data.name), `# {data.name}\n\n{data.about}\n`)
	end
	return { dir = dir }
end

function ops.instructions(data)
	local path = instructions(data.name)
	if not fs.exists(path) then
		fs.write(path, `# {data.name}\n\n`)
	end
	return { path = path }
end

local sessions = `{home}/.omp/agent/sessions`

-- omp keeps a folder's chats in one directory, named after the folder with dashes
-- for slashes, relative to home when inside it.
local function chat_dir(cwd: string): string
	local path = if string.sub(cwd, 1, #home + 1) == home .. "/" then string.sub(cwd, #home + 1) else cwd
	return `{sessions}/{string.gsub(path, "/", "-")}`
end

local function unix(iso: string): number?
	local year, month, day, hour, min, sec = string.match(iso, "^(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
	return year and os.time({ year = year, month = month, day = day, hour = hour, min = min, sec = sec })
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
-- never got a message.
local function read_chat(path: string, first: string, second: string, dirs)
	local ok, title, session = pcall(function()
		return tern.json.decode(first), tern.json.decode(second)
	end)
	if not ok or title.type ~= "title" or (title.title or "") == "" or not dirs[session.cwd] then
		return nil
	end
	return { path = path, cwd = session.cwd, title = without_icon(title.title), at = unix(title.updatedAt) or 0 }
end

-- Chats run to many megabytes, so awk reads just their first two lines.
function ops.chats(data, ev)
	local argv = { "awk", "FNR == 1 { first = $0 } FNR == 2 { print FILENAME; print first; print; nextfile }" }
	local dirs = {}
	for _, cwd in data.dirs do
		dirs[cwd] = true
		local dir = chat_dir(cwd)
		if fs.exists(dir) then
			for _, name in fs.list(dir) do
				if string.match(name, "%.jsonl$") then
					table.insert(argv, `{dir}/{name}`)
				end
			end
		end
	end
	if #argv == 2 then
		return { chats = {} }
	end
	tern.process.run(argv, { timeout_ms = 10000 }):next(function(result, err)
		if err or result.status ~= 0 then
			ev:reply({ error = tostring(err or result.stderr) })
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
		table.sort(chats, function(a, b)
			return a.at > b.at
		end)
		ev:reply({ chats = chats, now = os.time() })
	end)
	return nil
end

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
			local name = string.match(item.path, "([^/]+)/*$") or item.path
			local kind = string.lower(string.match(name, "%.(%w+)$") or "")
			table.insert(items, { id = item.id, label = name, icon = icons[kind] or "file", title = item.path, close = tern.i18n.t("files.close", { name = name }) })
		end
		return { main = tern.ui.node("col", {}, { tern.ui.node("tabs", { key = "files", items = items, active = state.active }) }) }
	end,
	title = function()
		return tern.i18n.t("sidebar.files")
	end,
	event = function(_state, ev, cx)
		if ev.ev == "select" then
			cx:open(`simple-ui://show/{ev.item}`)
		elseif ev.act == "close-tab" then
			cx:open(`simple-ui://close/{ev.value}`)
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
-- where a warning already showing stays. Only Linux says so in a file; elsewhere never.
function ops.memory()
	if not fs.exists("/proc/meminfo") then
		return { low = false, tight = false }
	end
	local kb = {}
	for name, value in string.gmatch(fs.read("/proc/meminfo"), "(%w+):%s+(%d+)") do
		kb[name] = tonumber(value)
	end
	local free = kb.MemAvailable / kb.MemTotal
	local swap_full = kb.SwapTotal > 0 and kb.SwapFree / kb.SwapTotal < 0.1
	return { low = free < 0.1 or (free < 0.2 and swap_full), tight = free < 0.2 }
end

-- Programs a chat started that still run (a server, a build) would die with it. The
-- assistant's own helpers don't count.
local function has_programs(pid: number, children): boolean
	for _, child in children[pid] or {} do
		local helper = string.find(child.args, "__omp_worker", 1, true) or string.find(child.args, "/omp-python-runner-", 1, true)
		if not helper or has_programs(child.pid, children) then
			return true
		end
	end
	return false
end

-- Tern puts any chat to sleep when told to, even one at work or with nothing saved to wake
-- from, so what may sleep is decided here.
function ops.sleep(data, ev)
	if #data.chats == 0 then
		return { slept = 0 }
	end
	local asked = {}
	for _, chat in data.chats do
		asked[chat.pane] = chat.pid
	end
	tern.process.run({ "ps", "-eo", "pid=,ppid=,args=" }, { timeout_ms = 10000 }):next(function(ps, ps_err)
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
			-- Tern still refuses some, such as a chat whose folder is gone, so only its yes counts.
			local slept, waiting = 0, 1
			local function finish()
				waiting -= 1
				if waiting == 0 then
					ev:reply({ slept = slept })
				end
			end
			for _, pane in tern.json.decode(seen.stdout).panes do
				local pid = asked[pane.pane]
				if
					pid
					and pane.can_sleep
					and not pane.working
					and not pane.keep_awake
					and pane.quiet_ms >= data.quiet_ms
					and fs.exists(pane.omp_session_file or "")
					and not has_programs(pid, children)
				then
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
	end)
	return nil
end

tern.on("message", function(ev, _cx)
	return ops[ev.data.op](ev.data, ev)
end)
