--[[koala-controller
{
	match = {"LPMiniMK3", "Launchpad Mini MK3"},
	port = {"MIDI", "Port 1"},
}
]]

-- Novation Launchpad Mini MK3 controller script for Koala.
--
-- Programmer's reference:
-- https://fael-downloads-prod.focusrite.com/customer/prod/s3fs-public/downloads/Launchpad%20Mini%20-%20Programmers%20Reference%20Manual.pdf
--
-- Koala's four 16-pad banks map onto the 8x8 grid as quadrants:
--
--       x 0..3   x 4..7
--     +--------+--------+
--     | bank B | bank D |   y 4..7 (top half)
--     +--------+--------+
--     | bank A | bank C |   y 0..3 (bottom half)
--     +--------+--------+
--
-- Within a bank pad 0 is top-left, pad 15 bottom-right, as on Koala's screen.
-- In programmer mode a grid button's note number is (x+1) + (y+1)*10 with
-- y = 0 the bottom row, so notes 11..88. 19/29/../89 are the right-hand side
-- buttons and 91..98 the top row; those send CCs, not notes.
--
-- The Keys button works like KEYS on screen: press it and the pads with
-- samples pulse, tap one and the grid becomes a chromatic keyboard for that
-- pad (root at bottom-left, a semitone per column, a fourth per row, Koala's
-- own grid keyboard with "vertical moves in 4ths"), press Keys again to leave.
--
-- See https://koalasampler.com/developer/lua/ for the host API this script uses.

local lp = {}

lp.name = "Launchpad Mini Mk3"

-- pad taps on the device select / record like screen taps whatever the MIDI
-- settings say; needed so the pad tapped after Keys becomes the keyboard pad

-------------------------------------------------------------------------------
-- grid geometry
-------------------------------------------------------------------------------

local function grid_note(x, y)
	return x + 1 + (y + 1) * 10
end

local function pad_to_note(pad)
	local bank = pad // 16
	local p = pad % 16
	local x = p % 4
	local y = 3 - p // 4
	if bank > 1 then x = x + 4 end
	if bank % 2 == 1 then y = y + 4 end
	return grid_note(x, y)
end

-- Static note -> pad table. Koala reads this once at load time and answers
-- incoming notes from it on the audio thread, so it has to be a plain table,
-- not a function.
lp.padMap = {}
for pad = 0, koala.NUM_PADS - 1 do
	lp.padMap[pad_to_note(pad)] = pad
end

-- Keyboard mode layout. Koala plays the selected pad at (MIDI note - 60)
-- semitones, so bottom-left = 60 = the pad's root.
local KEYBOARD_ROOT = 60
local KEYBOARD_ROW_STEP = 5

local function keyboard_pitch(x, y)
	return KEYBOARD_ROOT + x + y * KEYBOARD_ROW_STEP
end

-- Static too, same rules as padMap.
lp.keyboardMap = {}
for y = 0, 7 do
	for x = 0, 7 do
		lp.keyboardMap[grid_note(x, y)] = keyboard_pitch(x, y)
	end
end

-------------------------------------------------------------------------------
-- colours
-------------------------------------------------------------------------------

-- Launchpad colour palette indices
local OFF = 0
local DARK_GREY = 1
local WHITE = 3
local RED = 120
local LIGHT_BLUE = 37
local OTHER_BLUE = 41

-- In programmer mode the top row and right column are CC buttons, 0xB0 with
-- value 127 on press / 0 on release; their LEDs are set with the same CC.
local CC_KEYS = 97

-- The 128-entry palette (index 0..127) as the device shows it, in 0..255 RGB.
local palette = {
	{0x61,0x61,0x61}, {0xB3,0xB3,0xB3}, {0xDD,0xDD,0xDD}, {0xFF,0xFF,0xFF},
	{0xFF,0xB3,0xB3}, {0xFE,0x61,0x62}, {0xDD,0x61,0x61}, {0xB3,0x62,0x61},
	{0xFE,0xF3,0xD5}, {0xFF,0xB2,0x62}, {0xDE,0x8B,0x63}, {0xB2,0x75,0x62},
	{0xFF,0xEE,0xA0}, {0xFF,0xFF,0x63}, {0xDD,0xDD,0x61}, {0xB5,0xB2,0x61},
	{0xDC,0xFF,0xA1}, {0xC2,0xFF,0x61}, {0xA1,0xDC,0x64}, {0x82,0xB3,0x60},
	{0xC0,0xFF,0xB2}, {0x5F,0xFF,0x5F}, {0x63,0xDC,0x61}, {0x61,0xB2,0x63},
	{0xC1,0xFF,0xBE}, {0x60,0xFF,0x89}, {0x60,0xDD,0x73}, {0x62,0xB2,0x69},
	{0xC0,0xFF,0xCC}, {0x61,0xFF,0xCC}, {0x60,0xDD,0xA1}, {0x61,0xB3,0x81},
	{0xC2,0xFE,0xF2}, {0x61,0xFE,0xE9}, {0x61,0xDD,0xC1}, {0x62,0xB2,0x95},
	{0xC2,0xF2,0xFF}, {0x62,0xEC,0xFE}, {0x60,0xC6,0xDC}, {0x62,0xA1,0xB2},
	{0xC3,0xDD,0xFF}, {0x61,0xC7,0xFF}, {0x60,0xA0,0xDD}, {0x60,0x81,0xB4},
	{0xA0,0x8C,0xFF}, {0x61,0x5F,0xFE}, {0x61,0x60,0xDF}, {0x60,0x61,0xB3},
	{0xCB,0xB3,0xFE}, {0xA1,0x61,0xFF}, {0x80,0x60,0xDF}, {0x74,0x61,0xB3},
	{0xFD,0xB3,0xFE}, {0xFF,0x60,0xFF}, {0xDD,0x61,0xDB}, {0xB4,0x61,0xB3},
	{0xFD,0xB3,0xD4}, {0xFE,0x61,0xC0}, {0xDB,0x61,0xA2}, {0xB3,0x60,0x8C},
	{0xFF,0x76,0x62}, {0xEA,0xB3,0x61}, {0xDE,0xC2,0x5F}, {0xA1,0xA1,0x61},
	{0x60,0xB3,0x61}, {0x62,0xB2,0x8B}, {0x63,0x8A,0xD5}, {0x60,0x60,0xFF},
	{0x61,0xB2,0xB5}, {0x8D,0x62,0xF1}, {0xCD,0xB2,0xC1}, {0x8B,0x76,0x7F},
	{0xFE,0x60,0x64}, {0xF3,0xFE,0xA0}, {0xF0,0xFB,0x61}, {0xCC,0xFD,0x63},
	{0x78,0xDC,0x62}, {0x60,0xFF,0xCC}, {0x60,0xEA,0xFE}, {0x64,0x9E,0xFF},
	{0x8D,0x60,0xFF}, {0xCE,0x61,0xFC}, {0xEB,0x8D,0xDD}, {0xA0,0x76,0x60},
	{0xFF,0xA1,0x63}, {0xDC,0xF9,0x5F}, {0xD4,0xFF,0x8B}, {0x5F,0xFE,0x63},
	{0xB0,0xFF,0x9F}, {0xCB,0xFB,0xD4}, {0xB3,0xFF,0xF5}, {0xCB,0xE5,0xFE},
	{0xA1,0xC2,0xF5}, {0xD4,0xC1,0xF8}, {0xF9,0x8B,0xFF}, {0xFC,0x62,0xC8},
	{0xF9,0xC5,0x62}, {0xF4,0xED,0x5F}, {0xE4,0xFF,0x64}, {0xDD,0xCA,0x61},
	{0xB4,0xA0,0x63}, {0x61,0xBA,0x78}, {0x74,0xC3,0x8A}, {0x81,0x82,0xA1},
	{0x81,0x8C,0xCC}, {0xCB,0xAA,0x81}, {0xDD,0x61,0x61}, {0xF7,0xB3,0xA0},
	{0xF9,0xBA,0x77}, {0xFF,0xF4,0x8B}, {0xEA,0xF9,0xA4}, {0xD5,0xEE,0x76},
	{0x81,0x82,0xA1}, {0xF9,0xF9,0xD7}, {0xDB,0xFD,0xE4}, {0xE9,0xEA,0xFE},
	{0xE4,0xD3,0xFF}, {0xB6,0xB6,0xB6}, {0xD5,0xD5,0xD5}, {0xF9,0xFF,0xFF},
	{0xE9,0x60,0x60}, {0xAB,0x5F,0x61}, {0x83,0xF5,0x60}, {0x5F,0xB2,0x60},
	{0xF3,0xEE,0x5E}, {0xB5,0xA0,0x61}, {0xED,0xC3,0x61}, {0xC0,0x75,0x60},
}

-- nearest palette index to an RGB colour in 0..1, memoised per 24-bit colour
local nearest_cache = {}
local function nearest_colour(r, g, b)
	local r8 = math.floor(r * 255 + 0.5)
	local g8 = math.floor(g * 255 + 0.5)
	local b8 = math.floor(b * 255 + 0.5)
	local key = (r8 << 16) | (g8 << 8) | b8
	local hit = nearest_cache[key]
	if hit then return hit end

	local best, best_d = 0, math.huge
	for i = 1, #palette do
		local p = palette[i]
		local dr, dg, db = r8 - p[1], g8 - p[2], b8 - p[3]
		local d = dr * dr + dg * dg + db * db
		if d < best_d then
			best_d = d
			best = i - 1
		end
	end
	nearest_cache[key] = best
	return best
end

-- the colour a pad shows on screen, or nil if the pad is empty
local function pad_display_colour(pad)
	local bank = pad // 16
	local chequer = (bank == 1 or bank == 2)
	local r, g, b, a = koala.padColour(pad)
	if not r then return nil end
	if a == 0 then
		-- no custom colour: alternate blues so the quadrants read as banks
		return chequer and OTHER_BLUE or LIGHT_BLUE
	end
	return nearest_colour(r, g, b)
end

-------------------------------------------------------------------------------
-- LEDs
-------------------------------------------------------------------------------

-- LED behaviour, selected by the MIDI channel of the note-on / CC
local SOLID = 0
local FLASHING = 1
local PULSING = 2

local on_pads = {}      -- pad -> true while sounding (pad mode)
local on_pitches = {}   -- MIDI note -> count while sounding (keyboard mode)
local led_cache = {}    -- grid note / cc -> last (colour, effect) sent, so we only send changes

-- grid button: note-on, channel = effect
local function send_led(note, colour, effect)
	effect = effect or SOLID
	if type(colour) ~= "number" then
		-- never happened in tests; if it does, say what and carry on rather than die
		koala.log("send_led: bad colour for note", note, type(colour), tostring(colour))
		return
	end
	local state = colour * 4 + effect
	if led_cache[note] == state then return end
	led_cache[note] = state
	koala.sendMidi(0x90 + effect, note, colour)
end

-- top row / right column button: CC, channel = effect
local function send_cc_led(cc, colour, effect)
	effect = effect or SOLID
	local state = colour * 4 + effect
	local key = "cc" .. cc
	if led_cache[key] == state then return end
	led_cache[key] = state
	koala.sendMidi(0xB0 + effect, cc, colour)
end

-- pad mode -------------------------------------------------------------------

-- colour, effect
local function pad_led(pad)
	if on_pads[pad] then return WHITE, SOLID end
	local c = pad_display_colour(pad)
	if c then
		-- KEYS held on screen or on the device: the pads you can pick pulse
		if koala.padChooseMode() == "keyboard" then return c, PULSING end
		return c, SOLID
	end
	-- empty pad: red = armed to record from this pad
	if koala.section() == koala.SECTION_SAMPLE and koala.midiCanRecord() then
		return RED, SOLID
	end
	return OFF, SOLID
end

local function refresh_pad(pad)
	send_led(pad_to_note(pad), pad_led(pad))
end

-- keyboard mode --------------------------------------------------------------

local BLACK_KEY = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }

local function key_colour(midi_note)
	if on_pitches[midi_note] then return WHITE end
	local pitch_class = midi_note % 12
	if pitch_class == 0 then
		-- roots in the colour of the pad being played
		local sel = koala.selectedPads()
		local c = sel[1] and pad_display_colour(sel[1])
		return c or LIGHT_BLUE
	end
	if BLACK_KEY[pitch_class] then return OFF end
	return DARK_GREY
end

local function refresh_key(x, y)
	send_led(grid_note(x, y), key_colour(keyboard_pitch(x, y)), SOLID)
end

-- every grid button that plays this MIDI note (the 4ths layout repeats notes)
local function refresh_pitch(midi_note)
	for y = 0, 7 do
		local x = midi_note - KEYBOARD_ROOT - y * KEYBOARD_ROW_STEP
		if x >= 0 and x <= 7 then refresh_key(x, y) end
	end
end

-- both -----------------------------------------------------------------------

local function refresh_all()
	if koala.keyboardMode() then
		for y = 0, 7 do
			for x = 0, 7 do
				refresh_key(x, y)
			end
		end
	else
		for pad = 0, koala.NUM_PADS - 1 do
			refresh_pad(pad)
		end
	end
end

-- lit while in keyboard mode, pulsing while picking the pad for it
local function refresh_keys_button()
	if koala.keyboardMode() then
		send_cc_led(CC_KEYS, WHITE, SOLID)
	elseif koala.padChooseMode() == "keyboard" then
		send_cc_led(CC_KEYS, WHITE, PULSING)
	else
		send_cc_led(CC_KEYS, OFF, SOLID)
	end
end

-------------------------------------------------------------------------------
-- callbacks from Koala
-------------------------------------------------------------------------------

function lp.connected()
	-- programmer mode: every button is a plain note, LEDs driven by note-ons
	koala.sendMidi(0xF0, 0x00, 0x20, 0x29, 0x02, 0x0D, 0x0E, 0x01, 0xF7)
	led_cache = {}
	refresh_all()
	refresh_keys_button()
end

function lp.noteOn(pad, pitch)
	if koala.keyboardMode() then
		local midi_note = KEYBOARD_ROOT + math.floor(pitch + 0.5)
		on_pitches[midi_note] = (on_pitches[midi_note] or 0) + 1
		refresh_pitch(midi_note)
	else
		on_pads[pad] = true
		refresh_pad(pad)
	end
end

function lp.noteOff(pad, pitch)
	local midi_note = KEYBOARD_ROOT + math.floor(pitch + 0.5)
	local n = on_pitches[midi_note]
	if n then
		on_pitches[midi_note] = (n > 1) and (n - 1) or nil
	end
	on_pads[pad] = nil
	if koala.keyboardMode() then
		refresh_pitch(midi_note)
	else
		refresh_pad(pad)
	end
end

-- anything else that changes in Koala: one callback, the name says what
local on_changed = {
	pads = refresh_all,
	section = refresh_all,
	midiCanRecord = refresh_all,
	selection = function()
		-- in keyboard mode the roots take the selected pad's colour
		if koala.keyboardMode() then refresh_all() end
	end,
	chooseMode = function()
		refresh_all()
		refresh_keys_button()
	end,
	keyboardMode = function()
		on_pads = {}
		on_pitches = {}
		-- full repaint: the grid changes meaning, don't trust what's lit
		led_cache = {}
		refresh_all()
		refresh_keys_button()
	end,
}

function lp.changed(what, detail)
	local handler = on_changed[what]
	if handler then handler(detail) end
end

-- raw MIDI from the Launchpad's input port, on top of the notes Koala already
-- routes through padMap / keyboardMap
function lp.midiReceived(bytes)
	if #bytes ~= 3 then return end
	local status, cc, value = bytes[1] & 0xF0, bytes[2], bytes[3]
	if status ~= 0xB0 or value == 0 then return end
	if cc == CC_KEYS then
		-- same as tapping KEYS on screen: pick a pad, play it, press again to leave
		koala.trigger("/keyboard/toggle")
	end
end

return lp
