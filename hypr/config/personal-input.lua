-- English, Persian and German, cycled with Alt + Shift.
-- Never re-add compose:caps or shift:both_capslock_cancel: they move the
-- Caps Lock function off the Caps Lock key onto Shift, and Shift is half
-- of the Alt + Shift language shortcut, so the layout stops switching.
hl.config({
	input = {
		kb_layout = "us,ir,de",
		kb_options = "grp:alt_shift_toggle",
	},
})
