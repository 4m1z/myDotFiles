-- Workspaces 1..3 always exist.
--
-- The official CachyOS config only declares workspaces 1..3, so jumping to
-- an unused workspace did nothing and a window could not be moved there.
-- `persistent = true` creates them at startup and keeps them alive.
for workspace = 1, 3 do
	local rule = {
		workspace = tostring(workspace),
		monitor = MONITOR1,
		persistent = true,
	}
	if workspace == 1 then
		rule.default = true
	end
	hl.workspace_rule(rule)
end
