--[[koala-controller
{
	-- Novation Launchpad Mini MK3. Two port pairs: "LPMiniMK3 MIDI" /
	-- "LPMiniMK3 DAW" on macOS, "Launchpad Mini MK3 Port 1" / "Port 2" on
	-- Windows/Linux. Programmer mode talks on the MIDI / Port 1 pair.
	match = {"LPMiniMK3", "Launchpad Mini MK3"},
	port = {"MIDI", "Port 1"},
	enabled = false, -- switched off for now
}
]]

-- Novation Launchpad Mini MK3 controller script for Koala: two-bank layout.
--
-- Programmer's reference:
-- https://fael-downloads-prod.focusrite.com/customer/prod/s3fs-public/downloads/Launchpad%20Mini%20-%20Programmers%20Reference%20Manual.pdf
--
-- In programmer mode a grid button's note number is (x+1) + (y+1)*10 with
-- y = 0 the bottom row, so notes 11..88. The top row and the right-hand
-- column are CC buttons (91..98 and 89, 79, ... 19), value 127 on press.
--
--        x: 0    1    2    3    4    5    6    7        right column
--   y=7  seq  seq  seq  seq  seq  seq  seq  seq        CC 89: sequences 1-16 / 17-32
--   y=6  seq  seq  seq  seq  seq  seq  seq  seq        CC 79: play (green)
--   y=5   .    .    .    .    .    .    .    .         CC 69: record (red)
--   y=4   A    B    C    D    A    B    C    D   <- bank for the quadrant below
--   y=3  +-- left quadrant --+-- right quadrant -+
--   y=2  |  16 pads of the   |  16 pads of the   |
--   y=1  |  bank picked on   |  bank picked on   |
--   y=0  |  y=4, x 0..3      |  y=4, x 4..7      |
--
-- Each quadrant shows one of Koala's four 16-pad banks, laid out as on
-- screen (pad 0 top-left). Both can show the same bank. Top two rows pick
-- the pattern (current white, cued flashing, filled yellow, empty dim).
-- The Keys button (top row, CC 97) works like KEYS on screen: press it,
-- the pads with samples pulse, tap one and the whole grid becomes a
-- chromatic keyboard for that pad (the side buttons keep working); press
-- Keys again to leave.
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

local function note_xy(note)
	return note % 10 - 1, note // 10 - 1
end

-- CC buttons
local CC_SEQ_HALF = 89
local CC_PLAY = 79
local CC_RECORD = 69
local CC_KEYS = 97

-------------------------------------------------------------------------------
-- view state (lives as long as the device is connected)
-------------------------------------------------------------------------------

local quadrant_bank = { 0, 1 }   -- [1] = left quadrant (x 0..3), [2] = right (x 4..7)
local seq_base = 0               -- 0 or 16: which half of the 32 sequences the top rows show

-- pad p (0..15) of a bank sits at (x, y) within its 4x4 quadrant, pad 0 top-left
local function quadrant_xy(p)
	return p % 4, 3 - p // 4
end

local function quadrant_note(q, p)
	local x, y = quadrant_xy(p)
	return grid_note(x + (q - 1) * 4, y)
end

-- sequence i (0..15 within the shown half) is on the top two rows, left to right
local function sequence_note(i)
	return grid_note(i % 8, 7 - i // 8)
end

-------------------------------------------------------------------------------
-- note tables
-------------------------------------------------------------------------------

-- Everything outside the quadrants is DO_NOT_MAP so Koala swallows those
-- notes and this script handles them in midiReceived.
local function build_pad_map()
	local map = {}
	for y = 0, 7 do
		for x = 0, 7 do
			map[grid_note(x, y)] = koala.DO_NOT_MAP
		end
	end
	for q = 1, 2 do
		for p = 0, 15 do
			map[quadrant_note(q, p)] = quadrant_bank[q] * 16 + p
		end
	end
	return map
end

lp.padMap = build_pad_map()

-- keyboard mode: the whole grid is a chromatic keyboard, root at
-- bottom-left, a semitone per column, a fourth per row
local KEYBOARD_ROOT = 60
local KEYBOARD_ROW_STEP = 5

local function keyboard_pitch(x, y)
	return KEYBOARD_ROOT + x + y * KEYBOARD_ROW_STEP
end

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
local RED = 5
local DIM_RED = 7
local YELLOW = 13
local GREEN = 21
local DIM_GREEN = 23
local ARMED_RED = 120
-- one hue per bank for pads without a custom colour
local BANK_COLOUR = { 37, 41, 49, 33 }

-- LED behaviour, selected by the MIDI channel of the note-on / CC
local SOLID = 0
local FLASHING = 1
local PULSING = 2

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

-- the colour a pad shows, or nil if the pad is empty
local function pad_display_colour(pad)
	local r, g, b, a = koala.padColour(pad)
	if not r then return nil end
	if a == 0 then
		-- no custom colour: the bank's hue
		return BANK_COLOUR[pad // 16 + 1]
	end
	return nearest_colour(r, g, b)
end

-------------------------------------------------------------------------------
-- LEDs
-------------------------------------------------------------------------------

local on_pads = {}      -- pad -> true while sounding (pad mode)
local on_pitches = {}   -- MIDI note -> count while sounding (keyboard mode)
local led_cache = {}    -- grid note / "cc<n>" -> last (colour, effect) sent

local function send_led(note, colour, effect)
	effect = effect or SOLID
	if type(colour) ~= "number" then
		koala.log("send_led: bad colour for note", note, type(colour), tostring(colour))
		return
	end
	local state = colour * 4 + effect
	if led_cache[note] == state then return end
	led_cache[note] = state
	koala.sendMidi(0x90 + effect, note, colour)
end

local function send_cc_led(cc, colour, effect)
	effect = effect or SOLID
	local state = colour * 4 + effect
	local key = "cc" .. cc
	if led_cache[key] == state then return end
	led_cache[key] = state
	koala.sendMidi(0xB0 + effect, cc, colour)
end

-- quadrants (pad mode) --------------------------------------------------------

-- colour, effect for pad `pad` shown in a quadrant
local function pad_led(pad)
	if on_pads[pad] then return WHITE, SOLID end
	local c = pad_display_colour(pad)
	if c then
		-- KEYS held: the pads you can pick pulse
		if koala.padChooseMode() == "keyboard" then return c, PULSING end
		return c, SOLID
	end
	-- empty pad: red = armed to record from this pad
	if koala.section() == koala.SECTION_SAMPLE and koala.midiCanRecord() then
		return ARMED_RED, SOLID
	end
	return OFF, SOLID
end

local function refresh_quadrant(q)
	local bank = quadrant_bank[q]
	for p = 0, 15 do
		send_led(quadrant_note(q, p), pad_led(bank * 16 + p))
	end
end

-- repaint one pad wherever it is showing (both quadrants can show its bank)
local function refresh_pad(pad)
	local bank, p = pad // 16, pad % 16
	for q = 1, 2 do
		if quadrant_bank[q] == bank then
			send_led(quadrant_note(q, p), pad_led(pad))
		end
	end
end

-- lower half as keyboard ------------------------------------------------------

local BLACK_KEY = { [1] = true, [3] = true, [6] = true, [8] = true, [10] = true }

local function key_colour(midi_note)
	if on_pitches[midi_note] then return WHITE end
	local pitch_class = midi_note % 12
	if pitch_class == 0 then
		-- roots in the colour of the pad being played
		local sel = koala.selectedPads()
		local c = sel[1] and pad_display_colour(sel[1])
		return c or BANK_COLOUR[1]
	end
	if BLACK_KEY[pitch_class] then return OFF end
	return DARK_GREY
end

local function refresh_key(x, y)
	send_led(grid_note(x, y), key_colour(keyboard_pitch(x, y)), SOLID)
end

-- every key that plays this MIDI note (the 4ths layout repeats notes)
local function refresh_pitch(midi_note)
	for y = 0, 7 do
		local x = midi_note - KEYBOARD_ROOT - y * KEYBOARD_ROW_STEP
		if x >= 0 and x <= 7 then refresh_key(x, y) end
	end
end

-- the grid: a keyboard, or the two quadrants (the rows above them are
-- painted by refresh_bank_row / refresh_sequences)
local function refresh_lower()
	if koala.keyboardMode() then
		for y = 0, 7 do
			for x = 0, 7 do
				refresh_key(x, y)
			end
		end
	else
		refresh_quadrant(1)
		refresh_quadrant(2)
	end
end

-- upper half (not while the keyboard has the grid) ---------------------------

local function refresh_bank_row()
	if koala.keyboardMode() then return end
	for q = 1, 2 do
		for b = 0, 3 do
			local colour = (quadrant_bank[q] == b) and BANK_COLOUR[b + 1] or DARK_GREY
			send_led(grid_note((q - 1) * 4 + b, 4), colour, SOLID)
		end
	end
	for x = 0, 7 do
		send_led(grid_note(x, 5), OFF, SOLID)
	end
end

local function refresh_sequences()
	-- the half toggle LED is a side button, always current
	send_cc_led(CC_SEQ_HALF, (seq_base == 16) and WHITE or DARK_GREY, SOLID)
	if koala.keyboardMode() then return end
	local current = koala.sequence()
	for i = 0, 15 do
		local seq = seq_base + i
		local colour, effect = DARK_GREY, SOLID
		if seq == current then
			colour = WHITE
		elseif koala.sequencePending(seq) then
			colour, effect = WHITE, FLASHING
		elseif koala.sequenceHasNotes(seq) then
			colour = YELLOW
		end
		send_led(sequence_note(i), colour, effect)
	end
end

local function refresh_transport()
	send_cc_led(CC_PLAY, koala.isPlaying() and GREEN or DIM_GREEN, SOLID)
	send_cc_led(CC_RECORD, koala.isRecordingSequence() and RED or DIM_RED, SOLID)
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

local function refresh_all()
	refresh_lower()
	refresh_bank_row()
	refresh_sequences()
	refresh_transport()
	refresh_keys_button()
end

-------------------------------------------------------------------------------
-- callbacks from Koala
-------------------------------------------------------------------------------

function lp.connected()
	-- programmer mode: every button is a plain note / CC, LEDs driven by us
	koala.sendMidi(0xF0, 0x00, 0x20, 0x29, 0x02, 0x0D, 0x0E, 0x01, 0xF7)
	led_cache = {}
	refresh_all()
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

-- anything else: one callback, the name says what
local on_changed = {
	pads = refresh_lower,
	section = refresh_lower,
	midiCanRecord = refresh_lower,
	selection = function()
		-- in keyboard mode the roots take the selected pad's colour
		if koala.keyboardMode() then refresh_lower() end
	end,
	chooseMode = function()
		refresh_lower()
		refresh_keys_button()
	end,
	keyboardMode = function()
		on_pads = {}
		on_pitches = {}
		-- the whole grid changes meaning: repaint it from scratch
		for y = 0, 7 do
			for x = 0, 7 do
				led_cache[grid_note(x, y)] = nil
			end
		end
		refresh_all()
	end,
	sequence = refresh_sequences,
	sequences = refresh_sequences,
	transport = refresh_transport,
}

function lp.changed(what, detail)
	local handler = on_changed[what]
	if handler then handler(detail) end
end

-------------------------------------------------------------------------------
-- buttons
-------------------------------------------------------------------------------

local function bank_button(q, bank)
	if quadrant_bank[q] == bank then return end
	quadrant_bank[q] = bank
	koala.setPadMap(build_pad_map())
	refresh_bank_row()
	if not koala.keyboardMode() then refresh_quadrant(q) end
end

local function sequence_button(i)
	koala.selectSequence(seq_base + i)
	-- cued or switched, either way the LEDs change
	refresh_sequences()
end

-- raw MIDI from the Launchpad's input port. Quadrant notes also reach us but
-- Koala already routed those through padMap / keyboardMap.
function lp.midiReceived(bytes)
	if #bytes ~= 3 then return end
	local status, data, value = bytes[1] & 0xF0, bytes[2], bytes[3]
	if value == 0 then return end  -- releases

	if status == 0x90 then
		-- in keyboard mode every grid button is a key, Koala has them already
		if koala.keyboardMode() then return end
		local x, y = note_xy(data)
		if y == 4 then
			bank_button(x // 4 + 1, x % 4)
		elseif y >= 6 then
			sequence_button((7 - y) * 8 + x)
		end
	elseif status == 0xB0 then
		if data == CC_KEYS then
			-- same as tapping KEYS on screen: pick a pad, play it, press again to leave
			koala.trigger("/keyboard/toggle")
		elseif data == CC_PLAY then
			koala.trigger("/sequencer/play/toggle")
		elseif data == CC_RECORD then
			koala.trigger("/sequencer/record/toggle")
		elseif data == CC_SEQ_HALF then
			seq_base = 16 - seq_base
			refresh_sequences()
		end
	end
end

return lp
