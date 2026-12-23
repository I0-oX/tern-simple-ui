-- Rules the agent follows, one per file. omp reads those in a project's folder, in the folders
-- it is in and in the user's own, so where the file is says which chats a rule is for.
local fs = tern.fs
local t = tern.i18n.t

-- `kind`: "own" for one project, "group" for every one in a folder, "all" for every chat.
type Place = { folder: string, kind: string, name: string? }
type Rule = { path: string, title: string, text: string, words: string, alone: boolean, place: Place, simple: boolean }

return function(env: { join: (...string) -> string, key: (string) -> string, home: string })
	local join, key = env.join, env.key
	local rules = {}

	local function parent(dir: string): string?
		return string.match(dir, "^(.+)[/\\][^/\\]+[/\\]*$")
	end

	-- The folders whose rules reach `dir`, itself first. omp goes up as far as the repository
	-- or, without one, home, whose own are the user's.
	local function reach(dir: string): { string }
		local dirs, at = {}, dir
		while at and key(at) ~= key(env.home) do
			table.insert(dirs, at)
			if fs.exists(join(at, ".git")) then
				return dirs
			end
			at = parent(at)
		end
		return if at then dirs else { dir }
	end

	-- In omp's order: of two rules with one name, the first counts. New ones go to .agents, as
	-- a project's .omp folder hides those above it.
	local function places(dir: string): { Place }
		local dirs = reach(dir)
		local found: { Place } = {
			{ folder = join(dir, ".omp", "rules"), kind = "own" },
			{ folder = join(env.home, ".omp", "agent", "rules"), kind = "all" },
		}
		for i, at in dirs do
			for _, name in { ".agent", ".agents" } do
				table.insert(found, {
					folder = join(at, name, "rules"),
					kind = if i == 1 then "own" else "group",
					name = if i == 1 then nil else string.match(at, "([^/\\]+)[/\\]*$"),
				})
			end
		end
		for _, name in { ".agent", ".agents" } do
			table.insert(found, { folder = join(env.home, name, "rules"), kind = "all" })
		end
		return found
	end

	local function read(place: Place, file: string): Rule?
		local path = join(place.folder, file)
		local whole = string.gsub(fs.read(path), "\r\n", "\n")
		local head, body = string.match(whole, "^%-%-%-\n(.-\n)%-%-%-\n?(.*)$")
		head, body = `\n{head or ""}`, string.match(body or whole, "^%s*(.-)%s*$")
		if body == "" or string.find(head, "\nenabled: *false") then
			return nil
		end
		-- omp's own rules say in short what they are for; a quoted one is JSON's way.
		local about = string.match(head, "\ndescription: *([^\n]+)\n")
		if about and string.sub(about, 1, 1) == '"' then
			local ok, plain = pcall(tern.json.decode, about)
			about = if ok then plain else about
		end
		return {
			path = path,
			title = about or body,
			text = body,
			words = string.gsub(string.match(head, "\nwords: '([^\n]*)'\n") or "", "''", "'"),
			-- It steps in while the agent writes, instead of being told from the start.
			alone = string.find(head, "\n%a*[cC]ondition:") ~= nil or string.find(head, "\nquestion:") ~= nil,
			place = place,
			-- One written by hand may say more than the questions here ask for.
			simple = string.find(head, "\nmade_by: simple-ui\n", 1, true) ~= nil and not string.find(body, "\n"),
		}
	end

	local ORDER = { own = 1, group = 2, all = 3 }

	function rules.list(dir: string): { Rule }
		local found: { Rule }, named = {}, {}
		for at, place in places(dir) do
			for _, file in if fs.exists(place.folder) then fs.list(place.folder) else {} do
				local name = string.match(file, "^(.+)%.mdc?$")
				local rule = name and not named[name] and read(place, file)
				if rule then
					named[name] = true
					table.insert(found, rule)
				end
			end
		end
		table.sort(found, function(a, b)
			local one, other = ORDER[a.place.kind], ORDER[b.place.kind]
			return if one == other then a.path < b.path else one < other
		end)
		return found
	end

	-- Where a rule applies and, if not always, when.
	function rules.detail(rule: Rule): string
		local where = rules.where(rule.place)
		if rule.words ~= "" then
			return t("rules.on_words", { where = where, words = rule.words })
		end
		return if rule.alone then t("rules.on_its_own", { where = where }) else where
	end

	function rules.where(place: Place): string
		return t(`rules.{place.kind}`, { name = place.name or "" })
	end

	-- Where a rule can go: this project, the folder it is in and every chat. One already
	-- somewhere else can stay there.
	local function choices(dir: string, rule: Rule?)
		local dirs = reach(dir)
		local list: { Place } = {}
		if dirs[1] then
			table.insert(list, { folder = join(dirs[1], ".agents", "rules"), kind = "own" })
		end
		if dirs[2] then
			table.insert(list, { folder = join(dirs[2], ".agents", "rules"), kind = "group", name = string.match(dirs[2], "([^/\\]+)$") })
		end
		table.insert(list, { folder = join(env.home, ".omp", "agent", "rules"), kind = "all" })
		local answer, placed = {}, rule == nil
		for _, place in list do
			local current = rule ~= nil and rule.place.kind == place.kind and rule.place.name == place.name
			placed = placed or current
			table.insert(answer, { folder = if current then rule.place.folder else place.folder, label = rules.where(place), current = current })
		end
		if not placed then
			table.insert(answer, #answer, { folder = rule.place.folder, label = rules.where(rule.place), current = true })
		end
		return answer
	end

	local function known(dir: string, path: string?): Rule?
		for _, rule in if path then rules.list(dir) else {} do
			if rule.path == path then
				return rule
			end
		end
		return nil
	end

	-- Matches whole words, in any case. JavaScript's \b takes accented letters for spaces.
	local function condition(words: string): string?
		local parts = {}
		for word in string.gmatch(words, "[^,]+") do
			word = string.match(word, "^%s*(.-)%s*$")
			if word ~= "" then
				table.insert(parts, (string.gsub(word, "[%^%$%.%*%+%?%(%)%[%]{}|\\/]", "\\%0")))
			end
		end
		return if #parts > 0 then `(?i)(?<![0-9A-Za-zÀ-ÿ_])(?:{table.concat(parts, "|")})(?![0-9A-Za-zÀ-ÿ_])` else nil
	end

	local function quoted(text: string): string
		return `'{string.gsub(text, "'", "''")}'`
	end

	-- omp shows a rule's file name when it steps in, so it is made from the rule.
	local function name_for(text: string): string
		local name = string.gsub(string.lower(text), "[%s%c%p]+", "-")
		local cut = utf8.offset(name, 50)
		name = string.match(if cut then string.sub(name, 1, cut - 1) else name, "^%-*(.-)%-*$")
		return if name == "" then "rule" else name
	end

	local function unused(folder: string, name: string): string
		local file, count = `{name}.md`, 1
		while fs.exists(join(folder, file)) do
			count += 1
			file = `{name}-{count}.md`
		end
		return join(folder, file)
	end

	local function allowed(dir: string, rule: Rule?, folder: string): boolean
		for _, place in choices(dir, rule) do
			if place.folder == folder then
				return true
			end
		end
		return false
	end

	local ops = {}

	function ops.rule(data)
		local rule = known(data.dir, data.path)
		if data.path and not rule then
			return { error = t("rules.gone") }
		end
		return {
			rule = rule and { path = rule.path, title = rule.title, text = rule.text, words = rule.words, simple = rule.simple, where = rules.where(rule.place) },
			places = choices(data.dir, rule),
		}
	end

	function ops.rule_save(data)
		local rule = known(data.dir, data.path)
		if not rule and (data.path or not allowed(data.dir, nil, data.folder)) then
			return { error = t("rules.gone") }
		end
		local when = condition(data.words)
		-- With words, omp stops the agent as it writes one; `always` keeps it so for the whole chat.
		local head = if when
			then `words: {quoted(data.words)}\ncondition: {quoted(when)}\nrepeatMode: always`
			else "alwaysApply: true"
		if not rule then
			fs.mkdir(data.folder)
		end
		local path = if rule then rule.path else unused(data.folder, name_for(data.text))
		fs.write(path, `---\nmade_by: simple-ui\n{head}\n---\n\n{data.text}\n`)
		return {}
	end

	function ops.rule_move(data)
		local rule = known(data.dir, data.path)
		if not rule or not allowed(data.dir, rule, data.folder) then
			return { error = t("rules.gone") }
		end
		if rule.place.folder ~= data.folder then
			fs.mkdir(data.folder)
			fs.write(unused(data.folder, string.match(rule.path, "([^/\\]+)%.mdc?$")), fs.read(rule.path))
			fs.remove(rule.path)
		end
		return {}
	end

	function ops.rule_remove(data)
		local rule = known(data.dir, data.path)
		if rule then
			fs.remove(rule.path)
		end
		return {}
	end

	rules.ops = ops
	return rules
end
