-- Row identities shared by the model and the panel: a tab's own row is its tab id; a split
-- chat's row is its tab id and pane id joined with a colon.

local rows = {}

function rows.row_key(tab: number | string, pane: number | string?): string
	local key = tostring(tab)
	if pane ~= nil then
		key ..= ":" .. tostring(pane)
	end
	return key
end

function rows.parse_row_key(key: string): (number?, number?)
	local tab, pane = string.match(key, "^(%d+):(%d+)$")
	if tab then
		return tonumber(tab), tonumber(pane)
	end
	local only = string.match(key, "^(%d+)$")
	return if only then tonumber(only) else nil, nil
end

return rows
