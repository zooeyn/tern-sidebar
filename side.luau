-- The panel itself: draws the model from window.luau, one row per tab, and its menus.

local rows = require("rows")

type Pr = { number: number, title: string, url: string, state: string, badge: string, line: string, ticket: string? }
type Ticket = { id: string, title: string }
type Tab = {
	id: string, label: string, color: string, state: string, path: string, keys: string,
	running: boolean, unread: boolean, active: boolean, draft: boolean, asleep: boolean,
	chat: boolean, prs: { Pr }, tickets: { Ticket }, -- the main ones first
	splitChild: number?, -- the split chat's pane, when this row sits under its tab
}
type Group = { id: string, name: string, locked: boolean, collapsed: boolean, tabs: { Tab } }
type Item = { id: string, label: string, state: string?, badge: string?, hint: string?, site: string?, diff: string?, number: string?, rail: { string }?, own: boolean?, icon: string? }
type Section = { tab: string, hidden: boolean, groups: { { id: string, name: string, folded: boolean, items: { Item } } } }
type Model = { groups: { Group }, section: Section?, back: string, forward: string, usage: { id: string, cpu: string, memory: string, path: string? }? }

local COLORS = { "red", "orange", "yellow", "green", "teal", "blue", "purple", "pink" }

local groups: { Group } = {}
local tabs: { [string]: { tab: Tab, group: Group, index: number } } = {} -- by row key
local heads: { [string]: Group } = {} -- by header key
local shape = ""
local usage: any = nil

-- Drawn after Linear's pull request icons, on a 14 by 14 grid. "merging" (in the merge queue)
-- is a guess: the open one in the merged one's color.
local function pr_svg(body: string): string
	return '<svg viewBox="0 0 14 14" width="14" height="14" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round">'
		.. body .. "</svg>"
end
local CURVE = '<path d="M6.9 2.5H9.5a2 2 0 0 1 2 2V'
local START = '<circle cx="2.5" cy="2.5" r="1.7"/><path d="M2.5 4.4V13.2"/>'
local OPEN = pr_svg(START .. CURVE .. '9.6"/><circle cx="11.5" cy="11.5" r="1.7"/>')
local PR_ICONS = {
	open = OPEN,
	merging = OPEN,
	draft = pr_svg(START .. CURVE .. '6.8"/><path d="M8.5 9.8L6.9 11.5L8.5 13.2M11.6 9.8L13.2 11.5L11.6 13.2"/>'),
	closed = pr_svg('<path d="M.9 .9L4.1 4.1M4.1 .9L.9 4.1M2.5 7.3V13.2"/>' .. CURVE .. '9.6"/><circle cx="11.5" cy="11.5" r="1.7"/>'),
	merged = pr_svg('<circle cx="2.5" cy="2.5" r="1.7" fill="currentColor"/><path d="M2.5 4.4V13.2"/>' .. CURVE
		.. '9.6"/><circle cx="11.5" cy="11.5" r="1.7" fill="currentColor"/>'),
}
-- Linear's logo, from simple-icons.
local LINEAR = '<svg viewBox="0 0 24 24" width="12" height="12" fill="currentColor"><path d="M2.886 4.18A11.982 11.982 0 0 1 11.99 0C18.624 0 24 5.376 24 12.009c0 3.64-1.62 6.903-4.18 9.105L2.887 4.18ZM1.817 5.626l16.556 16.556c-.524.33-1.075.62-1.65.866L.951 7.277c.247-.575.537-1.126.866-1.65ZM.322 9.163l14.515 14.515c-.71.172-1.443.282-2.195.322L0 11.358a12 12 0 0 1 .322-2.195Zm-.17 4.862 9.823 9.824a12.02 12.02 0 0 1-9.824-9.824Z"/></svg>'
local GITHUB = '<svg viewBox="0 0 16 16" width="13" height="13" fill="currentColor"><path d="M8 0C3.58 0 0 3.58 0 8c0 3.54 2.29 6.53 5.47 7.59.4.07.55-.17.55-.38 0-.19-.01-.82-.01-1.49-2.01.37-2.53-.49-2.69-.94-.09-.23-.48-.94-.82-1.13-.28-.15-.68-.52-.01-.53.63-.01 1.08.58 1.23.82.72 1.21 1.87.87 2.33.66.07-.52.28-.87.51-1.07-1.78-.2-3.64-.89-3.64-3.95 0-.87.31-1.59.82-2.15-.08-.2-.36-1.02.08-2.12 0 0 .67-.21 2.2.82.64-.18 1.32-.27 2-.27.68 0 1.36.09 2 .27 1.53-1.04 2.2-.82 2.2-.82.44 1.1.16 1.92.08 2.12.51.56.82 1.27.82 2.15 0 3.07-1.87 3.75-3.65 3.95.29.25.54.73.54 1.48 0 1.07-.01 1.93-.01 2.2 0 .21.15.46.55.38A8.013 8.013 0 0 0 16 8c0-4.42-3.58-8-8-8Z"/></svg>'

local drawn: { [string]: string } = {} -- the icon each node has

local function draw_pr(ui, key: string, state: string)
	if drawn[key] ~= state then
		drawn[key] = state
		ui.svg(key, PR_ICONS[state])
	end
end

local TIP_MS = 350
local SUB_MS = 250
local over: string? = nil -- the row key under the pointer
local tip_timer: number? = nil
local tip_open = false

-- The open right-click menu of a tab: its row, its items, and the item whose submenu is open.
local menu: { key: string, items: { any }, sub: number?, focus: string, target: string }? = nil
local sub_timer: number? = nil

local function hide_menu(ui)
	if sub_timer then
		ui.cancel(sub_timer)
		sub_timer = nil
	end
	if menu then
		ui.remove("menu")
		menu = nil
	end
end

local function hide_tip(ui)
	if tip_timer then
		ui.cancel(tip_timer)
		tip_timer = nil
	end
	if tip_open then
		ui.remove("tip")
		tip_open = false
	end
end

local function named(ticket: Ticket): string
	return ticket.id .. (if ticket.title ~= "" then " " .. ticket.title else "")
end

-- The card only has room for the first of several.
local function more(list: { any }): string
	return if #list > 1 then "1 of " .. #list .. ": " else ""
end

local function fill_tip(ui)
	local row = over and tabs[over]
	if not tip_open or not row then
		return
	end
	local t = row.tab
	ui.text("tip:name", t.label)
	ui.text("tip:keys", t.keys)
	ui.classes("tip:keys", if t.keys == "" then "gone" else "tip-keys")
	local id = rows.row_key(t.id, t.splitChild)
	local mine = if usage and usage.id == id then usage else nil
	local path = if mine and mine.path then mine.path else t.path
	ui.text("tip:path", path)
	ui.classes("tip:path", if path == "" then "gone" else "tip-path")
	local pr, ticket = t.prs[1], t.tickets[1]
	ui.classes("tip:pr", if pr then "tip-pr s-" .. pr.state else "gone")
	ui.classes("tip:line", if pr and pr.line ~= "" then "tip-line" else "gone")
	if pr then
		draw_pr(ui, "tip:pr:i", pr.state)
		ui.text("tip:pr:v", more(t.prs) .. "#" .. pr.number .. " " .. pr.title)
		ui.text("tip:line", pr.line)
	end
	ui.text("tip:ticket:v", if ticket then more(t.tickets) .. named(ticket) else "")
	ui.classes("tip:ticket", if ticket then "tip-pr" else "gone")
	ui.classes("tip:draft", if t.draft then "tip-draft" else "gone")
	ui.classes("tip:sleep", if t.asleep then "tip-draft" else "gone")
	for name, value in { cpu = if mine then mine.cpu else "–", ram = if mine then mine.memory else "–" } do
		ui.text("tip:" .. name .. ":v", value)
		ui.attr("tip:" .. name, "aria-label", string.upper(name) .. " " .. value)
	end
end

local function show_tip(ui, key: string)
	tip_timer = nil
	if over ~= key or not tabs[key] then
		return
	end
	tip_open = true
	drawn["tip:pr:i"] = nil
	ui.el("tip", "", "div")
	ui.classes("tip", "tip")
	ui.attr("tip", "role", "tooltip")
	for _, part in { { "tip:top", "tip", "div", "tip-top" }, { "tip:name", "tip:top", "span", "tip-name" },
		{ "tip:keys", "tip:top", "span", "tip-keys" }, { "tip:path", "tip", "div", "tip-path" },
		{ "tip:pr", "tip", "div", "gone" }, { "tip:pr:i", "tip:pr", "span", "tip-pr-i" }, { "tip:pr:v", "tip:pr", "span", "tip-pr-v" },
		{ "tip:line", "tip", "div", "gone" }, { "tip:ticket", "tip", "div", "gone" },
		{ "tip:ticket:i", "tip:ticket", "span", "tip-pr-i" }, { "tip:ticket:v", "tip:ticket", "span", "tip-pr-v" },
		{ "tip:draft", "tip", "div", "gone" }, { "tip:draft:i", "tip:draft", "span", "tip-pen" }, { "tip:draft:v", "tip:draft", "span", "" },
		{ "tip:sleep", "tip", "div", "gone" }, { "tip:sleep:i", "tip:sleep", "span", "tip-pen" }, { "tip:sleep:v", "tip:sleep", "span", "" },
		{ "tip:use", "tip", "div", "tip-use" }, { "tip:cpu", "tip:use", "span", "tip-fig" }, { "tip:ram", "tip:use", "span", "tip-fig" },
		{ "tip:cpu:i", "tip:cpu", "span", "tip-ico" }, { "tip:cpu:v", "tip:cpu", "span", "tip-v" },
		{ "tip:ram:i", "tip:ram", "span", "tip-ico" }, { "tip:ram:v", "tip:ram", "span", "tip-v" } } do
		ui.el(part[1], part[2], part[3])
		ui.classes(part[1], part[4])
	end
	ui.svg("tip:ticket:i", LINEAR)
	ui.icon("tip:draft:i", "pen")
	ui.text("tip:draft:v", "Unsent draft")
	ui.icon("tip:sleep:i", "moon")
	ui.text("tip:sleep:v", "Asleep, wakes when you type")
	ui.icon("tip:cpu:i", "cpu")
	ui.icon("tip:ram:i", "ram")
	fill_tip(ui)
	ui.layer("tip", "tooltip")
	ui.anchor("tip", key, { side = "right", gap = 10 })
end

-- What decides which nodes exist; anything else only updates them in place. A folded
-- session keeps its rows, so side.css can animate it.
local function shape_of(model: Model): string
	local parts = {}
	for _, g in model.groups do
		table.insert(parts, "g" .. g.id)
		for _, t in g.tabs do
			table.insert(parts, rows.row_key(t.id, t.splitChild))
		end
	end
	return table.concat(parts, ",")
end

-- A working chat shows only its moving dots; an unread mark waits until it stops.
local function shows_unread(t: Tab): boolean
	return t.unread and t.state ~= "working"
end

local function dot_classes(t: Tab): string
	return (if shows_unread(t) then " unread" else "") .. (if t.state ~= "" then " " .. t.state else "")
		.. (if t.asleep then " asleep" else "")
end

-- The most pressing dot of a chat's pull requests.
local function badge_of(prs: { Pr }): string
	for _, badge in { "bad", "busy", "ready" } do
		for _, pr in prs do
			if pr.badge == badge then
				return badge
			end
		end
	end
	return ""
end

-- Only sends classes that changed: Tern adds its own to a row while it is dragged.
local shown = "" -- the tab in front, last time
local classes_of: { [string]: string } = {}
local function set_classes(ui, key: string, classes: string)
	if classes_of[key] ~= classes then
		classes_of[key] = classes
		ui.classes(key, classes)
	end
end

-- A session's name stays at the top while its tabs scroll by, and side.css cuts the tabs off
-- under it. For that it needs how far down each session starts, so these match its sizes. Tern
-- takes no inline styles from here, so the number goes over as classes, one per binary digit.
local HEAD_H, ROW_H, ROW_GAP, GROUP_GAP = 28, 30, 1, 6
local function set_offsets(ui, model: Model)
	local y = 0
	for _, g in model.groups do
		local classes = "items"
		for bit = 0, 12 do
			if bit32.btest(y, bit32.lshift(1, bit)) then
				classes ..= " y" .. bit
			end
		end
		set_classes(ui, "items:" .. g.id, classes)
		local h = if g.collapsed or #g.tabs == 0 then 0 else #g.tabs * (ROW_H + ROW_GAP) - ROW_GAP
		y += HEAD_H + h + GROUP_GAP
	end
end

local function fill(ui, model: Model)
	groups, tabs, heads, usage = model.groups, {}, {}, model.usage
	for _, g in model.groups do
		heads["head:" .. g.id] = g
		ui.text("name:" .. g.id, g.name)
		set_classes(ui, "group:" .. g.id, if g.collapsed then "group collapsed" else "group")
		ui.classes("lock:" .. g.id, if g.locked then "lock on" else "lock")
		-- A folded session still shows that something inside wants you.
		local unread, waiting = false, false
		for i, t in g.tabs do
			unread = unread or shows_unread(t)
			waiting = waiting or t.state == "waiting"
			local id = rows.row_key(t.id, t.splitChild)
			local key = "tab:" .. id
			tabs[key] = { tab = t, group = g, index = i }
			set_classes(
				ui,
				key,
				"row" .. dot_classes(t) .. (if t.active then " active" else "")
					.. (if t.color ~= "" then " tint c-" .. t.color else "")
					.. (if t.splitChild then " splitChild" else "")
			)
			ui.text("label:" .. id, t.label)
			local pr, ticket = t.prs[1], t.tickets[1]
			set_classes(ui, "tk:" .. id, if ticket then "tk on" else "tk")
			if ticket then
				local many = #t.tickets > 1
				ui.text("tkn:" .. id, if many then #t.tickets .. " tickets" else "#" .. string.match(ticket.id, "%d+$"))
				ui.attr("tk:" .. id, "aria-label", if many then #t.tickets .. " tickets"
					else (if pr then "Diff and ticket " else "Open ticket ") .. ticket.id)
			end
			ui.text("tkc:" .. id, if #t.tickets > 1 then tostring(#t.tickets) else "")
			ui.text("prc:" .. id, if #t.prs > 1 then tostring(#t.prs) else "")
			set_classes(ui, "pr:" .. id, if pr then "pr on s-" .. pr.state .. " b-" .. badge_of(t.prs) else "pr")
			if pr then
				local many = #t.prs > 1
				draw_pr(ui, "pri:" .. id, pr.state)
				ui.text("prn:" .. id, if many then #t.prs .. " PRs" else "#" .. pr.number)
				ui.attr("pr:" .. id, "aria-label", if many then #t.prs .. " pull requests"
					else "Open pull request " .. pr.number .. ", " .. pr.state .. (if pr.line ~= "" then ", " .. pr.line else ""))
			end
			set_classes(ui, "draft:" .. id, if t.draft then "draft on" else "draft")
			ui.attr(key, "aria-label", t.label .. (if t.state == "working" then ", working" elseif t.unread then ", unread" else "")
				.. (if t.asleep then ", asleep" else "") .. (if t.draft then ", unsent draft" else ""))
		end
		set_classes(
			ui,
			"head:" .. g.id,
			"head" .. (if g.collapsed and unread then " unread" else "")
				.. (if g.collapsed and waiting then " waiting" else "")
		)
		ui.attr("head:" .. g.id, "aria-expanded", if g.collapsed then "false" else "true")
	end
end

local function add(ui, key: string, parent: string, tag: string, class: string?)
	ui.el(key, parent, tag)
	if class then
		ui.classes(key, class)
	end
end

local function build(ui, model: Model)
	hide_tip(ui)
	hide_menu(ui)
	classes_of = {}
	drawn = {}
	if shape ~= "" then
		ui.remove("root")
	end
	shape = shape_of(model)
	if shape == "" then
		return
	end
	add(ui, "list", "", "div", "list") -- stays, so it keeps its scroll position
	add(ui, "root", "list", "div", "chats")
	add(ui, "nav", "", "div", "nav")
	add(ui, "nav:settings", "nav", "button", "nav-go settings")
	ui.icon("nav:settings", "gear")
	ui.bind("nav:settings", "click")
	ui.attr("nav:settings", "aria-label", "Sidebar settings")
	ui.attr("nav:settings", "title", "Sidebar settings")
	for _, id in { "back", "forward" } do
		add(ui, "nav:" .. id, "nav", "button")
		ui.icon("nav:" .. id, "chev-r")
		ui.bind("nav:" .. id, "click")
	end
	for _, g in model.groups do
		add(ui, "group:" .. g.id, "root", "div")
		local head = "head:" .. g.id
		add(ui, head, "group:" .. g.id, "button")
		ui.bind(head, "click")
		ui.bind(head, "contextmenu")
		ui.bind(head, "drop")
		add(ui, "chev:" .. g.id, head, "span", "chev")
		ui.icon("chev:" .. g.id, "chev-r")
		add(ui, "name:" .. g.id, head, "span", "name")
		add(ui, "lock:" .. g.id, head, "span")
		ui.icon("lock:" .. g.id, "lock")
		add(ui, "gdot:" .. g.id, head, "span", "dot")
		add(ui, "new:" .. g.id, head, "span", "act new")
		ui.icon("new:" .. g.id, "plus")
		ui.attr("new:" .. g.id, "role", "button")
		ui.attr("new:" .. g.id, "aria-label", "New tab in " .. g.name)
		add(ui, "items:" .. g.id, "group:" .. g.id, "div", "items")
		add(ui, "rows:" .. g.id, "items:" .. g.id, "div", "rows")
		ui.bind("rows:" .. g.id, "drop")
		ui.attr("rows:" .. g.id, "data-drop-accept", "tab:")
		for _, t in g.tabs do
			local id = rows.row_key(t.id, t.splitChild)
			local key = "tab:" .. id
			add(ui, key, "rows:" .. g.id, "button")
			ui.bind(key, "click")
			ui.bind(key, "contextmenu")
			ui.bind(key, "pointerenter")
			ui.bind(key, "pointerleave")
			ui.bind(key, "pointerdown")
			ui.bind(key, "pointerup")
			ui.drag(key, "tab:" .. id, { axis = "y" })
			ui.bind(key, "drop") -- splits land on a row, tabs between rows
			ui.attr(key, "data-drop-accept", "tern-pane:")
			add(ui, "dot:" .. id, key, "span", "dot")
			for i = 1, 3 do -- seen while it works
				add(ui, "dot" .. i .. ":" .. id, "dot:" .. id, "i")
			end
			add(ui, "moon:" .. id, "dot:" .. id, "span", "moon")
			ui.icon("moon:" .. id, "moon")
			add(ui, "label:" .. id, key, "span", "label")
			add(ui, "tk:" .. id, key, "span")
			ui.attr("tk:" .. id, "role", "button")
			add(ui, "tkh:" .. id, "tk:" .. id, "span", "tk-logo")
			ui.svg("tkh:" .. id, LINEAR)
			add(ui, "tkn:" .. id, "tk:" .. id, "span", "tk-name")
			add(ui, "tkc:" .. id, "tk:" .. id, "span", "count")
			add(ui, "pr:" .. id, key, "span")
			ui.attr("pr:" .. id, "role", "button")
			add(ui, "pri:" .. id, "pr:" .. id, "span", "pr-i")
			add(ui, "prn:" .. id, "pr:" .. id, "span", "pr-name")
			add(ui, "prb:" .. id, "pr:" .. id, "span", "pr-b")
			add(ui, "prc:" .. id, "pr:" .. id, "span", "count")
			add(ui, "draft:" .. id, key, "span")
			ui.icon("draft:" .. id, "pen")
			add(ui, "close:" .. id, key, "span", "act close")
			ui.icon("close:" .. id, "x")
			ui.attr("close:" .. id, "role", "button")
			ui.attr("close:" .. id, "aria-label", "Close tab")
		end
	end
end

-- The drawer covers the end of the list as it opens and fills, so the tab in front may need to
-- move. Not later than that, or it would undo your own scrolling.
local SETTLE_MS = 15000
local settling: number? = nil -- the timer that ends it
local section_look = ""
local function keep_in_view(ui, tab: string, look: string, toggled: boolean)
	if look == section_look then
		return
	end
	section_look = look
	if toggled then
		if settling then
			ui.cancel(settling)
		end
		settling = ui.after(SETTLE_MS, function()
			settling = nil
		end)
	end
	if settling then
		ui.after(400, function(later) -- once it has moved
			local row = tabs["tab:" .. tab]
			if row and row.tab.active and not row.group.collapsed then
				later.scroll_into_view("tab:" .. tab, "nearest")
			end
		end)
	end
end

-- The section under the list: what the chat in front worked on, linked to and mentioned.
local section: Section? = nil
local section_shape = ""
local section_items: { [string]: Item } = {} -- by row key

-- The two buttons at the end of a row, seen while the pointer is on it. A click anywhere else on
-- the row does the one from the settings.
local WAYS = {
	{ id = "tern", icon = "split", label = "Open in a split" },
	{ id = "browser", icon = "arrow-diag", label = "Open in browser" },
}
local function add_ways(ui, row: string, file: boolean)
	add(ui, row .. ":ways", row, "span", "ways")
	for _, way in WAYS do
		local key = row .. ":" .. way.id
		add(ui, key, row .. ":ways", "span", "way")
		ui.icon(key, way.icon)
		ui.attr(key, "role", "button")
		local label = if file and way.id == "browser" then "Open in its app" else way.label
		ui.attr(key, "aria-label", label)
		ui.attr(key, "title", label)
	end
end

local function build_section(ui, sec: Section?)
	local parts = {}
	for _, g in if sec then sec.groups else {} do
		table.insert(parts, g.id)
		for _, item in g.items do
			table.insert(parts, item.id .. (if item.rail then " " .. #item.rail else ""))
		end
	end
	local now = (if sec then sec.tab else "") .. "\n" .. table.concat(parts, "\n")
	if now == section_shape then
		return
	end
	if menu and string.sub(menu.target, 1, 2) == "d:" then
		hide_menu(ui) -- its row goes
	end
	local before = string.match(section_shape, "^%d+")
	section_shape = now
	if before and (not sec or before ~= sec.tab) then
		ui.remove("sec") -- another chat's starts at the top
	elseif before then
		ui.remove("sec:root")
	end
	for key in classes_of do
		if string.find(key, "^d:") or string.find(key, "^sec") then
			classes_of[key] = nil
			drawn[key] = nil
		end
	end
	if not sec then
		return
	end
	if before ~= sec.tab then
		add(ui, "sec", "", "div")
		add(ui, "sec:head", "sec", "button", "sec-head")
		ui.bind("sec:head", "click")
		add(ui, "sec:chev", "sec:head", "span", "chev")
		ui.icon("sec:chev", "chev-r")
		add(ui, "sec:fold", "sec", "div", "fold")
		add(ui, "sec:scroll", "sec:fold", "div", "sec-scroll")
	end
	add(ui, "sec:root", "sec:scroll", "div", "sec-root")
	if #sec.groups == 0 then
		add(ui, "sec:none", "sec:root", "div", "sec-none")
		ui.text("sec:none", "No tickets, PRs or links yet")
	end
	for _, g in sec.groups do
		local key = "d:g:" .. g.id
		add(ui, key, "sec:root", "div")
		add(ui, key .. ":head", key, "button", "sec-group")
		ui.bind(key .. ":head", "click")
		add(ui, key .. ":chev", key .. ":head", "span", "chev")
		ui.icon(key .. ":chev", "chev-r")
		add(ui, key .. ":name", key .. ":head", "span", "name")
		ui.text(key .. ":name", g.name)
		add(ui, key .. ":n", key .. ":head", "span", "sec-n")
		add(ui, key .. ":fold", key, "div", "fold")
		add(ui, key .. ":rows", key .. ":fold", "div", "sec-rows")
		for _, item in g.items do
			local row = "d:i:" .. item.id
			add(ui, row, key .. ":rows", "button", "sec-row")
			ui.bind(row, "click")
			ui.bind(row, "contextmenu")
			if item.rail then
				add(ui, row .. ":rail", row, "span", "rail")
				for n in item.rail do
					add(ui, row .. ":r" .. n, row .. ":rail", "span")
				end
				add(ui, row .. ":n", row, "span", "sec-num")
				add(ui, row .. ":v", row, "span", "sec-label")
				add_ways(ui, row, false)
				continue
			end
			add(ui, row .. ":i", row, "span")
			if string.sub(item.id, 1, 7) == "ticket " then
				ui.svg(row .. ":i", LINEAR)
			elseif not item.state then
				ui.icon(row .. ":i", item.icon or "link")
			end
			add(ui, row .. ":v", row, "span", "sec-label")
			add(ui, row .. ":s", row, "span", "sec-site")
			add_ways(ui, row, string.sub(item.id, 1, 5) == "file ")
		end
	end
end

local function draw_section(ui, sec: Section?)
	local before = section
	build_section(ui, sec)
	if sec then
		local look = section_shape .. (if sec.hidden then "hidden" else "")
		for _, g in sec.groups do
			look ..= if g.folded then "-" else "+"
		end
		keep_in_view(ui, sec.tab, look, not before or before.tab ~= sec.tab or before.hidden ~= sec.hidden)
	end
	section, section_items = sec, {}
	if not sec then
		return
	end
	set_classes(ui, "sec", if sec.hidden then "sec shut" else "sec")
	ui.attr("sec:head", "aria-expanded", if sec.hidden then "false" else "true")
	ui.attr("sec:head", "aria-label", "Tickets, PRs and links in this chat")
	ui.attr("sec:head", "title", if sec.hidden then "Show tickets, PRs and links" else "Hide")
	for _, g in sec.groups do
		local key = "d:g:" .. g.id
		set_classes(ui, key, if g.folded then "sec-g shut" else "sec-g")
		ui.attr(key .. ":head", "aria-expanded", if g.folded then "false" else "true")
		ui.text(key .. ":n", tostring(#g.items))
		for _, item in g.items do
			local row = "d:i:" .. item.id
			section_items[row] = item
			ui.text(row .. ":v", item.label)
			if item.rail then
				set_classes(ui, row, if item.own then "sec-row stack own" else "sec-row stack")
				ui.text(row .. ":n", item.number)
				ui.attr(row, "title", item.hint)
				for n, part in item.rail do
					set_classes(ui, row .. ":r" .. n, "rail-" .. (if part == "" then "none" else part) .. " s-" .. item.state)
				end
				continue
			end
			ui.text(row .. ":s", item.site or "")
			ui.attr(row, "title", item.label .. (if item.hint and item.hint ~= "" then "\n" .. item.hint else ""))
			set_classes(ui, row .. ":i", "sec-i" .. (if item.state then " tone s-" .. item.state .. " d-" .. (item.badge or "") else ""))
			if item.state then
				draw_pr(ui, row .. ":i", item.state)
			end
		end
	end
end

local function draw(ui, model: Model)
	if shape_of(model) ~= shape then
		build(ui, model)
	end
	fill(ui, model)
	draw_section(ui, model.section)
	set_offsets(ui, model)
	for id, to in { back = model.back, forward = model.forward } do
		set_classes(ui, "nav:" .. id, "nav-go " .. id .. (if to == "" then " off" else ""))
		local label = (if id == "back" then "Back" else "Forward") .. (if to == "" then "" else " to " .. to)
		ui.attr("nav:" .. id, "aria-label", label)
		ui.attr("nav:" .. id, "title", label)
		ui.attr("nav:" .. id, "aria-disabled", if to == "" then "true" else "false")
	end
	fill_tip(ui)
	for key, row in tabs do
		if row.tab.active and key ~= shown then
			shown = key
			if not row.group.collapsed then
				ui.scroll_into_view(key, "nearest")
			end
		end
	end
end

local row_at = { 0, 0 } -- the right-click, in its row

local function lock_row(g: Group)
	return if g.locked then { id = "s:unlock", label = "Unlock session" } else { id = "s:lock", label = "Lock session" }
end

-- `which` names one of several; without it, it is the first.
local function open_items(kind: string, what: string, which: string?): { any }
	local arg = if which then " " .. which else ""
	return {
		{ id = kind .. "=tern" .. arg, label = "Open " .. what .. " in Tern" },
		{ id = kind .. "=browser" .. arg, label = "Open " .. what .. " in browser" },
	}
end

local function add_diff(items: { any }, which: string?)
	table.insert(items, "-")
	table.move(open_items("diff", "diff", which), 1, 2, #items + 1, items)
end

-- One item for each, which opens it the way the settings say; its submenu has the other ways. Without
-- `ways` it has none, for lists that are a submenu already.
local function pr_list(t: Tab, ways: boolean): { any }
	local items = {}
	for _, pr in t.prs do
		local open = nil
		if ways then
			open = open_items("github", "PR", pr.url)
			add_diff(open, pr.url)
		end
		table.insert(items, {
			id = "pr=default " .. pr.url, label = "#" .. pr.number .. " " .. pr.title,
			logo = PR_ICONS[pr.state], tone = "s-" .. pr.state, items = open,
		})
	end
	return items
end

local function ticket_list(t: Tab, ways: boolean): { any }
	local items = {}
	for _, ticket in t.tickets do
		local open = nil
		if ways then
			open = open_items("ticket", "ticket", ticket.id)
			for _, pr in t.prs do
				if pr.ticket == ticket.id then
					add_diff(open, pr.url)
					break
				end
			end
		end
		table.insert(items, { id = "ticket=default " .. ticket.id, label = named(ticket), logo = LINEAR, items = open })
	end
	return items
end

local function color_items(current: string)
	local items = {}
	for _, color in COLORS do
		table.insert(items, {
			id = "color=" .. color, color = color, checked = color == current,
			label = string.upper(string.sub(color, 1, 1)) .. string.sub(color, 2),
		})
	end
	if current ~= "" then
		table.insert(items, { id = "color=none", color = "none", label = "No color" })
	end
	return items
end

local function move_items(row)
	local items: { any } = {
		{ id = "up", label = "Move up", disabled = row.index == 1 },
		{ id = "down", label = "Move down", disabled = row.index == #row.group.tabs },
	}
	if #groups > 1 then
		table.insert(items, "-")
	end
	for _, g in groups do
		if g.id ~= row.group.id then
			table.insert(items, { id = "send=" .. g.id, label = "To " .. g.name })
		end
	end
	return items
end

local function menu_items(row): { any }
	local t = row.tab
	local items: { any } = {
		if t.unread then { id = "read", label = "Mark as read" } else { id = "unread", label = "Mark as unread" },
		"-",
	}
	local pr, ticket = t.prs[1], t.tickets[1]
	if #t.prs > 1 then
		table.insert(items, { label = #t.prs .. " PRs", logo = GITHUB, items = pr_list(t, false) })
	elseif pr then
		local open = open_items("github", "PR")
		if #t.tickets ~= 1 then
			add_diff(open) -- no ticket menu to hold it
		end
		table.insert(items, { label = "PR #" .. pr.number, logo = GITHUB, items = open })
	end
	if #t.tickets > 1 then
		table.insert(items, { label = #t.tickets .. " tickets", logo = LINEAR, items = ticket_list(t, false) })
	elseif ticket then
		local open = open_items("ticket", "ticket")
		if #t.prs == 1 then
			add_diff(open)
		end
		table.insert(items, { label = ticket.id, logo = LINEAR, items = open })
	end
	if t.chat then
		table.insert(items, { id = "link", label = "Link PR or ticket…" })
		table.insert(items, { id = "copy-link", label = "Copy link to chat" })
		table.insert(items, "-")
	end
	for _, item in {
		{ id = "rename", label = "Rename tab…" },
		{ label = "Color", items = color_items(t.color) },
		{ label = "Move", items = move_items(row) },
		"-",
		{ id = "s:new", label = "New tab" },
		lock_row(row.group),
		"-",
		{ id = "ask-close", label = "Close tab", destructive = true, disabled = row.group.locked },
	} :: { any } do
		table.insert(items, item)
	end
	return items
end

-- Item keys are "mi:<n>" in the menu and "ms:<n>" in its submenu.
local function add_items(ui, parent: string, prefix: string, items: { any })
	for i, item in items do
		local key = prefix .. i
		if item == "-" then
			add(ui, key, parent, "div", "menu-line")
		else
			add(ui, key, parent, "button", "menu-item" .. (if item.destructive then " bad" else "") .. (if item.disabled then " off" else ""))
			ui.attr(key, "role", if item.checked ~= nil then "menuitemradio" else "menuitem")
			ui.bind(key, "pointerenter")
			ui.bind(key, "click")
			if item.disabled then
				ui.attr(key, "aria-disabled", "true")
			end
			if item.color then
				add(ui, key .. ":dot", key, "span", "swatch c-" .. item.color)
			end
			if item.logo then
				add(ui, key .. ":logo", key, "span", "menu-logo" .. (if item.tone then " tone " .. item.tone else ""))
				ui.svg(key .. ":logo", item.logo)
			end
			add(ui, key .. ":name", key, "span", "menu-name")
			ui.text(key .. ":name", item.label)
			if item.checked ~= nil then
				ui.attr(key, "aria-checked", if item.checked then "true" else "false")
			end
			if item.checked or item.items then
				add(ui, key .. ":end", key, "span", "menu-end")
				ui.icon(key .. ":end", if item.items then "chev-r" else "check")
			end
			if item.items then
				ui.attr(key, "aria-haspopup", "menu")
			end
		end
	end
end

local function focus_item(ui, key: string)
	if menu then
		menu.focus = key
		ui.focus(key)
	end
end

local function claim_keys(ui, key: string)
	for _, chord in { "escape", "up", "down", "left", "right" } do
		ui.shortcut(key, chord, chord)
	end
end

local function close_sub(ui)
	if menu and menu.sub then
		ui.classes("mi:" .. menu.sub, "menu-item")
		ui.remove("menu:sub")
		menu.sub = nil
	end
end

local function open_sub(ui, i: number)
	if not menu or menu.sub == i then
		return
	end
	close_sub(ui)
	menu.sub = i
	ui.classes("mi:" .. i, "menu-item open")
	add(ui, "menu:sub", "menu", "div", "menu")
	ui.attr("menu:sub", "role", "menu")
	ui.attr("menu:sub", "aria-label", menu.items[i].label)
	add_items(ui, "menu:sub", "ms:", menu.items[i].items)
	claim_keys(ui, "menu:sub") -- a layer of its own, so the menu's keys don't reach it
	ui.layer("menu:sub", "menu", { trap = "none" })
	ui.anchor("menu:sub", "mi:" .. i, { side = "right", gap = 2, dismiss = false })
end

-- Tern's own menus have no submenus here, so this one is drawn to match them.
local function show_menu(ui, key: string, row, items: { any }, target: string, place)
	hide_menu(ui)
	menu = { key = key, items = items, sub = nil, focus = "mi:1", target = target }
	add(ui, "menu", "", "div", "menu")
	ui.attr("menu", "role", "menu")
	ui.attr("menu", "aria-label", row.tab.label)
	ui.bind("menu", "dismiss")
	add(ui, "menu:back", "menu", "div", "menu-back") -- a click outside closes it
	ui.bind("menu:back", "pointerdown")
	ui.bind("menu:back", "contextmenu")
	claim_keys(ui, "menu")
	add_items(ui, "menu", "mi:", items)
	-- "modal", because only then does it take the keyboard from the terminal.
	ui.layer("menu", "menu", { focus = "mi:1", trap = "modal" })
	ui.anchor("menu", target, place)
end

-- The next item up or down from the one in focus, skipping lines and disabled ones.
local function step(ui, by: number)
	local prefix, at = string.match(menu.focus, "^(m[is]:)(%d+)$")
	local items = if prefix == "ms:" then menu.items[menu.sub].items else menu.items
	local i = tonumber(at) :: number
	for _ = 1, #items do
		i = (i - 1 + by) % #items + 1
		if items[i] ~= "-" and not items[i].disabled then
			if prefix == "mi:" then
				close_sub(ui)
			end
			focus_item(ui, prefix .. i)
			return
		end
	end
end

local function enter_sub(ui, i: number)
	open_sub(ui, i)
	for n, item in menu.items[i].items do
		if item ~= "-" and not item.disabled then
			focus_item(ui, "ms:" .. n)
			return
		end
	end
end

local choose -- below

local function menu_event(ui, ev)
	local row = menu and tabs[menu.key]
	if not menu or not row or ev.key == "menu:back" or ev.ev == "dismiss" then
		hide_menu(ui)
		return
	end
	local prefix, at = string.match(if ev.ev == "shortcut" then menu.focus else ev.key, "^(m[is]:)(%d+)$")
	local i = tonumber(at)
	if not i then
		return
	end
	local in_sub = prefix == "ms:"
	local item = if in_sub then menu.sub and menu.items[menu.sub].items[i] else menu.items[i]
	if not item then
		return
	end
	if ev.ev == "pointerenter" then
		if sub_timer then
			ui.cancel(sub_timer)
			sub_timer = nil
		end
		if not item.disabled then
			focus_item(ui, ev.key)
		end
		if in_sub or menu.sub == i then
			return
		end
		local function follow(later)
			sub_timer = nil
			if item.items then
				open_sub(later, i)
			else
				close_sub(later)
			end
		end
		if menu.sub then
			sub_timer = ui.after(SUB_MS, follow) -- time to cross other items on the way to the submenu
		else
			follow(ui)
		end
	elseif ev.ev == "click" and not item.disabled then
		if item.items and not item.id then
			open_sub(ui, i)
		else
			local key = menu.key
			hide_menu(ui)
			choose(ui, key, row, item.id)
		end
	elseif ev.ev == "shortcut" then
		if ev.value == "up" or ev.value == "down" then
			step(ui, if ev.value == "up" then -1 else 1)
		elseif ev.value == "right" and not in_sub and item.items then
			enter_sub(ui, i)
		elseif in_sub and (ev.value == "left" or ev.value == "escape") then
			local parent = menu.sub
			close_sub(ui)
			focus_item(ui, "mi:" .. parent)
		elseif ev.value == "escape" then
			hide_menu(ui)
		end
	end
end

local function ask_close(ui, key: string, row)
	local id = rows.row_key(row.tab.id, row.tab.splitChild)
	if not row.tab.running or row.group.locked then -- a locked session refuses with a toast
		ui.send(key, "close", id)
		return
	end
	ui.confirm(key, {
		title = "Close “" .. row.tab.label .. "”?",
		message = "Something is still running in it, and closing ends it.",
		confirm = "Close tab",
		destructive = true,
		default = "cancel",
	})
end

local middle_down: string? = nil -- the row a middle press began on

local function tab_event(ui, ev, row)
	local id = rows.row_key(row.tab.id, row.tab.splitChild)
	if ev.ev == "pointerenter" then
		hide_tip(ui)
		over = ev.key
		tip_timer = ui.after(TIP_MS, function(later)
			show_tip(later, ev.key)
		end)
		ui.send(ev.key, "hover", id)
		return
	elseif ev.ev == "pointerleave" then
		if over == ev.key then
			hide_tip(ui)
			over = nil
		end
		ui.send(ev.key, "unhover", id)
		return
	end
	if ev.ev == "click" or ev.ev == "contextmenu" or ev.ev == "pointerdown" then
		hide_tip(ui) -- a press may start a drag
	end
	if ev.ev == "pointerdown" then
		middle_down = if ev.button == "middle" then ev.key else nil
	elseif ev.ev == "pointerup" then
		if ev.button == "middle" and middle_down == ev.key then
			ask_close(ui, ev.key, row)
		end
	elseif ev.ev == "click" then
		if ev.target == "close:" .. id then
			ask_close(ui, ev.key, row)
		elseif #row.tab.tickets > 0 and (ev.target == "tk:" .. id or ev.target == "tkh:" .. id or ev.target == "tkn:" .. id) then
			local below = { side = "below", gap = 4 }
			if #row.tab.tickets > 1 then
				show_menu(ui, ev.key, row, ticket_list(row.tab, true), "tk:" .. id, below)
			elseif #row.tab.prs > 0 then
				local items: { any } = { { id = "ticket=browser", label = "Open ticket in browser" } }
				if #row.tab.prs == 1 then
					table.insert(items, 1, { id = "diff=tern", label = "Open diff in Tern" })
				else -- each says which it is
					for i, pr in row.tab.prs do
						table.insert(items, i, { id = "diff=tern " .. pr.url, label = "Open diff of #" .. pr.number .. " in Tern" })
					end
				end
				show_menu(ui, ev.key, row, items, "tk:" .. id, below)
			else
				ui.send(ev.key, "ticket", id)
			end
		elseif #row.tab.prs > 0 and (ev.target == "pr:" .. id or ev.target == "pri:" .. id or ev.target == "prn:" .. id or ev.target == "prb:" .. id) then
			if #row.tab.prs > 1 then
				show_menu(ui, ev.key, row, pr_list(row.tab, true), "pr:" .. id, { side = "below", gap = 4 })
			else
				ui.send(ev.key, "pr", id)
			end
		else
			ui.send(ev.key, "open", id)
		end
	elseif ev.ev == "contextmenu" then
		row_at = { ev.x, ev.y }
		show_menu(ui, ev.key, row, menu_items(row), ev.key, { side = "below", gap = 0, point = row_at })
	elseif ev.ev == "confirm" then
		if ev.value == "confirm" then
			ui.send(ev.key, "close", id)
		end
	end
end

function choose(ui, key: string, row, value: string)
	local choice, arg = string.match(value, "^([^=]+)=?(.*)$")
	if choice == "ask-close" then
		ask_close(ui, key, row)
	elseif string.sub(choice, 1, 2) == "s:" then
		ui.send(key, choice, row.group.id)
	else
		ui.send(key, choice, rows.row_key(row.tab.id, row.tab.splitChild) .. "\t" .. arg)
	end
end

-- A tab was dropped among a session's rows, or on its name: that puts it first. Or a split
-- was, from Tern's main area: on a row it joins that tab, on a name it gets its own tab.
local function drop_event(ui, ev)
	local zone, session = string.match(ev.key, "^(%a+):(%d+)$")
	local pane = string.match(ev.value, "^tern%-pane:(%d+)")
	if pane and session and zone ~= "rows" then
		ui.send(ev.key, if zone == "tab" then "join" else "own", pane .. "\t" .. session)
		return
	end
	local id, before = string.match(ev.value, "^tab:(%d+)\t%-?%d*\t(.*)$")
	if not id or not session or zone == "tab" then
		return
	end
	if zone == "head" then
		before = "first"
	else
		before = string.match(before, "^tab:(%d+)$") or "last"
	end
	if before ~= id then
		ui.send(ev.key, "place", id .. "\t" .. session .. " " .. before)
	end
end

local function section_event(ui, ev)
	if not section then
		return
	end
	local tab = "tab:" .. section.tab
	local group = string.match(ev.key, "^d:g:(%w+):head$")
	local item = section_items[ev.key]
	if ev.ev == "click" and (group or ev.key == "sec:head") then
		ui.send(ev.key, "d:fold", section.tab .. "\t" .. (group or ""))
	elseif item and tabs[tab] then
		local kind, which = string.match(item.id, "^(%a+) (.+)$")
		if ev.ev == "click" then
			local where = if ev.target == ev.key .. ":tern" then "tern" elseif ev.target == ev.key .. ":browser" then "browser" else "default"
			ui.send(ev.key, kind, section.tab .. "\t" .. where .. " " .. which)
		elseif ev.ev == "contextmenu" then
			local items = if kind == "file" then {
				{ id = "file=tern " .. which, label = "Open in a split" },
				{ id = "file=browser " .. which, label = "Open in its app" },
				{ id = "file=finder " .. which, label = "Show in Finder" },
			} else open_items(if kind == "pr" then "github" else kind, if kind == "pr" then "PR" elseif kind == "url" then "link" else "ticket", which)
			if kind == "pr" or item.diff then
				add_diff(items, item.diff or which)
			end
			show_menu(ui, tab, tabs[tab], items, ev.key, { side = "below", gap = 0, point = { ev.x, ev.y } })
		end
	end
end

local function head_event(ui, ev, g: Group)
	if ev.ev == "click" then
		ui.send(ev.key, if ev.target == "new:" .. g.id then "s:new" else "s:fold", g.id)
	elseif ev.ev == "contextmenu" then
		ui.menu(ev.key, {
			{ id = "s:new", label = "New tab" },
			{ id = "s:rename", label = "Rename session…" },
			{ id = "s:folder", label = "Set folder…" },
			lock_row(g),
			"-",
			{ id = "s:fold", label = if g.collapsed then "Expand" else "Collapse" },
		}, { x = ev.clientX, y = ev.clientY })
	elseif ev.ev == "menu" and ev.value ~= "" then
		ui.send(ev.key, ev.value, g.id)
	end
end

return {
	mount = draw,
	update = draw,
	event = function(ui, ev)
		if string.sub(ev.key, 1, 4) == "nav:" then
			ui.send(ev.key, string.sub(ev.key, 5), "")
		elseif ev.ev == "drop" then
			drop_event(ui, ev)
		elseif tabs[ev.key] then
			tab_event(ui, ev, tabs[ev.key])
		elseif ev.key == "menu" or string.find(ev.key, "^menu:") or string.find(ev.key, "^m[is]:") then
			menu_event(ui, ev)
		elseif ev.key == "sec:head" or string.sub(ev.key, 1, 2) == "d:" then
			section_event(ui, ev)
		elseif heads[ev.key] then
			head_event(ui, ev, heads[ev.key])
		end
	end,
}
