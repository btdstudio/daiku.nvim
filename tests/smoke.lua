-- Run from the repo root: nvim --headless -u NONE -l tests/smoke.lua
-- With -l, a failed assertion exits non-zero.
local repo = vim.fn.getcwd()
vim.opt.rtp:prepend(repo)
vim.cmd("runtime plugin/daiku.lua")
vim.o.number = true

local daiku = require("daiku")
local cli = require("daiku.cli")
local view = require("daiku.view")
local workspace = require("daiku.workspace")
local state = view._debug_state()

local tmp = vim.fn.tempname()
vim.fn.mkdir(tmp, "p")
tmp = vim.uv.fs_realpath(tmp)

local function make(name, files)
  local dir = tmp .. "/" .. name
  vim.fn.mkdir(dir .. "/plan", "p")
  for file, text in pairs(files or {}) do
    vim.fn.writefile({ text }, dir .. "/" .. file)
  end
  return dir
end

local function setup(opts)
  daiku.setup(vim.tbl_extend("force", {
    daiku_cmd = repo .. "/tests/fake-daiku",
    default_tab = "plan",
    watch = false,
  }, opts or {}))
end

local function text()
  return table.concat(vim.api.nvim_buf_get_lines(state.buf, 0, -1, false), "\n")
end

local function wait_for(what, cond)
  assert(vim.wait(3000, cond, 10), "timed out waiting for " .. what)
end

local function wait_text(s)
  wait_for(s, function()
    return text():find(s, 1, true) ~= nil
  end)
end

local function press(line, keys)
  vim.api.nvim_win_set_cursor(state.win, { line, 0 })
  vim.api.nvim_feedkeys(vim.keycode(keys), "x", false)
end

local function test(name, fn)
  setup()
  fn()
  daiku.close()
  vim.cmd("silent! only")
  io.stdout:write("ok: " .. name .. "\n")
end

local ws = make("ws", { ["a.md"] = "hi" })

test("command and envelope", function()
  assert(vim.fn.exists(":Daiku") == 2)
  local env, err = cli.decode_envelope('{"schema":1,"data":{"ok":true},"error":null}')
  assert(not err and env and env.data.ok == true and env.error == nil)
end)

test("directory names are never executed or expanded", function()
  for _, name in ipairs({ "x`touch PWNED`", "br[ab]", "a$b" }) do
    local dir = make(name, { ["a.md"] = "hi" })
    vim.api.nvim_set_current_dir(dir)
    assert(workspace.resolve() == dir, name)
    vim.cmd("Daiku open")
    wait_text("▸")
    press(4, "l")
    wait_text("a.md")
    press(6, "<CR>")
    assert(vim.api.nvim_buf_get_name(0) == dir .. "/a.md", name)
    daiku.close()
    assert(vim.fn.filereadable(dir .. "/PWNED") == 0, "ran a command from a directory name")
    vim.api.nvim_set_current_dir(repo)
  end
  assert(workspace.normalize("`touch " .. tmp .. "/PWNED`"))
  assert(vim.fn.filereadable(tmp .. "/PWNED") == 0)
end)

test("normalize expands ~ and $VAR", function()
  vim.env.DAIKU_TEST = tmp
  assert(workspace.normalize("$DAIKU_TEST/ws/") == ws)
  assert(workspace.normalize("~") == vim.fs.normalize("~"))
end)

test("late responses from another workspace are dropped", function()
  daiku.open(make("slow-ws", { slow = "" }))
  daiku.open(ws)
  wait_text("▸ ◌ ws")
  vim.wait(1300)
  assert(not text():find("slow-ws", 1, true), text())
end)

test("multi-line watch errors render", function()
  setup({ watch = true })
  daiku.open(make("watch-fails", { ["watch-fails"] = "" }))
  wait_text("live off: line one")
  assert(vim.bo[state.buf].modifiable == false)
end)

test("newlines in data render", function()
  daiku.open(make("newline", { ["view.json"] = '{"data":{"plan":{"ideas":[{"id":1,"title":"a\\nb"}]}}}' }))
  wait_text("1 a b")
end)

test("null values render", function()
  setup({ default_tab = "build" })
  local json = '{"data":{"next":null,"build":{"columns":{"ready":null},"unreadable":null},"plan":{"plans":null}},"warnings":null}'
  daiku.open(make("null", { ["view.json"] = json }))
  view.set_tab("build")
  wait_text("Ready (0)")
  view.set_tab("plan")
  wait_text("Plans (0)")
end)

test("live refresh drops collapsed artifacts", function()
  daiku.open(ws)
  wait_text("▸ ◌ ws")
  press(4, "l")
  wait_text("a.md")
  press(4, "h")
  assert(state.artifacts.ws)
  view.refresh(true, true)
  wait_for("dropped artifacts", function()
    return state.artifacts.ws == nil
  end)
end)

test(":q stops the watcher", function()
  setup({ watch = true })
  daiku.open(ws)
  assert(state.watcher)
  vim.cmd("q")
  assert(state.watcher == nil and not view.is_open())
end)

test("closing the last window leaves a clean one", function()
  daiku.open(ws)
  vim.cmd("only")
  daiku.close()
  assert(not view.is_open())
  assert(vim.api.nvim_get_current_buf() ~= state.buf)
  assert(vim.wo.number == true and vim.wo.winfixwidth == false)
end)

local function size()
  return { vim.api.nvim_win_get_width(state.win), vim.api.nvim_win_get_height(state.win) }
end

local function keys(s)
  vim.api.nvim_feedkeys(vim.keycode(s), "x", false)
end

local resize = require("daiku.resize")

-- Capture the hint, which would otherwise flood the test output
local hint = ""
vim.api.nvim_echo = function(chunks)
  hint = chunks[1][1]
end

test("resize mode moves the boundary in each position", function()
  -- { position, grow, shrink, ignored, index into size(), step }
  local cases = {
    { "top", { "<Down>", "j" }, { "<Up>", "k" }, "<Left>", 2, 1 },
    { "left", { "<Right>", "l" }, { "<Left>", "h" }, "<Up>", 1, 2 },
    { "right", { "<Left>", "h" }, { "<Right>", "l" }, "<Up>", 1, 2 },
  }
  for _, c in ipairs(cases) do
    local pos, grow, shrink, ignored, i, step = unpack(c)
    state.size = {}
    setup({ position = pos, width = 30, height = 8 })
    daiku.open(ws)
    local start = size()[i]
    assert(start == (i == 1 and 30 or 8), pos)
    keys("w")
    assert(resize.is_active(), pos)
    assert(hint:find(pos == "top" and "Up/Down" or "Left/Right", 1, true), hint)
    for n = 1, 2 do
      keys(grow[n])
      assert(size()[i] == start + step, pos .. " " .. grow[n])
      keys(shrink[n])
      assert(size()[i] == start, pos .. " " .. shrink[n])
    end
    keys(ignored)
    assert(size()[i] == start, pos .. " ignored key")
    keys(grow[1])
    keys("<Esc>")
    assert(not resize.is_active() and hint == "", pos)
    -- The size survives closing and reopening
    daiku.close()
    daiku.open(ws)
    assert(size()[i] == start + step, pos .. " remembered size")
    daiku.close()
  end
  state.size = {}
end)

test("resize mode stays within limits", function()
  setup({ position = "top", height = 8 })
  daiku.open(ws)
  keys("w" .. ("j"):rep(100))
  assert(size()[2] == vim.o.lines - vim.o.cmdheight - 5, size()[2])
  keys(("k"):rep(100))
  assert(size()[2] == 3, size()[2])
  state.size = {}
end)

test("resize mode gives keys back", function()
  daiku.open(ws)
  wait_text("▸ ◌ ws")
  local own_esc = 0
  vim.keymap.set("n", "<Esc>", function()
    own_esc = own_esc + 1
  end, { buffer = state.buf })
  keys("w<CR>")
  assert(not resize.is_active())
  press(4, "l")
  wait_text("a.md")
  press(4, "<CR>")
  assert(not text():find("a.md", 1, true))
  keys("w<Esc>")
  assert(own_esc == 0)
  keys("<Esc>")
  assert(own_esc == 1)
  assert(vim.fn.maparg("<Left>", "n") == "")
  vim.keymap.del("n", "<Esc>", { buffer = state.buf })
end)

test("resize mode ends when the panel is left, closed or alone", function()
  daiku.open(ws)
  keys("w")
  vim.cmd("wincmd p")
  assert(not resize.is_active())
  vim.api.nvim_set_current_win(state.win)
  keys("w")
  daiku.close()
  assert(not resize.is_active())
  daiku.open(ws)
  vim.cmd("only")
  keys("w")
  assert(not resize.is_active())
end)

vim.fn.delete(tmp, "rf")
