-- Frame Ask: runs on Brilliant Labs Frame.
-- Tap the glasses to take a photo and send it to the phone; the phone asks
-- Claude and sends the answer back to show in the lens.
-- The iOS app uploads this file as main.lua whenever APP_VERSION changes.

APP_VERSION = "1"

local LINE_H = 60          -- pixels per text line
local MAX_LINES = 6        -- lines per page (display is 640x400)
local SHOW_S = 30          -- seconds an answer stays up
local WAIT_S = 45          -- seconds to wait for an answer before giving up
local IDLE_SLEEP_S = 300   -- seconds of no taps before deep sleep (a tap wakes it)

-- phone -> glasses (first byte of the raw payload)
local MSG_TEXT = 0x10      -- part of an answer, more follows
local MSG_TEXT_END = 0x11  -- last part of an answer
local MSG_CAPTURE = 0x12   -- take a photo now (the "Ask" button in the app)
local MSG_CLEAR = 0x13     -- clear the display
local MSG_STATUS = 0x14    -- one-line status message

-- glasses -> phone
local OUT_IMG = "\x01"
local OUT_IMG_END = "\x02"
local OUT_HELLO = "\x05"

local rx = ""
local inbox = nil
local status_in = nil
local tapped = false
local capture_req = false
local clear_req = false

frame.bluetooth.receive_callback(function(d)
  local t = string.byte(d, 1)
  if t == MSG_TEXT then
    rx = rx .. string.sub(d, 2)
  elseif t == MSG_TEXT_END then
    inbox = rx .. string.sub(d, 2)
    rx = ""
  elseif t == MSG_CAPTURE then
    capture_req = true
  elseif t == MSG_CLEAR then
    clear_req = true
  elseif t == MSG_STATUS then
    status_in = string.sub(d, 2)
  end
end)

frame.imu.tap_callback(function() tapped = true end)

local function split(s, sep)
  local out = {}
  for part in string.gmatch(s .. sep, "(.-)" .. sep) do
    table.insert(out, part)
  end
  return out
end

local function draw(lines, color)
  for i, line in ipairs(lines) do
    if i > MAX_LINES then break end
    if color then
      frame.display.text(line, 1, 1 + (i - 1) * LINE_H, { color = color })
    else
      frame.display.text(line, 1, 1 + (i - 1) * LINE_H)
    end
  end
  frame.display.show()
end

local function clear()
  frame.display.text(" ", 1, 1)
  frame.display.show()
end

local function status(msg)
  draw({ msg }, "SKYBLUE")
end

-- Send to the phone, retrying while the Bluetooth buffer is full.
-- Gives up after ~3 s so a lost connection can't hang the glasses.
local function send(data)
  for _ = 1, 300 do
    if pcall(frame.bluetooth.send, data) then return true end
    frame.sleep(0.01)
  end
  return false
end

local function capture_and_send()
  status("Looking...")
  frame.camera.capture { resolution = 512, quality = "MEDIUM" }
  if frame.camera.image_ready then
    while not frame.camera.image_ready() do frame.sleep(0.05) end
  else
    frame.sleep(0.5)
  end
  local size = frame.bluetooth.max_length() - 1
  local n = 0
  while true do
    local chunk = frame.camera.read(size)
    if chunk == nil then break end
    if not send(OUT_IMG .. chunk) then
      status("Phone not connected")
      return false
    end
    n = n + 1
  end
  send(OUT_IMG_END .. tostring(n))
  status("Thinking...")
  return true
end

local pages = nil
local page = 0
local shown_at = 0
local waiting_since = nil
local last_tap = frame.time.utc()
local hint_until = frame.time.utc() + 3

local function show_page()
  draw(split(pages[page], "\n"))
end

status("Tap to ask")
send(OUT_HELLO .. APP_VERSION)

local function step()
  local now = frame.time.utc()

  if inbox then
    pages = split(inbox, "\f")
    page = 1
    inbox = nil
    waiting_since = nil
    shown_at = now
    show_page()
  end

  if status_in then
    status(status_in)
    status_in = nil
    waiting_since = nil
    hint_until = now + 5
  end

  if clear_req then
    clear_req = false
    pages = nil
    clear()
  end

  if tapped or capture_req then
    local was_tap = tapped
    tapped = false
    capture_req = false
    last_tap = now
    if was_tap and pages and page < #pages then
      -- tap pages through a long answer
      page = page + 1
      shown_at = now
      show_page()
    elseif was_tap and pages then
      -- tap on the last page dismisses it
      pages = nil
      clear()
    else
      pages = nil
      if capture_and_send() then waiting_since = now end
    end
  end

  if pages and now - shown_at > SHOW_S then
    pages = nil
    clear()
  end

  if waiting_since and now - waiting_since > WAIT_S then
    waiting_since = nil
    status("No answer")
    hint_until = now + 3
  end

  if hint_until and now > hint_until and not pages and not waiting_since then
    hint_until = nil
    clear()
  end

  if not pages and not waiting_since then
    -- keep exposure tuned so a photo is ready the moment you tap
    frame.camera.auto {}
  end

  if now - last_tap > IDLE_SLEEP_S and not waiting_since then
    clear()
    frame.sleep() -- deep sleep until the next tap
    last_tap = frame.time.utc()
  end
end

while true do
  local ok, err = pcall(step)
  if not ok then
    print("err:" .. string.sub(tostring(err), 1, 80))
    frame.sleep(0.5)
  end
  frame.sleep(0.1)
end
