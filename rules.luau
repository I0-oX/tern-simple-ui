-- Rules the agent follows, one per file. omp reads those in a project's folder, in the folders
-- it is in and in the user's own, so where the file is says which chats a rule is for.
local fs = tern.fs
local t = tern.i18n.t

-- `kind`: "own" for one project, "group" for every one in a folder, "all" for every chat and
-- "shared" for a named group of rules, used by the projects that choose it. `locked`: the
-- project only uses that group, so its rules aren't changed from there.
type Place = { folder: string, kind: string, name: string?, id: string?, locked: boolean? }
type Rule = {
	path: string,
	title: string,
	text: string,
	words: string,
	alone: boolean,
	place: Place,
	simple: boolean,
	copy_of: string?,
}
-- `adds`: the project can also add, change and remove the group's rules.
type Member = { dir: string, adds: boolean }
type Group = { id: string, name: string, members: { Member } }

return function(env: { join: (...string) -> string, key: (string) -> string, home: string })
	local join, key = env.join, env.key
	local rules = {}
	-- omp has no folder for the rules of some projects only. So a named group's rules are kept
	-- here once, and each project that uses it gets copies among its own.
	local shared = join(env.home, ".omp", "agent", "rule-groups")
	local groups_file = join(shared, "groups.json")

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

	local function text_of(path: string): string
		return (string.gsub(fs.read(path), "\r\n", "\n"))
	end

	local function folder_name(dir: string): string
		return string.match(dir, "([^/\\]+)[/\\]*$") or dir
	end

	-- The first line of a copy says so, and of which group.
	local function copy_of(whole: string): string?
		return string.match(whole, "^%-%-%-\nrule_group: ([^\n]+)\n")
	end

	local function as_copy(whole: string, id: string): string
		local mark = `---\nrule_group: {id}\n`
		return if string.sub(whole, 1, 4) == "---\n" then mark .. string.sub(whole, 5) else `{mark}---\n\n{whole}`
	end

	local function without_mark(whole: string): string
		return if copy_of(whole) then (string.gsub(whole, "^%-%-%-\n[^\n]+\n", "---\n")) else whole
	end

	local function files(folder: string): { string }
		return if fs.exists(folder) then fs.list(folder) else {}
	end

	local function load_groups(): { Group }
		return if fs.exists(groups_file) then tern.json.decode(fs.read(groups_file)).groups else {}
	end

	local function save_groups(groups: { Group })
		fs.mkdir(shared)
		fs.write(groups_file, tern.json.encode({ groups = groups }))
	end

	local function group_by_id(groups: { Group }, id: string?): Group?
		for _, group in groups do
			if group.id == id then
				return group
			end
		end
		return nil
	end

	local function member(group: Group, dir: string): (Member?, number?)
		for i, one in group.members do
			if key(one.dir) == key(dir) then
				return one, i
			end
		end
		return nil
	end

	-- How many projects use it, besides `dir`. One whose folder is gone doesn't count.
	local function users(group: Group, dir: string?): number
		local count = 0
		for _, one in group.members do
			if (not dir or key(one.dir) ~= key(dir)) and fs.exists(one.dir) then
				count += 1
			end
		end
		return count
	end

	local function place_of(group: Group, dir: string): Place
		local one = member(group, dir)
		return { folder = join(shared, group.id), kind = "shared", name = group.name, id = group.id, locked = not (one and one.adds) }
	end

	-- Copies are kept out of what git would save: they belong to the group, not the project.
	local function hide_from_git(dir: string, id: string)
		local at = dir
		while at and not fs.exists(join(at, ".git", "HEAD")) do
			at = parent(at)
		end
		if not at then
			return
		end
		local path, line = join(at, ".git", "info", "exclude"), `**/.agents/rules/{id}--*.md`
		local text = if fs.exists(path) then fs.read(path) else ""
		if not string.find(`\n{string.gsub(text, "\r\n", "\n")}\n`, `\n{line}\n`, 1, true) then
			fs.mkdir(join(at, ".git", "info"))
			fs.write(path, `{text}{if text == "" or string.sub(text, -1) == "\n" then "" else "\n"}{line}\n`)
		end
	end

	-- Leaves in a project the copies in `wanted`, by file name, and no other of that group. A file
	-- without the mark is the user's, so it stays as it is.
	local function put_copies(dir: string, id: string, wanted: { [string]: string })
		local folder, mine = join(dir, ".agents", "rules"), {}
		for _, file in files(folder) do
			if string.match(file, "%.md$") then
				local text = fs.read(join(folder, file))
				if copy_of((string.gsub(text, "\r\n", "\n"))) ~= id then
					mine[file] = true
				elseif not wanted[file] then
					fs.remove(join(folder, file))
				elseif text == wanted[file] then
					mine[file] = true
				end
			end
		end
		if next(wanted) then
			hide_from_git(dir, id)
			fs.mkdir(folder)
		end
		for file, text in wanted do
			if not mine[file] then
				fs.write(join(folder, file), text)
			end
		end
	end

	-- Brings every project that uses a group up to date. One that can't be written to doesn't
	-- stop the rest; returns the names of those.
	function rules.sync(): string?
		local missed = {}
		for _, group in load_groups() do
			-- No rule or group name has two dashes in a row, so no two files share a name.
			local wanted, folder = {}, join(shared, group.id)
			for _, file in files(folder) do
				local name = string.match(file, "^(.+)%.mdc?$")
				if name then
					wanted[`{group.id}--{name}.md`] = as_copy(text_of(join(folder, file)), group.id)
				end
			end
			for _, one in group.members do
				if fs.exists(one.dir) and not pcall(put_copies, one.dir, group.id, wanted) then
					table.insert(missed, folder_name(one.dir))
				end
			end
		end
		return if #missed > 0 then table.concat(missed, ", ") else nil
	end

	local function read(place: Place, file: string): Rule?
		local path = join(place.folder, file)
		local whole = text_of(path)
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
			copy_of = copy_of(whole),
			-- One written by hand may say more than the questions here ask for.
			simple = string.find(head, "\nmade_by: simple-ui\n", 1, true) ~= nil and not string.find(body, "\n"),
		}
	end

	local ORDER = { own = 1, group = 2, shared = 3, all = 4 }

	-- The rules for `dir` that don't come from a group it uses.
	function rules.list(dir: string): { Rule }
		local found: { Rule }, named = {}, {}
		local groups = load_groups()
		for _, place in places(dir) do
			for _, file in files(place.folder) do
				local name = string.match(file, "^(.+)%.mdc?$")
				local rule = name and not named[name] and read(place, file)
				if rule then
					named[name] = true
					local group = group_by_id(groups, rule.copy_of)
					if group and place.kind == "group" and not member(group, dir) then
						-- A folder above uses the group, and so this one gets its rules too.
						rule.place = place_of(group, dir)
					end
					if not group or not member(group, dir) then
						table.insert(found, rule)
					end
				end
			end
		end
		table.sort(found, function(a, b)
			local one, other = ORDER[a.place.kind], ORDER[b.place.kind]
			return if one == other then a.path < b.path else one < other
		end)
		return found
	end

	-- The groups `dir` uses, with their rules.
	function rules.groups(dir: string)
		local found = {}
		for _, group in load_groups() do
			local one = member(group, dir)
			if one then
				local place, list = place_of(group, dir), {}
				for _, file in files(place.folder) do
					local rule = string.match(file, "%.mdc?$") and read(place, file)
					if rule then
						table.insert(list, rule)
					end
				end
				table.insert(found, { id = group.id, name = group.name, adds = one.adds, rules = list })
			end
		end
		return found
	end

	-- Home's own rules are for every chat, so it can't use a group for itself.
	function rules.can_group(dir: string): boolean
		return key(dir) ~= key(env.home)
	end

	-- When a rule steps in, if not always.
	function rules.when(rule: Rule): string?
		if rule.words ~= "" then
			return t("rules.words_only", { words = rule.words })
		end
		return if rule.alone then t("rules.alone_only") else nil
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

	-- Where a rule can go: this project, the groups it adds to, the folder it is in and every
	-- chat. One already somewhere else can stay there.
	local function choices(dir: string, rule: Rule?)
		local dirs = reach(dir)
		local list: { Place } = {}
		if dirs[1] then
			table.insert(list, { folder = join(dirs[1], ".agents", "rules"), kind = "own" })
		end
		for _, group in load_groups() do
			local place = place_of(group, dir)
			if not place.locked then
				table.insert(list, place)
			end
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
		if not path then
			return nil
		end
		local lists = { rules.list(dir) }
		for _, group in rules.groups(dir) do
			table.insert(lists, group.rules)
		end
		for _, list in lists do
			for _, rule in list do
				if rule.path == path then
					return rule
				end
			end
		end
		return nil
	end

	-- One that can be changed from `dir`.
	local function own(dir: string, path: string?): Rule?
		local rule = known(dir, path)
		return if rule and not rule.place.locked then rule else nil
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

	-- What a change answers, once every project has it.
	local function done()
		return { missed = rules.sync() }
	end

	function ops.rule(data)
		local rule = known(data.dir, data.path)
		if data.path and not rule then
			return { error = t("rules.gone") }
		end
		local group = rule and group_by_id(load_groups(), rule.place.id)
		return {
			rule = rule and {
				path = rule.path,
				title = rule.title,
				text = rule.text,
				words = rule.words,
				simple = rule.simple,
				where = rules.where(rule.place),
				group = group and { id = group.id, name = group.name, locked = rule.place.locked, others = users(group, data.dir) },
			},
			places = choices(data.dir, rule),
		}
	end

	function ops.rule_save(data)
		local rule = own(data.dir, data.path)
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
		return done()
	end

	function ops.rule_move(data)
		local rule = own(data.dir, data.path)
		if not rule or not allowed(data.dir, rule, data.folder) then
			return { error = t("rules.gone") }
		end
		if rule.place.folder ~= data.folder then
			fs.mkdir(data.folder)
			fs.write(unused(data.folder, string.match(rule.path, "([^/\\]+)%.mdc?$")), without_mark(text_of(rule.path)))
			fs.remove(rule.path)
		end
		return done()
	end

	function ops.rule_remove(data)
		local rule = own(data.dir, data.path)
		if rule then
			fs.remove(rule.path)
		end
		return done()
	end

	-- The groups `dir` doesn't use yet.
	function ops.rule_groups(data)
		local list = {}
		for _, group in load_groups() do
			if not member(group, data.dir) then
				local count = 0
				for _, file in files(join(shared, group.id)) do
					count += if string.match(file, "%.mdc?$") then 1 else 0
				end
				table.insert(list, { id = group.id, name = group.name, rules = count, projects = users(group) })
			end
		end
		return { groups = list }
	end

	function ops.rule_group(data)
		local group = group_by_id(load_groups(), data.id)
		local one = group and member(group, data.dir)
		if not one then
			return { error = t("rules.group_gone") }
		end
		return { id = group.id, name = group.name, adds = one.adds, others = users(group, data.dir) }
	end

	local function taken(groups: { Group }, name: string, but: string?): boolean
		for _, group in groups do
			if group.id ~= but and string.lower(group.name) == string.lower(name) then
				return true
			end
		end
		return false
	end

	function ops.rule_group_create(data)
		local groups = load_groups()
		if taken(groups, data.name) then
			return { error = t("rules.group_exists", { name = data.name }) }
		end
		local base = name_for(data.name)
		local id, count = base, 1
		while group_by_id(groups, id) or fs.exists(join(shared, id)) do
			count += 1
			id = `{base}-{count}`
		end
		fs.mkdir(join(shared, id))
		table.insert(groups, { id = id, name = data.name, members = { { dir = data.dir, adds = true } } })
		save_groups(groups)
		return {}
	end

	-- Also changes what a project that uses it already can do.
	function ops.rule_group_join(data)
		local groups = load_groups()
		local group = group_by_id(groups, data.id)
		if not group then
			return { error = t("rules.group_gone") }
		end
		local one = member(group, data.dir)
		if one then
			one.adds = data.adds
		else
			table.insert(group.members, { dir = data.dir, adds = data.adds })
		end
		save_groups(groups)
		return done()
	end

	function ops.rule_group_leave(data)
		local groups = load_groups()
		local group = group_by_id(groups, data.id)
		local at: number? = nil
		if group then
			at = select(2, member(group, data.dir))
		end
		if at then
			-- The copies go first: if they can't, the project still says it uses the group.
			if not pcall(put_copies, data.dir, group.id, {}) then
				return { missed = folder_name(data.dir) }
			end
			table.remove(group.members, at)
			save_groups(groups)
		end
		return {}
	end

	function ops.rule_group_rename(data)
		local groups = load_groups()
		local group = group_by_id(groups, data.id)
		if not group then
			return { error = t("rules.group_gone") }
		elseif taken(groups, data.name, group.id) then
			return { error = t("rules.group_exists", { name = data.name }) }
		end
		-- Its folder and the copies keep the first name, which nobody sees.
		group.name = data.name
		save_groups(groups)
		return {}
	end

	function ops.rule_group_remove(data)
		local groups = load_groups()
		for i, group in groups do
			if group.id == data.id then
				-- Without its originals, bringing the projects up to date takes the copies away.
				fs.remove(join(shared, group.id))
				local missed = rules.sync()
				table.remove(groups, i)
				save_groups(groups)
				return { missed = missed }
			end
		end
		return {}
	end

	-- Whatever changed while the plugin was off, as a project's folder put back.
	pcall(rules.sync)

	rules.ops = ops
	return rules
end
