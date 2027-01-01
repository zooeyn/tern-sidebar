-- The window half: works out what the panel shows, and acts on its clicks.
-- side.luau only draws the model it is given.

local links = require("./links")
local rows = require("./rows")

local MOUNT = "chats"
local POLL_MS = 1000

-- Rows marked unread by hand, by row key: a tab's own row, and each split chat's row.
-- Kept across reloads and restarts.
local marked: { [string]: boolean } = tern.kv.get("marked") or {}
-- Sessions folded in this panel, by session id. Tern's own list folds separately.
local collapsed: { [string]: boolean } = tern.kv.get("collapsed") or {}
-- Where new tabs start, by session id. Tern itself starts one in the focused tab's folder,
-- which is a worktree once a chat has moved into it.
local folders: { [string]: string } = tern.kv.get("folders") or {}
-- Chats with an unsent message, by pane id. Kept because a sleeping chat can't be read:
-- it holds on to what it showed last. Only whether there is one, never its text.
local drafts: { [string]: boolean } = tern.kv.get("drafts") or {}
-- The section under the list: hidden or not, and which of its groups are folded.
local section: { hidden: boolean, folded: { [string]: boolean } } = tern.kv.get("section")
	or { hidden = false, folded = { mentioned = true } }
-- From the settings window. `open` is what a click on a link does, "tern" (a split) or "browser";
-- `off` has the drawer's groups that are turned off.
-- `linear` sends pull requests to Linear's diff.
local settings: { open: string, drawer: boolean, linear: boolean?, off: { [string]: boolean } } = tern.kv.get("settings")
	or { open = "browser", drawer = true, off = {} }
local GROUPS = {
	{ "tickets", "Tickets" }, { "stack", "PR stacks" }, { "prs", "Pull requests" },
	{ "links", "Links" }, { "files", "Files" }, { "mentioned", "Mentioned" },
}
local last_tab: number? = nil
local last_model = ""

-- The tab under the pointer and what its programs use, measured only while it is hovered.
local USAGE_MS = 2000
local TERN = tern.getenv("TERN_EXE") or "/Applications/Tern.app/Contents/MacOS/tern"
local HOME = tern.getenv("HOME") or ""
local hovered: string? = nil
local hover_run = 0 -- goes up with every hover, so an older one's callbacks stop
local usage: { id: string, cpu: string, memory: string, path: string? }? = nil
local pids: { [number]: number | false } = {} -- a pane's program; false when it has none

local function set_marked(row: string, on: boolean)
	if (marked[row] == true) == on then
		return
	end
	marked[row] = if on then true else nil
	tern.kv.set("marked", marked)
end

-- Drops every mark a tab owns, including the rows of its split chats.
local function clear_tab_marks(tab: number)
	local gone = {}
	for key in marked do
		if rows.parse_row_key(key) == tab then
			table.insert(gone, key)
		end
	end
	for _, key in gone do
		set_marked(key, false)
	end
end

-- Carries a tab's own mark and its split chat rows over to the tab's new id.
local function move_tab_marks(from: number, to: number)
	local moved = {}
	for key in marked do
		local tab, pane = rows.parse_row_key(key)
		if tab == from then
			table.insert(moved, { key = key, pane = pane })
		end
	end
	for _, entry in moved do
		set_marked(entry.key, false)
		set_marked(rows.row_key(to, entry.pane), true)
	end
end

local function label_of(tab): string
	local label = if tab.name and tab.name ~= "" then tab.name else tab.title
	label = string.gsub(label, "\u{200B}", "") -- the unread-dot plugin's tag
	if string.sub(label, 1, 1) == "/" then
		label = string.match(label, "([^/]+)/*$") or label
	end
	return if label == "" then tab.program else label
end

local function short_path(path: string): string
	return if HOME ~= "" and string.sub(path, 1, #HOME) == HOME then "~" .. string.sub(path, #HOME + 1) else path
end

-- Whether anything is in a chat's message box, text or attachments; nil when it can't be read.
local function has_draft(cx, pane: number): boolean?
	local ok, surface = pcall(function()
		return cx.session:surface(pane, { root = "dock.composer.editor" })
	end)
	if not ok or type(surface) ~= "table" then
		return nil
	end
	local found, read = false, false
	local function walk(node)
		local props = node.p or {}
		if node.k == "editor" then
			read = true
			found = found or string.find(props.text or "", "%S") ~= nil
		elseif props.composerPart == "attachments" then
			found = found or #(node.c or {}) > 0
		end
		for _, child in node.c or {} do
			walk(child)
		end
	end
	for _, region in { "main", "dock", "layer" } do
		if surface[region] then
			walk(surface[region])
		end
	end
	return if read then found else nil
end

local function read_drafts(cx, panes)
	if #panes == 0 then
		return -- still starting
	end
	local now, changed = {}, false
	for _, p in panes do
		if p.kind == "agent" then
			local key = tostring(p.pane)
			local draft = has_draft(cx, p.pane)
			if draft == nil then
				draft = drafts[key] == true
			end
			if draft then
				now[key] = true
				changed = changed or not drafts[key]
			end
		end
	end
	for key in drafts do
		changed = changed or not now[key]
	end
	if changed then
		drafts = now
		tern.kv.set("drafts", drafts)
	end
end

local refresh -- below

-- The tabs you were on, oldest first, and where in it you are now. Like a browser's history:
-- going back keeps what is ahead, and going anywhere else drops it.
local TRAIL_MAX = 50
local trail: { number } = {}
local trail_at = 0

local function visit(tab: number)
	if trail[trail_at] == tab then
		return -- also when back or forward came here
	end
	for i = #trail, trail_at + 1, -1 do
		table.remove(trail, i)
	end
	table.insert(trail, tab)
	if #trail > TRAIL_MAX then
		table.remove(trail, 1)
	end
	trail_at = #trail
end

-- The nearest tab that way (-1 back, 1 forward) that is still open and isn't the current one.
local function trail_step(tabs, by: number)
	local i = trail_at + by
	while trail[i] do
		if trail[i] ~= trail[trail_at] then
			for _, tab in tabs do
				if tab.id == trail[i] then
					return tab, i
				end
			end
		end
		i += by
	end
	return nil, nil
end

local function travel(cx, by: number)
	local tab, i = trail_step(cx.session:tabs(), by)
	if tab and i then
		trail_at = i
		cx.layout:focus(tab.pane)
	end
end

-- The split a tab's link belongs to: the one in front if it is a chat, else its first chat.
local function chat_of(tab, panes)
	local first = nil
	for _, p in panes do
		if p.tab == tab.id and p.kind == "agent" then
			if p.pane == tab.pane then
				return p
			end
			first = first or p
		end
	end
	return first
end

local PICTURES = { png = true, jpg = true, jpeg = true, gif = true, svg = true, webp = true }

-- What the section under the list shows for the chat in front. An item's id says how to open it:
-- "pr", "ticket", "url" or "file", and which.
local function section_of(tab, chat)
	local prs, tickets = links.get(chat.pane)
	local said_prs, said_tickets, urls = links.said(chat.pane, chat.cwd or "")
	local groups = {}
	local listed = {}
	local function group(id: string, name: string, all: { any })
		if settings.off[string.match(id, "^%a+")] then
			return
		end
		local items = {}
		for _, item in all do
			if not listed[item.id] then -- the same one twice would take the whole panel down
				listed[item.id] = true
				table.insert(items, item)
			end
		end
		if #items > 0 then
			table.insert(groups, { id = id, name = name, folded = section.folded[id] == true, items = items })
		end
	end
	-- Stacks show their pull requests, so the other groups don't.
	local own, stacked = {}, {}
	for _, pr in prs do
		own[pr.url] = true
	end
	local function add_prs(items, list)
		for _, pr in list do
			if stacked[pr.url] then
				continue
			end
			table.insert(items, {
				id = "pr " .. pr.url, label = "#" .. pr.number .. " " .. pr.title, state = pr.state, badge = pr.badge, hint = pr.line,
			})
		end
		return items
	end
	local function add_tickets(items, list, its_prs)
		for _, ticket in list do
			local diff = nil
			for _, pr in its_prs do
				diff = diff or (pr.ticket == ticket.id and pr.url) or nil
			end
			table.insert(items, {
				id = "ticket " .. ticket.id, diff = diff,
				label = ticket.id .. (if ticket.title ~= "" then " " .. ticket.title else ""),
			})
		end
		return items
	end
	local sites = {}
	for _, link in urls do
		local short = string.gsub(string.gsub(link.url, "^https?://", ""), "^www%.", "")
		local host = string.match(short, "^[^/?#]+") or short
		table.insert(sites, {
			id = "url " .. link.url, label = if link.title ~= "" then link.title else string.gsub(short, "/$", ""),
			site = if link.title ~= "" then host else nil, hint = link.url,
		})
	end
	group("tickets", "Tickets", add_tickets({}, tickets, prs))
	local stacks = if settings.off.stack then {} else links.stacks(chat.pane) -- or the chat's own go under Pull requests
	for i, stack in stacks do
		local items = {}
		for _, row in stack do
			local pr = row.pr
			stacked[pr.url] = true
			table.insert(items, {
				id = "pr " .. pr.url, number = "#" .. pr.number, state = pr.state, rail = row.rail, own = own[pr.url] == true,
				-- no room for "feat(server): "
				label = string.match(pr.title, "^%l+%b():%s*(.+)$") or string.match(pr.title, "^feat:%s*(.+)$")
					or string.match(pr.title, "^fix:%s*(.+)$") or string.match(pr.title, "^chore:%s*(.+)$") or pr.title,
				hint = "#" .. pr.number .. " " .. pr.title .. "\n" .. string.upper(string.sub(pr.state, 1, 1)) .. string.sub(pr.state, 2)
					.. (if pr.line ~= "" then " · " .. pr.line else ""),
			})
		end
		group("stack" .. i, "PR stack", items)
	end
	group("prs", "Pull requests", add_prs({}, prs))
	group("links", "Links", sites)
	local files = {}
	for _, file in links.files(chat.pane) do
		if file.url then
			table.insert(files, {
				id = "url " .. file.url, label = if file.title ~= "" then file.title else "Artifact", icon = "globe", site = "claude.ai", hint = file.url,
			})
		else
			local folder, name = string.match(file.path, "([^/]*)/([^/]+)$")
			local kind = string.lower(string.match(name, "%.(%w+)$") or "")
			table.insert(files, {
				id = "file " .. file.path, label = name, site = folder, hint = short_path(file.path),
				icon = if kind == "pdf" then "file-pdf" elseif PICTURES[kind] then "file-image" else "file",
			})
		end
	end
	group("files", "Files", files)
	group("mentioned", "Mentioned", add_prs(add_tickets({}, said_tickets, said_prs), said_prs))
	return { tab = tostring(tab.id), hidden = section.hidden, groups = groups }
end

local function fold_section(_cx, _tab, group: string)
	if group == "" then
		section.hidden = not section.hidden
	else
		section.folded[group] = not section.folded[group]
	end
	tern.kv.set("section", section)
end

local function panes_in(panes, tab_id: number)
	local list = {}
	for _, p in panes do
		if p.tab == tab_id then
			table.insert(list, p)
		end
	end
	return list
end

-- The pane a tab itself is: its left/top leaf in the split tree, not tab.pane,
-- which is the focused pane. A split chat in front must not take the tab's row.
local function primary_pane(cx, tab, list)
	local ok, layout = pcall(function()
		return cx.session:layout(tab.id)
	end)
	local node = if ok and type(layout) == "table" then layout.root else nil
	while type(node) == "table" and node.pane == nil do
		node = node[1] or node[2]
	end
	local id = if type(node) == "table" then node.pane else nil
	for _, p in list do
		if p.pane == id then
			return p
		end
	end
	return if #list > 0 then list[1] else nil
end

local function tab_label(tab, primary): string
	if tab.name and tab.name ~= "" then
		return label_of(tab)
	end
	if primary then
		local label = label_of(primary)
		if label and label ~= "" then
			return label
		end
	end
	return label_of(tab) or ""
end

-- The chat a tab's own row stands for, and the agent chats that get a row of their own.
-- A chat sharing the tab's label, or split beside a non-browser block (a file or viewer
-- the chat opened), folds into the tab's row instead of duplicating it.
local function tab_chats(tab, primary, list)
	local agents = {}
	for _, p in list do
		if p.kind == "agent" then
			table.insert(agents, p)
		end
	end
	local base = nil
	if primary and primary.kind == "agent" then
		base = primary
	elseif #agents > 0 then
		if not primary or primary.kind ~= "browser" then
			base = agents[1]
		else
			local top = tab_label(tab, primary)
			for _, p in agents do
				if (label_of(p) or "") == top then
					base = p
					break
				end
			end
		end
	end
	local extra = {}
	for _, p in agents do
		if not base or p.pane ~= base.pane then
			table.insert(extra, p)
		end
	end
	return base, extra
end

local function build(cx)
	local agent: { [number]: string } = {}
	local asleep: { [number]: boolean } = {}
	local pid: { [number]: number? } = {}
	for _, a in cx.agents:list() do
		agent[a.pane] = a.state
		pid[a.pane] = a.pid
		-- Tern stops a sleeping chat's program. One on another computer never has a pid here.
		asleep[a.pane] = a.pid == nil and a.state == "idle" and (a.host or 0) == 0
	end

	local panes = cx.session:panes()
	read_drafts(cx, panes)

	-- Per split: its own state, unread mark and draft, so it can have its own row.
	local function pane_info(p)
		local state = agent[p.pane]
		local program = p.at_prompt == false and p.exited == nil
		return {
			alert = p.alert == true,
			draft = drafts[tostring(p.pane)] == true,
			running = p.running ~= nil or program,
			state = if state == "waiting_input" then "waiting"
				elseif state == "working" or p.busy then "working" else "",
		}
	end

	local by_tab: { [number]: { any } } = {}
	for _, p in panes do
		if p.tab then
			by_tab[p.tab] = by_tab[p.tab] or {}
			table.insert(by_tab[p.tab], p)
		end
	end

	local chats = {}
	for _, p in panes do
		if p.kind == "agent" then
			table.insert(chats, {
				pane = tostring(p.pane), pid = pid[p.pane], cwd = p.cwd or "", title = p.title or "",
				busy = agent[p.pane] == "working" or p.busy == true,
			})
		end
	end
	local focused = cx.session:focused()
	local front, front_tab = nil, nil
	for _, tab in cx.session:tabs() do
		for _, p in by_tab[tab.id] or {} do
			if p.pane == focused then
				front_tab = tab
				front = if p.kind == "agent" then p else chat_of(tab, panes)
				break
			end
		end
		if front_tab then
			break
		end
	end
	links.update(chats, if front and settings.drawer then front.pane else nil, refresh)

	local groups, by_id = {}, {}
	for _, s in cx.sessions:list() do
		local id = tostring(s.id)
		local group = { id = id, name = s.name, locked = s.locked, current = s.current, collapsed = collapsed[id] == true, tabs = {} }
		by_id[s.id] = group
		table.insert(groups, group)
	end

	local tabs = cx.session:tabs()
	table.sort(tabs, function(a, b)
		return a.position < b.position
	end)
	for _, tab in tabs do
		local group = by_id[tab.session]
		if group then
			local tab_panes = by_tab[tab.id] or {}
			local primary = primary_pane(cx, tab, tab_panes)
			local base, extra = tab_chats(tab, primary, tab_panes)
			local folded = base ~= nil and (primary == nil or primary.kind ~= "agent")
			-- Closing asks if anything in the tab is still running.
			local running = false
			for _, p in tab_panes do
				running = running or pane_info(p).running
			end

			local row = function(chat, info, label, path, keys, active, pane: number?)
				local prs, tickets = {}, {}
				if chat then
					prs, tickets = links.get(chat.pane)
				end
				local row_id = rows.row_key(tab.id, pane)
				table.insert(group.tabs, {
					id = tostring(tab.id),
					label = label,
					color = if pane == nil then (tab.color or "") else "",
					state = info.state,
					path = path,
					keys = keys,
					running = info.running or info.state ~= "", -- closing asks first
					unread = info.alert or marked[row_id] == true,
					active = active,
					draft = info.draft and not active, -- not while you are typing it
					chat = chat ~= nil,
					asleep = chat ~= nil and asleep[chat.pane] == true,
					prs = prs,
					tickets = tickets,
					splitChild = pane,
				})
			end

			-- The tab's own row. If its main pane is a chat, or a chat was folded into it,
			-- that chat is represented here and not repeated below. Otherwise it shows the
			-- tab's non-chat panes only.
			local t
			if base then
				t = pane_info(base)
				t.running = running
			else
				t = { alert = false, state = "", running = running, draft = false }
				for _, p in tab_panes do
					if p.kind ~= "agent" then
						local pi = pane_info(p)
						t.alert = t.alert or pi.alert
						t.draft = t.draft or pi.draft
						if pi.state == "waiting" then
							t.state = "waiting"
						elseif pi.state == "working" and t.state == "" then
							t.state = "working"
						end
					end
				end
			end
			local label = if base and folded then label_of(base) or "" else tab_label(tab, primary)
			local path = if base then base.cwd or (primary and primary.cwd) or tab.cwd or ""
				else (primary and primary.cwd) or tab.cwd or ""
			row(base, t, label, short_path(path),
				if group.current and tab.position <= 9 then "⌘" .. tab.position else "",
				if base then base.pane == focused else primary ~= nil and primary.pane == focused)

			-- One row for every other agent chat split into this tab.
			for _, p in extra do
				local pi = pane_info(p)
				row(p, pi, label_of(p) or "", short_path(p.cwd or tab.cwd or ""), "", p.pane == focused, p.pane)
			end
		end
	end
	local back, ahead = trail_step(tabs, -1), trail_step(tabs, 1)
	return {
		groups = groups, usage = usage, section = if front and settings.drawer then section_of(front_tab, front) else nil,
		back = if back then label_of(back) else "", forward = if ahead then label_of(ahead) else "",
	}
end

function refresh(cx)
	local model = build(cx)
	local encoded = tern.json.encode(model)
	if encoded ~= last_model then
		last_model = encoded
		tern.ui.update(MOUNT, model)
	end
end

local function find(list, id: number)
	for _, item in list do
		if item.id == id then
			return item
		end
	end
	return nil
end

local function panes_of(cx, tab: number)
	local panes = {}
	for _, p in cx.session:panes() do
		if p.tab == tab then
			table.insert(panes, p)
		end
	end
	return panes
end

local function megabytes(bytes: number): string
	local mb = bytes / 1048576
	if mb >= 1024 then
		return string.format("%.1f GB", mb / 1024)
	end
	return string.format(if mb < 10 then "%.1f MB" else "%.0f MB", mb)
end

-- Adds up a tab's programs and everything they started, then again every USAGE_MS.
local function measure(cx, tab: number, run: number, row_id: string?)
	if run ~= hover_run then
		return
	end
	local roots, missing = {}, nil
	for _, p in panes_of(cx, tab) do
		local pid = pids[p.pane]
		if pid == nil then
			missing = p.pane
		elseif pid then
			table.insert(roots, { pane = p.pane, pid = pid })
		end
	end
	if missing then
		tern.process.run({ TERN, "process", tostring(missing), "--json" }, { timeout_ms = 3000 }, function(result, later)
			local ok, info = pcall(tern.json.decode, result.stdout)
			pids[missing] = if result.status == 0 and ok and type(info.child) == "table" then info.child.pid else false
			if later then
				measure(later, tab, run, row_id)
			end
		end)
		return
	end
	if #roots == 0 then
		return
	end
	cx.procs:list({ limit = 5000 }):next(function(list, _err, later)
		if run ~= hover_run then
			return
		end
		-- Set before anything can fail, so one bad listing doesn't end the readings.
		tern.timer(USAGE_MS, function(again)
			if again then
				measure(again, tab, run, row_id)
			end
		end)
		if not list or not later then
			return
		end
		local by_pid, children = {}, {}
		for _, p in list.processes do
			by_pid[p.pid] = p
			if type(p.parent) == "number" then
				children[p.parent] = children[p.parent] or {}
				table.insert(children[p.parent], p.pid)
			end
		end
		local cpu, memory, seen, stack = 0, 0, {}, {}
		-- Claude's own folder: it can move, into a worktree say, without Tern noticing.
		local shown = find(later.session:tabs(), tab)
		local in_shown, path = {}, nil
		for _, root in roots do
			if by_pid[root.pid] then
				table.insert(stack, root.pid)
				in_shown[root.pid] = shown ~= nil and shown.pane == root.pane
			else
				pids[root.pane] = nil -- restarted: look it up again next time
			end
		end
		while #stack > 0 do
			local pid = table.remove(stack) :: number
			local p = by_pid[pid]
			if p and not seen[pid] then
				seen[pid] = true
				cpu += p.cpu
				memory += p.memory
				if in_shown[pid] and not path and p.name == "claude" and p.cwd then
					path = short_path(p.cwd)
				end
				for _, child in children[pid] or {} do
					in_shown[child] = in_shown[pid]
					table.insert(stack, child)
				end
			end
		end
		usage = { id = row_id or tostring(tab), cpu = string.format("%.1f%%", cpu), memory = megabytes(memory), path = path }
		refresh(later)
	end)
end

-- Measures at once, not after a short tern.timer: those can fire seconds late while
-- nothing else wakes the window, which left the card without numbers.
local function hover(cx, tab, row_id)
	hovered = row_id or tostring(tab.id)
	hover_run += 1
	usage = nil
	links.freshen()
	measure(cx, tab.id, hover_run, row_id)
end

local function unhover(_cx, tab, row_id)
	local key = row_id or tostring(tab.id)
	if hovered == key then
		hovered = nil
		hover_run += 1
		usage = nil
	end
end

local function mark_read(cx, tab, row_id, pane_id)
	set_marked(row_id or rows.row_key(tab.id, pane_id), false)
	if pane_id == nil then
		clear_tab_marks(tab.id) -- a tab read by hand takes its split rows with it
	end
	for _, p in panes_of(cx, tab.id) do
		if p.alert and (pane_id == nil or p.pane == pane_id) then
			cx.session:clear_alert(p.pane)
		end
	end
end

local function full_path(path: string): string
	return if path == "~" or string.sub(path, 1, 2) == "~/" then HOME .. string.sub(path, 2) else path
end

-- Opens a tab in the session's own folder, running what the new_blocks setting says. False when
-- the session has no folder, or the setting is to ask: the built-in command does those.
local function open_in_folder(cx, session): boolean
	local folder = folders[tostring(session.id)]
	local kind = cx.settings:get("new_blocks")
	if not folder or (kind ~= nil and kind ~= "Shell" and kind ~= "Agent") then
		return false
	end
	local command = if kind == "Agent" then cx.settings:get("agent_command") else nil
	if kind == "Agent" and (type(command) ~= "string" or command == "") then
		return false
	end
	return cx.layout:new_tab({ cwd = full_path(folder), command = command }) ~= nil
end

local function new_tab_in(cx, session)
	if not session.current then
		cx.sessions:switch(session.id)
	end
	if not open_in_folder(cx, session) then
		cx:command("new_tab") -- the built-in one, so it opens what your settings say
	end
end

-- ⌘T, the top bar's + and the palette
tern.override("new_tab", function(cx)
	for _, session in cx.sessions:list() do
		if session.current then
			return open_in_folder(cx, session)
		end
	end
	return false
end)

local function set_folder(cx, session)
	local key = tostring(session.id)
	cx:prompt({
		value = folders[key] or "",
		placeholder = "Folder for new tabs, like ~/code/app (empty: the current tab's)",
		icon = "folder",
		action = "set",
	}):next(function(answer, _err, later)
		if not answer or not later then
			return
		end
		local path = string.match(answer, "^%s*(.-)%s*$") or ""
		if #path > 1 then
			path = string.gsub(path, "/+$", "")
		end
		if path == "" then
			folders[key] = nil
			tern.kv.set("folders", folders)
			return
		end
		tern.process.run({ "/bin/test", "-d", full_path(path) }, { timeout_ms = 3000 }, function(result, after)
			if result.status == 0 then
				folders[key] = short_path(full_path(path))
				tern.kv.set("folders", folders)
				if after then
					after:toast("success", "New tabs in " .. session.name .. " start in " .. folders[key])
				end
			elseif after then
				after:toast("error", "No such folder", path)
			end
		end)
	end)
end

local function rename_tab(cx, tab)
	cx:prompt({ value = label_of(tab), placeholder = "Tab name (empty for automatic)", icon = "edit", action = "rename" })
		:next(function(answer, _err, later)
			if answer and later then
				later.layout:name_tab(tab.id, if answer == "" then nil else answer)
				refresh(later)
			end
		end)
end

local function open_url(url: string)
	tern.process.run({ "/usr/bin/open", url }, { timeout_ms = 5000 }, function() end)
end

-- A plain click says no way, or "default": then it is the one from the settings.
local function way_of(where: string?): string
	return if where == nil or where == "" or where == "default" then settings.open else where
end

-- `arg` is "tern" for a split next to the chat, "browser" or "default", then which pull request or
-- ticket; without that, the chat's first.
local function chosen(cx, tab, arg: string, tickets: boolean): (any, string, any)
	local where, which = string.match(arg, "^(%a*) ?(.*)$")
	local chat = chat_of(tab, cx.session:panes())
	if chat then
		if which ~= "" then
			local item = if tickets then { id = which } else links.pr_at(which)
			if item then
				return chat, way_of(where), item
			end
		else
			local prs, its = links.get(chat.pane)
			local item = if tickets then its[1] else prs[1]
			if item then
				return chat, way_of(where), item
			end
		end
	end
	return nil, "", nil
end

local function open_github(cx, tab, arg)
	local chat, where, pr = chosen(cx, tab, arg, false)
	if not chat then
		return
	elseif where ~= "tern" then
		open_url(pr.url)
		return
	end
	local title = "#" .. pr.number .. " "
	for _, p in panes_of(cx, tab.id) do
		if p.kind == "github" and string.sub(p.title, 1, #title) == title then
			cx.layout:focus(p.pane) -- already open there
			return
		end
	end
	cx.layout:focus(chat.pane)
	cx:open(pr.url) -- Tern's own GitHub view, which signs in with gh
end

-- The browser split each page was opened in. Linear changes a page's address once it loads, or
-- asks you to sign in first, so the address alone can't always tell.
local opened: { [string]: number } = tern.kv.get("opened") or {}

local function remember(cx, url: string, pane: number)
	local open = {}
	for _, p in cx.session:panes() do
		open[p.pane] = true
	end
	for other, at in opened do
		if not open[at] then
			opened[other] = nil
		end
	end
	opened[url] = pane
	tern.kv.set("opened", opened)
end

local function plain(url: string): string
	return (string.gsub(string.gsub(string.gsub(url, "#.*$", ""), "/$", ""), "^file:///private/", "file:///"))
end

local function host_of(url: string): string
	return string.match(url, "^%a+://([^/?]+)") or ""
end

-- Whether a split showing `at` already has the page `url`. `title` is the pull request's: Linear
-- makes a review's address from it, cut short, and an id.
local function same_page(at: string, url: string, title: string?): boolean
	at, url = plain(at), plain(url)
	if at == url then
		return true
	end
	local ticket = string.match(url, "^https://linear%.app/[^/]+/issue/(%u+%-%d+)")
	if ticket then
		return string.match(at, "^https://linear%.app/[^/]+/issue/(%u+%-%d+)") == ticket
	elseif string.find(url, "^https://linear%.review/") then
		local name = string.match(at, "^https://linear%.app/[^/]+/review/([^/?]+)%-%x+")
		if not name or not title then
			return false
		end
		local whole = string.gsub(string.gsub(string.lower(title), "[^%w%s%-]", ""), "%s+", "-")
		return #name >= math.min(20, #whole) and string.sub(whole, 1, #name) == name
	end
	return string.find(url, "^https://github%.com/.+/pull/%d+$") ~= nil and string.sub(at, 1, #url + 1) == url .. "/"
end

-- The split of this tab that already has a page, if one does.
local function open_already(cx, tab, url: string, title: string?): number?
	local linear = string.find(url, "^https://linear%.") ~= nil
	local before = nil
	for _, p in panes_of(cx, tab.id) do
		local at = if p.kind == "browser" then p.url or "" else nil
		if at and same_page(at, url, title) then
			return p.pane
		elseif at and p.pane == opened[url] then
			-- Still loading or signing in, or the site moved it; but not once you went elsewhere.
			local elsewhere = if linear then string.find(at, "^https://linear%.app/[^/]+/%a+/[^/]") ~= nil
					and string.find(at, "/login") == nil
				else host_of(at) ~= "" and host_of(at) ~= host_of(url)
			before = if elsewhere then nil else p.pane
		end
	end
	return before
end

local function open_beside(cx, tab, chat: number, url: string, title: string?)
	local there = open_already(cx, tab, url, title)
	if there then
		cx.layout:focus(there)
		return
	end
	cx.layout:focus(chat)
	cx.browser:call({ op = "open", owner = chat, url = url, how = "beside" }):next(function(result, err, later)
		local block = result and result.ok and result.ok.block
		if block then
			remember(later or cx, url, block)
		end
		if later and block then
			later.browser:call({ op = "release", block = block }) -- yours from here, not the plugin's
		elseif later then
			later:toast("error", "Couldn't open the page", result and result.error and result.error.message or err)
		end
	end)
end

local function open_ticket(cx, tab, arg)
	local chat, where, ticket = chosen(cx, tab, arg, true)
	if not chat then
		return
	elseif where == "tern" then
		open_beside(cx, tab, chat.pane, links.ticket_url(ticket.id))
	else
		open_url(links.ticket_url(ticket.id))
	end
end

-- The pull request's diff in Linear, which has an address made from GitHub's.
local function open_diff(cx, tab, arg)
	local chat, where, pr = chosen(cx, tab, arg, false)
	if not chat then
		return
	end
	local url = string.gsub(pr.url, "^https://github%.com/", "https://linear.review/")
	if where == "tern" then
		open_beside(cx, tab, chat.pane, url, pr.title)
	else
		open_url(url)
	end
end

local function open_link(cx, tab, arg)
	local where, url = string.match(arg, "^(%a+) (https?://.+)$")
	local chat = chat_of(tab, cx.session:panes())
	if url and way_of(where) == "tern" and chat then
		open_beside(cx, tab, chat.pane, url)
	elseif url then
		open_url(url)
	end
end

local PACKED = { zip = true, apk = true }

local function open_file(cx, tab, arg)
	local where, path = string.match(arg, "^(%a+) (/.+)$")
	local chat = chat_of(tab, cx.session:panes())
	if not path or not chat then
		return
	end
	local kind = string.lower(string.match(path, "%.(%w+)$") or "")
	if where == "finder" or PACKED[kind] then
		tern.process.run({ "/usr/bin/open", "-R", path }, { timeout_ms = 5000 }, function() end)
	elseif way_of(where) ~= "tern" then
		open_url(path) -- in the app for its kind
	elseif kind == "html" or kind == "htm" then
		local address = string.gsub(path, "[^%w%-%._~/]", function(c)
			return string.format("%%%02X", string.byte(c))
		end)
		open_beside(cx, tab, chat.pane, "file://" .. address)
	else
		local real = string.gsub(path, "^/private/", "/")
		for _, p in panes_of(cx, tab.id) do
			if p.path and p.kind ~= "git" and string.gsub(p.path, "^/private/", "/") == real then
				cx.layout:focus(p.pane)
				return
			end
		end
		cx.layout:focus(chat.pane)
		cx:open(path, "beside")
	end
end

-- A click on a pull request, and its buttons. The menus name GitHub and the diff apart.
local function open_pr(cx, tab, arg)
	if settings.linear then
		open_diff(cx, tab, arg)
	else
		open_github(cx, tab, arg)
	end
end

-- The link Tern's own "Copy link to chat" makes; that only works on the chat in front.
local function copy_link(cx, tab)
	local chat = chat_of(tab, cx.session:panes())
	if chat then
		cx:copy(string.format("tern://omp?v=1&pane=%d", chat.pane))
		cx:toast("success", "Copied link to chat")
	end
end

local function link_tab(cx, tab)
	local chat = chat_of(tab, cx.session:panes())
	if not chat then
		return
	end
	cx:prompt({
		value = links.typed(chat.pane),
		placeholder = "PR link or number, or ticket like SW-1234 (empty: automatic, none: no link)",
		icon = "link",
		action = "link",
	}):next(function(answer, _err, later)
		if answer and later then
			local why = links.link(chat.pane, chat.cwd or "", answer)
			if why then
				later:toast("error", "Couldn't link that", why)
			end
			refresh(later)
		end
	end)
end

local function rename_session(cx, session)
	cx:prompt({ value = session.name, placeholder = "Session name", icon = "edit", action = "rename" })
		:next(function(answer, _err, later)
			if answer and answer ~= "" and later then
				later.sessions:rename(session.id, answer)
				refresh(later)
			end
		end)
end

local function set_locked(cx, session, on: boolean)
	if on then
		cx.sessions:lock(session.id)
	else
		cx.sessions:unlock(session.id)
	end
end

-- layout:close ignores session locks and never asks, so check the lock here.
-- side.luau asks first when something is running.
local function close_tab(cx, tab, pane_id)
	local session = find(cx.sessions:list(), tab.session)
	if session and session.locked then
		cx:toast("warning", session.name .. " is locked", "Unlock the session to close its tabs")
		return
	end
	if pane_id then
		set_marked(rows.row_key(tab.id, pane_id), false)
		for _, p in panes_of(cx, tab.id) do
			if p.pane == pane_id then
				cx.layout:close(p.pane)
				return
			end
		end
		return
	end
	clear_tab_marks(tab.id)
	for _, p in panes_of(cx, tab.id) do
		cx.layout:close(p.pane)
	end
end

-- Returns the tab's new id: Tern makes a new tab in the other session.
local function move_to_session(cx, tab, session): number?
	local panes = panes_of(cx, tab.id)
	if #panes == 0 then
		return nil
	end
	local new, why = cx.layout:move_to_new_tab(panes[1].pane, session.id, { focus = false })
	if not new then
		cx:toast("error", "Couldn't move the tab", why)
		return nil
	end
	for i = 2, #panes do
		cx.layout:move_to_tab(panes[i].pane, new, { focus = false })
	end
	cx.layout:name_tab(new, tab.name)
	cx.layout:color_tab(new, tab.color)
	move_tab_marks(tab.id, new)
	return new
end

-- Puts a tab in a session, before the tab with id `before`, or "first" or "last".
local function place(cx, tab, session_id: number, before: string)
	local session = find(cx.sessions:list(), session_id)
	if not session then
		return
	end
	local others = {}
	for _, t in cx.session:tabs() do
		if t.session == session_id and t.id ~= tab.id then
			table.insert(others, t)
		end
	end
	table.sort(others, function(a, b)
		return a.position < b.position
	end)
	local at = if before == "first" then 1 else #others + 1
	for i, t in others do
		if tostring(t.id) == before then
			at = i
		end
	end
	if tab.session == session_id then
		if at ~= tab.position then
			cx.layout:order_tab(tab.id, at)
		end
		return
	end
	local new = move_to_session(cx, tab, session)
	if new and at <= #others then
		cx.layout:order_tab(new, at)
	end
end

local on_tab = {
	open = function(cx, tab)
		set_marked(rows.row_key(tab.id, nil), false)
		cx.layout:focus(tab.pane)
	end,
	unread = function(_cx, tab)
		set_marked(rows.row_key(tab.id, nil), true)
	end,
	read = mark_read,
	rename = rename_tab,
	pr = open_pr,
	github = open_github,
	ticket = open_ticket,
	diff = open_diff,
	url = open_link,
	file = open_file,
	["d:fold"] = fold_section,
	link = link_tab,
	["copy-link"] = copy_link,
	close = close_tab,
	color = function(cx, tab, color)
		cx.layout:color_tab(tab.id, if color == "none" then nil else color)
	end,
	up = function(cx, tab)
		cx.layout:order_tab(tab.id, tab.position - 1)
	end,
	down = function(cx, tab)
		cx.layout:order_tab(tab.id, tab.position + 1)
	end,
	send = function(cx, tab, session_id)
		local session = find(cx.sessions:list(), tonumber(session_id) or -1)
		if session then
			move_to_session(cx, tab, session)
		end
	end,
	place = function(cx, tab, arg)
		local session_id, before = string.match(arg, "^(%d+) (%w+)$")
		if session_id then
			place(cx, tab, tonumber(session_id) :: number, before)
		end
	end,
}

-- A split dragged out of the main area, by pane id.
local on_pane = {
	-- onto a tab: joins it
	join = function(cx, pane, tab_id)
		if tostring(pane.tab) == tab_id then
			return
		end
		local ok, why = cx.layout:move_to_tab(pane.pane, tonumber(tab_id) or -1)
		if not ok then
			cx:toast("error", "Couldn't move the split", why)
		end
	end,
	-- onto a session: gets its own tab there
	own = function(cx, pane, session_id)
		local tab = find(cx.session:tabs(), pane.tab)
		local session = find(cx.sessions:list(), tonumber(session_id) or -1)
		if not tab or not session then
			return
		end
		if #panes_of(cx, tab.id) == 1 then
			if tab.session ~= session.id then
				move_to_session(cx, tab, session) -- the whole tab, so keep its name and color
			end
			return
		end
		local new, why = cx.layout:move_to_new_tab(pane.pane, session.id)
		if not new then
			cx:toast("error", "Couldn't move the split", why)
		end
	end,
}

local on_session = {
	["s:fold"] = function(_cx, session)
		local key = tostring(session.id)
		collapsed[key] = if collapsed[key] then nil else true
		tern.kv.set("collapsed", collapsed)
	end,
	["s:new"] = new_tab_in,
	["s:rename"] = rename_session,
	["s:folder"] = set_folder,
	["s:lock"] = function(cx, session)
		set_locked(cx, session, true)
	end,
	["s:unlock"] = function(cx, session)
		set_locked(cx, session, false)
	end,
}

local SETTINGS = "settings"
local settings_open = false

local function settings_model()
	local groups = {}
	for _, group in GROUPS do
		table.insert(groups, { id = group[1], name = group[2], on = not settings.off[group[1]] })
	end
	return { open = settings.open, linear = settings.linear == true, drawer = settings.drawer, groups = groups }
end

local function show_settings()
	if settings_open then
		return
	end
	settings_open = true
	tern.ui.mount(SETTINGS, {
		ui = "settings",
		slot = "overlay.modal",
		model = settings_model(),
		event = function(ev, cx)
			local key, value = string.match(ev.value, "^(%a+)=?(%a*)$")
			if ev.ev ~= "set" or not key then
				return
			elseif key == "close" then
				settings_open = false
				tern.ui.unmount(SETTINGS)
				return
			elseif key == "open" then
				settings.open = value
			elseif key == "linear" then
				settings.linear = not settings.linear
			elseif key == "drawer" then
				settings.drawer = not settings.drawer
			elseif key == "group" then
				settings.off[value] = if settings.off[value] then nil else true
			end
			tern.kv.set("settings", settings)
			tern.ui.update(SETTINGS, settings_model())
			refresh(cx)
		end,
		closed = function(reason, err)
			settings_open = false
			if err then
				print("settings closed", reason, err)
			end
		end,
	})
end

tern.command({
	id = "settings", title = "Sidebar settings", description = "Where links open, and what the drawer shows",
	icon = "gear", group = "Tabs",
	run = show_settings,
})

tern.ui.mount(MOUNT, {
	ui = "side",
	slot = "sidebar.panel",
	model = { groups = {} },
	-- `value` is a tab, pane or session id, then a tab character and an argument for some.
	event = function(ev, cx)
		if ev.ev == "settings" then
			show_settings()
			return
		elseif ev.ev == "back" or ev.ev == "forward" then
			travel(cx, if ev.ev == "back" then -1 else 1)
			refresh(cx)
			return
		end
		local key, arg = string.match(ev.value, "^([^\t]*)\t?(.*)$")
		local num, pane_id = rows.parse_row_key(key or "")
		if not num then
			return
		end
		local row_id = rows.row_key(num, pane_id)
		if ev.ev == "hover" or ev.ev == "unhover" then
			local tab = find(cx.session:tabs(), num)
			if tab then
				if ev.ev == "hover" then
					hover(cx, tab, row_id)
				else
					unhover(cx, tab, row_id)
				end
			end
		elseif on_tab[ev.ev] then
			local tab = find(cx.session:tabs(), num)
			if tab then
				if ev.ev == "open" then
					set_marked(row_id, false)
					if pane_id then
						for _, p in cx.session:panes() do
							if p.pane == pane_id then
								cx.layout:focus(pane_id)
								break
							end
						end
					else
						local panes = cx.session:panes()
						local list = panes_in(panes, tab.id)
						local primary = primary_pane(cx, tab, list)
						local base = tab_chats(tab, primary, list)
						cx.layout:focus(if base then base.pane elseif primary then primary.pane else tab.pane)
					end
				elseif ev.ev == "read" then
					mark_read(cx, tab, row_id, pane_id)
				elseif ev.ev == "unread" then
					set_marked(row_id, true)
				elseif ev.ev == "close" then
					close_tab(cx, tab, pane_id)
				else
					on_tab[ev.ev](cx, tab, arg)
				end
			end
		elseif on_pane[ev.ev] then
			for _, pane in cx.session:panes() do
				if pane.pane == num then
					on_pane[ev.ev](cx, pane, arg)
					break
				end
			end
		elseif on_session[ev.ev] then
			local session = find(cx.sessions:list(), num)
			if session then
				on_session[ev.ev](cx, session)
			end
		end
		refresh(cx)
	end,
	closed = function(reason, err)
		print("panel closed", reason, err)
	end,
})

-- Coming to a tab reads it. Moving between panes of the same tab doesn't, so a
-- tab marked while you are in it stays marked until you leave and come back.
tern.on("focus", function(ev, cx)
	if ev.tab ~= last_tab then
		last_tab = ev.tab
		visit(ev.tab)
		set_marked(rows.row_key(ev.tab, nil), false)
	end
	if ev.pane then -- a split chat's row has its own mark
		set_marked(rows.row_key(ev.tab, ev.pane), false)
	end
	refresh(cx)
end)

for id, way in { back = { "Go back a tab", "ctrl+alt+[", -1 }, forward = { "Go forward a tab", "ctrl+alt+]", 1 } } do
	tern.command({
		id = id, title = way[1], description = "Through the tabs you were on, like a browser",
		icon = if id == "back" then "arrow-left" else "arrow-right", group = "Tabs", keys = { way[2] },
		run = function(cx)
			travel(cx, way[3])
		end,
	})
end

local function tick(cx)
	tern.timer(POLL_MS, tick) -- first, so one failed refresh doesn't stop the loop
	if cx then
		if last_tab == nil then
			local focused = cx.session:focused()
			for _, tab in cx.session:tabs() do
				if tab.pane == focused then
					last_tab = tab.id
					visit(tab.id)
				end
			end
		end
		refresh(cx)
	end
end
tern.timer(100, tick)
