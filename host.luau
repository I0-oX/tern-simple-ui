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

tern.on("message", function(ev, _cx)
	return ops[ev.data.op](ev.data, ev)
end)
