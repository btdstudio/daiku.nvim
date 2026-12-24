local cli = require("daiku.cli")
local config = require("daiku.config")
local resize = require("daiku.resize")

local M = {}

local ns = vim.api.nvim_create_namespace("daiku_nvim")

local GROUP_LABELS = {
  inBuild = "In build",
  ready = "Ready",
  draft = "Draft",
  done = "Done",
  closed = "Closed",
}

local state = {
  win = nil,
  buf = nil,
  target_win = nil,
  workspace = nil,
  epoch = 0, -- bumped on workspace change, so late responses can be dropped
  tab = nil,
  data = nil,
  warnings = {},
  err = nil,
  loading = false,
  expanded = {},
  artifacts = {}, -- [change_name] = { data = table|nil, loading = bool, err = string|nil }
  line_meta = {}, -- [1-indexed lnum] = { kind, path, key, ... }
  tab_hits = {}, -- { build = { start_col, end_col }, plan = { start_col, end_col } }
  size = {}, -- { width, height } set in resize mode, kept until Neovim quits
  watcher = nil,
  watch_note = nil,
  last_lines = nil,
  last_hl_sig = nil,
}

---Define default semantic highlight groups (respecting user overrides).
function M.setup_highlights()
  local links = {
    DaikuInBuild = "DiagnosticWarn",
    DaikuReady = "DiagnosticInfo",
    DaikuDraft = "Comment",
    DaikuDone = "DiagnosticOk",
    DaikuNext = "DiagnosticHint",
    DaikuHeader = "Title",
    DaikuTabActive = "TabLineSel",
    DaikuTabInactive = "TabLine",
    DaikuDim = "Comment",
    DaikuError = "DiagnosticError",
    DaikuFile = "Normal",
    DaikuPhaseCurrent = "Identifier",
  }
  for group, target in pairs(links) do
    vim.api.nvim_set_hl(0, group, { link = target, default = true })
  end
end

---@param kind string|nil
---@return string
local function hl_for_kind(kind)
  if kind == "inBuild" then
    return "DaikuInBuild"
  elseif kind == "ready" then
    return "DaikuReady"
  elseif kind == "done" then
    return "DaikuDone"
  end
  return "DaikuDraft"
end

---@param icon_name string|nil
---@return string
local function icon_for(icon_name)
  local icons = config.get().icons
  return icons[icon_name or "dashed"] or icons.dashed
end

---@param n integer
---@return string
local function format_adr_num(n)
  local s = tostring(n or 0)
  if #s < 4 then
    return string.rep("0", 4 - #s) .. s
  end
  return s
end

---@param lines string[]
---@param highlights table[]
---@param text string
---@param hls? table[] -- list of { col_start, col_end, hl_group } (0-indexed byte cols)
local function push_line(lines, highlights, text, hls)
  local idx = #lines -- 0-indexed line number
  -- nvim_buf_set_lines rejects newlines. Replace byte for byte to keep columns.
  table.insert(lines, (text:gsub("[\r\n]", " ")))
  if hls then
    for _, h in ipairs(hls) do
      if h[2] > h[1] then
        table.insert(highlights, { idx, h[1], h[2], h[3] })
      end
    end
  end
end

---@class LineBuilder
---@field text string
---@field hls table[]
local function new_builder()
  return { text = "", hls = {} }
end

---@param b table
---@param s string
---@param hl? string
local function append(b, s, hl)
  if not s or s == "" then
    return
  end
  local start_col = #b.text
  b.text = b.text .. s
  if hl then
    table.insert(b.hls, { start_col, #b.text, hl })
  end
end

---@return boolean
function M.is_open()
  return state.win ~= nil and vim.api.nvim_win_is_valid(state.win)
end

---@return boolean
local function is_wide_layout()
  return config.get().position == "top"
end

---Find a sensible editor window to open markdown buffers into.
---@return integer
local function pick_target_win()
  if state.target_win and vim.api.nvim_win_is_valid(state.target_win) and state.target_win ~= state.win then
    local buf = vim.api.nvim_win_get_buf(state.target_win)
    local bt = vim.bo[buf].buftype
    if bt == "" then
      return state.target_win
    end
  end

  for _, w in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
    if w ~= state.win then
      local buf = vim.api.nvim_win_get_buf(w)
      if vim.bo[buf].buftype == "" then
        state.target_win = w
        return w
      end
    end
  end

  -- Fallback: open a new split away from the sidebar
  local pos = config.get().position
  if pos == "top" then
    vim.cmd("botright split")
  elseif pos == "left" then
    vim.cmd("botright vsplit")
  else
    vim.cmd("topleft vsplit")
  end
  local new_win = vim.api.nvim_get_current_win()
  state.target_win = new_win
  return new_win
end

---@param rel_path string
local function open_file(rel_path)
  if not state.workspace or not rel_path or rel_path == "" then
    return
  end
  local abs = state.workspace .. "/" .. rel_path
  if rel_path:sub(1, 1) == "/" then
    abs = rel_path
  end
  if vim.fn.filereadable(abs) ~= 1 then
    vim.notify("daiku.nvim: file not found: " .. abs, vim.log.levels.WARN)
    return
  end
  local target = pick_target_win()
  vim.api.nvim_set_current_win(target)
  vim.cmd("edit " .. vim.fn.fnameescape(abs))
end

---@param lines string[]
---@param highlights table[]
local function render_tab_bar(lines, highlights)
  local b = new_builder()
  append(b, " ")
  local b_start = #b.text
  if state.tab == "build" then
    append(b, "[Build]", "DaikuTabActive")
  else
    append(b, " Build ", "DaikuTabInactive")
  end
  local b_end = #b.text

  append(b, "  ")

  local p_start = #b.text
  if state.tab == "plan" then
    append(b, "[Plan]", "DaikuTabActive")
  else
    append(b, " Plan ", "DaikuTabInactive")
  end
  local p_end = #b.text

  state.tab_hits = {
    build = { b_start, b_end },
    plan = { p_start, p_end },
  }

  -- Show short workspace name on top layout or when room allows
  if state.workspace then
    local name = vim.fn.fnamemodify(state.workspace, ":t")
    if is_wide_layout() and name ~= "" then
      append(b, "   " .. name, "DaikuDim")
    end
  end

  if state.loading then
    append(b, "  …", "DaikuDim")
  end

  push_line(lines, highlights, b.text, b.hls)
  state.line_meta[#lines] = { kind = "tabbar" }
end

local render_change_children

---@param lines string[]
---@param highlights table[]
local function render_build_tab(lines, highlights)
  local build = state.data and state.data.build
  if not build then
    push_line(lines, highlights, "  (no build data)", { { 2, 17, "DaikuDim" } })
    return
  end

  local icons = config.get().icons
  local next_ticket = state.data.next and state.data.next.ticket or nil
  local col_kinds = build.columnKinds or {}
  local columns = build.columns or {}
  local list_order = build.listOrder or { "inBuild", "ready", "draft", "done" }
  local wide = is_wide_layout()

  for _, col_name in ipairs(list_order) do
    local rows = columns[col_name] or {}
    local ki = col_kinds[col_name] or {}
    local label = GROUP_LABELS[col_name] or col_name

    local hb = new_builder()
    append(hb, " ")
    append(hb, icon_for(ki.icon), hl_for_kind(ki.kind))
    append(hb, " " .. label .. " (" .. tostring(#rows) .. ")", "DaikuHeader")
    push_line(lines, highlights, hb.text, hb.hls)

    for _, row in ipairs(rows) do
      local has_build = (row.phase and row.phase ~= "") or col_name == "closed"
      local bkey = has_build and row.id and row.id ~= "" and ("build:" .. row.id) or nil
      local is_open = bkey ~= nil and state.expanded[bkey] == true

      local rb = new_builder()
      append(rb, "  ")
      if bkey then
        append(rb, (is_open and icons.expanded or icons.collapsed) .. " ", "DaikuDim")
      else
        append(rb, "  ")
      end
      append(rb, icon_for(row.icon), hl_for_kind(row.kind))
      append(rb, " ")
      if next_ticket and row.ticket == next_ticket then
        append(rb, icons.next .. " ", "DaikuNext")
      end
      if row.id and row.id ~= "" then
        append(rb, row.id, "DaikuDim")
        append(rb, " ")
      end
      append(rb, row.title or row.ticket or "(untitled)")

      local extras = {}
      if col_name == "inBuild" and row.phase and row.phase ~= "" then
        table.insert(extras, { row.phase, "DaikuInBuild" })
      end
      if row.holdsLock then
        table.insert(extras, { "lock", "DaikuInBuild" })
      end
      if wide or col_name == "inBuild" then
        if row.drifted then
          table.insert(extras, { "drifted", "DaikuDim" })
        end
        if row.published then
          table.insert(extras, { "published", "DaikuDim" })
        end
        if row.frozen then
          table.insert(extras, { "frozen", "DaikuDim" })
        end
      end
      if wide and row.repo and row.repo ~= "" then
        table.insert(extras, { row.repo, "DaikuDim" })
      end

      if #extras > 0 then
        append(rb, "  ")
        for i, ex in ipairs(extras) do
          if i > 1 then
            append(rb, " ")
          end
          append(rb, ex[1], ex[2])
        end
      end

      push_line(lines, highlights, rb.text, rb.hls)
      if bkey then
        state.line_meta[#lines] = {
          kind = "change",
          key = bkey,
          name = row.id,
          ticket = row.ticket,
        }
        if is_open then
          render_change_children(lines, highlights, row.id, row.ticket)
        end
      else
        state.line_meta[#lines] = {
          kind = "file",
          path = row.ticket,
          item_kind = "ticket",
        }
      end
    end
  end

  local unreadable = build.unreadable or {}
  if #unreadable > 0 then
    push_line(lines, highlights, "")
    push_line(lines, highlights, " Unreadable tickets", { { 1, 19, "DaikuError" } })
    for _, p in ipairs(unreadable) do
      local txt = ("  %s: %s"):format(tostring(p.id or "?"), tostring(p.message or ""))
      push_line(lines, highlights, txt, { { 2, #txt, "DaikuError" } })
    end
  end
end

---@param lines string[]
---@param highlights table[]
---@param change_name string
---@param ticket_path? string
render_change_children = function(lines, highlights, change_name, ticket_path)
  local icons = config.get().icons
  if ticket_path and ticket_path ~= "" then
    local fb = new_builder()
    append(fb, "    ")
    append(fb, icons.file .. " ", "DaikuDim")
    append(fb, vim.fn.fnamemodify(ticket_path, ":t"), "DaikuFile")
    append(fb, "  ticket", "DaikuDim")
    if is_wide_layout() then
      append(fb, "  " .. ticket_path, "DaikuDim")
    end
    push_line(lines, highlights, fb.text, fb.hls)
    state.line_meta[#lines] = {
      kind = "file",
      path = ticket_path,
      item_kind = "ticket",
    }
  end

  local entry = state.artifacts[change_name]
  if not entry or entry.loading then
    local txt = "      Loading artifacts…"
    push_line(lines, highlights, txt, { { 6, #txt, "DaikuDim" } })
    return
  end
  if entry.err then
    local txt = "      Error: " .. entry.err
    push_line(lines, highlights, txt, { { 6, #txt, "DaikuError" } })
    return
  end
  local strip = entry.data and entry.data.strip or {}
  local has_any = false
  for _, step in ipairs(strip) do
    local files = step.files or {}
    local phase_key = "phase:" .. change_name .. ":" .. (step.phase or "")
    -- Auto-show files when a phase is expanded (default expanded if it has files)
    local is_phase_open = state.expanded[phase_key]
    if is_phase_open == nil then
      is_phase_open = #files > 0
    end

    local pb = new_builder()
    append(pb, "    ")
    if #files > 0 then
      append(pb, (is_phase_open and icons.expanded or icons.collapsed) .. " ", "DaikuDim")
    else
      append(pb, "  ")
    end
    append(pb, icon_for(step.icon), hl_for_kind(step.kind))
    append(pb, " ")
    append(pb, step.phase or "", step.current and "DaikuPhaseCurrent" or nil)
    if step.gate and step.gate ~= "" then
      append(pb, "  ")
      append(pb, step.gate, step.skipped and "DaikuDim" or hl_for_kind(step.kind))
    end
    push_line(lines, highlights, pb.text, pb.hls)
    if #files > 0 then
      state.line_meta[#lines] = {
        kind = "phase",
        key = phase_key,
        plan = change_name,
        default_open = true,
      }
    end

    if is_phase_open then
      for _, fpath in ipairs(files) do
        has_any = true
        local fb = new_builder()
        append(fb, "        ")
        append(fb, icons.file .. " ", "DaikuDim")
        append(fb, vim.fn.fnamemodify(fpath, ":t"), "DaikuFile")
        if is_wide_layout() then
          append(fb, "  " .. fpath, "DaikuDim")
        end
        push_line(lines, highlights, fb.text, fb.hls)
        state.line_meta[#lines] = {
          kind = "file",
          path = fpath,
          item_kind = "artifact",
        }
      end
    end
  end

  local other = entry.data and entry.data.other or {}
  if #other > 0 then
    local ob = new_builder()
    append(ob, "      other", "DaikuDim")
    push_line(lines, highlights, ob.text, ob.hls)
    for _, fpath in ipairs(other) do
      has_any = true
      local fb = new_builder()
      append(fb, "        ")
      append(fb, icons.file .. " ", "DaikuDim")
      append(fb, vim.fn.fnamemodify(fpath, ":t"), "DaikuFile")
      push_line(lines, highlights, fb.text, fb.hls)
      state.line_meta[#lines] = {
        kind = "file",
        path = fpath,
        item_kind = "artifact",
      }
    end
  end

  if not has_any and #strip == 0 then
    local txt = "      (no artifacts yet)"
    push_line(lines, highlights, txt, { { 6, #txt, "DaikuDim" } })
  end
end

---@param lines string[]
---@param highlights table[]
local function render_plan_tab(lines, highlights)
  local plan = state.data and state.data.plan
  if not plan then
    push_line(lines, highlights, "  (no plan data)", { { 2, 16, "DaikuDim" } })
    return
  end

  local icons = config.get().icons
  local next_plan = state.data.next and state.data.next.plan or nil
  local plans = plan.plans or {}
  local ideas = plan.ideas or {}
  local adrs = plan.adrs or {}

  -- Plans
  push_line(lines, highlights, (" Plans (%d)"):format(#plans), { { 1, #("Plans (" .. #plans .. ")") + 1, "DaikuHeader" } })
  for _, p in ipairs(plans) do
    local pkey = "plan:" .. p.name
    local is_open = state.expanded[pkey] == true
    local pb = new_builder()
    append(pb, "  ")
    append(pb, (is_open and icons.expanded or icons.collapsed) .. " ", "DaikuDim")
    append(pb, icon_for(p.icon), hl_for_kind(p.gateKind))
    append(pb, " ")
    if next_plan and p.name == next_plan then
      append(pb, icons.next .. " ", "DaikuNext")
    end
    append(pb, p.name or "")
    if p.phase and p.phase ~= "" then
      append(pb, "  " .. p.phase, "DaikuDim")
    end
    if p.gate and p.gate ~= "" then
      append(pb, "  " .. p.gate, hl_for_kind(p.gateKind))
    end
    push_line(lines, highlights, pb.text, pb.hls)
    state.line_meta[#lines] = {
      kind = "change",
      key = pkey,
      name = p.name,
    }
    if is_open then
      render_change_children(lines, highlights, p.name)
    end
  end

  -- Ideas
  push_line(lines, highlights, "")
  push_line(lines, highlights, (" Ideas (%d)"):format(#ideas), { { 1, #("Ideas (" .. #ideas .. ")") + 1, "DaikuHeader" } })
  for _, idea in ipairs(ideas) do
    local ib = new_builder()
    append(ib, "  ")
    append(ib, tostring(idea.id or ""), "DaikuDim")
    append(ib, " ")
    append(ib, idea.title or "(untitled)")
    if idea.status and idea.status ~= "" then
      append(ib, "  " .. idea.status, "DaikuDim")
    end
    push_line(lines, highlights, ib.text, ib.hls)
    state.line_meta[#lines] = {
      kind = "file",
      path = idea.path,
      item_kind = "idea",
    }
  end

  -- ADRs
  push_line(lines, highlights, "")
  push_line(lines, highlights, (" ADRs (%d)"):format(#adrs), { { 1, #("ADRs (" .. #adrs .. ")") + 1, "DaikuHeader" } })
  for _, adr in ipairs(adrs) do
    local ab = new_builder()
    append(ab, "  ")
    append(ab, format_adr_num(adr.number), "DaikuDim")
    append(ab, " ")
    append(ab, adr.title or "(untitled)")
    if adr.status and adr.status ~= "" then
      append(ab, "  " .. adr.status, "DaikuDim")
    end
    push_line(lines, highlights, ab.text, ab.hls)
    state.line_meta[#lines] = {
      kind = "file",
      path = adr.path,
      item_kind = "adr",
    }
  end
end

---Render the current state into the sidebar buffer.
function M.render()
  if not state.buf or not vim.api.nvim_buf_is_valid(state.buf) then
    return
  end

  local lines = {}
  local highlights = {}
  state.line_meta = {}

  render_tab_bar(lines, highlights)
  push_line(lines, highlights, "")

  if state.err then
    push_line(lines, highlights, " Cannot read workspace:", { { 1, 23, "DaikuError" } })
    for _, err_line in ipairs(vim.split(state.err, "\n", { plain = true })) do
      push_line(lines, highlights, "   " .. err_line, { { 3, 3 + #err_line, "DaikuError" } })
    end
  elseif not state.data then
    push_line(lines, highlights, "  Loading…", { { 2, 12, "DaikuDim" } })
  elseif state.tab == "plan" then
    render_plan_tab(lines, highlights)
  else
    render_build_tab(lines, highlights)
  end

  if #state.warnings > 0 then
    push_line(lines, highlights, "")
    push_line(lines, highlights, " Warnings", { { 1, 9, "DaikuError" } })
    for _, w in ipairs(state.warnings) do
      local txt = "  " .. tostring(w)
      push_line(lines, highlights, txt, { { 2, #txt, "DaikuDim" } })
    end
  end

  -- Nudge footer line
  local nudge = state.data and state.data.next and state.data.next.nudge
  if nudge then
    local text = is_wide_layout() and nudge.long or nudge.short
    if text and text ~= "" then
      push_line(lines, highlights, "")
      push_line(lines, highlights, " " .. text, { { 1, 1 + #text, "DaikuDim" } })
    end
  end

  if state.watch_note then
    push_line(lines, highlights, " " .. state.watch_note, { { 1, 1 + #state.watch_note, "DaikuDim" } })
  end

  local sig_parts = {}
  for _, h in ipairs(highlights) do
    table.insert(sig_parts, ("%d:%d:%d:%s"):format(h[1], h[2], h[3], h[4]))
  end
  local hl_sig = table.concat(sig_parts, "|")

  local lines_same = state.last_lines ~= nil and #state.last_lines == #lines
  if lines_same then
    for i = 1, #lines do
      if state.last_lines[i] ~= lines[i] then
        lines_same = false
        break
      end
    end
  end
  if lines_same and state.last_hl_sig == hl_sig then
    return
  end

  local cursor = nil
  if state.win and vim.api.nvim_win_is_valid(state.win) then
    cursor = vim.api.nvim_win_get_cursor(state.win)
  end

  vim.bo[state.buf].modifiable = true
  vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
  vim.bo[state.buf].modifiable = false

  vim.api.nvim_buf_clear_namespace(state.buf, ns, 0, -1)
  for _, h in ipairs(highlights) do
    vim.api.nvim_buf_set_extmark(state.buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4], strict = false })
  end

  state.last_lines = lines
  state.last_hl_sig = hl_sig

  if cursor and state.win and vim.api.nvim_win_is_valid(state.win) and #lines > 0 then
    local row = math.min(cursor[1], #lines)
    local col = math.min(cursor[2], math.max(0, #lines[row] - 1))
    pcall(vim.api.nvim_win_set_cursor, state.win, { row, col })
  end
end

---@param plan_name string
---@param silent? boolean keep existing cached data visible while refreshing
local function fetch_plan_artifacts(plan_name, silent)
  if not state.workspace then
    return
  end
  local prev = state.artifacts[plan_name]
  if silent and prev and prev.data then
    -- Keep showing cached artifacts while re-fetching in the background
    prev.loading = false
  else
    state.artifacts[plan_name] = { loading = true }
    M.render()
  end
  local epoch = state.epoch
  cli.artifacts(state.workspace, plan_name, function(data, _, err)
    if epoch ~= state.epoch then
      return
    end
    if err then
      if not (silent and prev and prev.data) then
        state.artifacts[plan_name] = { err = err }
      end
    else
      state.artifacts[plan_name] = { data = data }
    end
    M.render()
  end)
end

---@param meta table
---@param force_state? boolean
local function toggle_node(meta, force_state)
  if meta.kind == "change" then
    local new_val = force_state
    if new_val == nil then
      new_val = not (state.expanded[meta.key] == true)
    end
    state.expanded[meta.key] = new_val
    if new_val and (not state.artifacts[meta.name] or state.artifacts[meta.name].err) then
      fetch_plan_artifacts(meta.name)
    else
      M.render()
    end
  elseif meta.kind == "phase" then
    local cur = state.expanded[meta.key]
    if cur == nil then
      cur = meta.default_open == true
    end
    local new_val = force_state
    if new_val == nil then
      new_val = not cur
    end
    state.expanded[meta.key] = new_val
    M.render()
  end
end

---@param lnum? integer
---@param col? integer
local function activate_at(lnum, col)
  if not state.win or not vim.api.nvim_win_is_valid(state.win) then
    return
  end
  local cursor = vim.api.nvim_win_get_cursor(state.win)
  lnum = lnum or cursor[1]
  col = col or cursor[2]

  if lnum == 1 then
    local bh = state.tab_hits.build
    local ph = state.tab_hits.plan
    if bh and col >= bh[1] and col < bh[2] then
      M.set_tab("build")
      return
    elseif ph and col >= ph[1] and col < ph[2] then
      M.set_tab("plan")
      return
    end
    M.toggle_tab()
    return
  end

  local meta = state.line_meta[lnum]
  if not meta then
    return
  end
  if meta.kind == "file" then
    open_file(meta.path)
  elseif meta.kind == "change" or meta.kind == "phase" then
    toggle_node(meta)
  end
end

local function on_mouse_click()
  local pos = vim.fn.getmousepos()
  if pos.winid ~= state.win then
    -- Let Neovim handle clicks outside the sidebar normally
    local key = vim.api.nvim_replace_termcodes("<LeftMouse>", true, false, true)
    vim.api.nvim_feedkeys(key, "n", false)
    return
  end
  vim.api.nvim_set_current_win(state.win)
  local max_line = vim.api.nvim_buf_line_count(state.buf)
  local lnum = math.max(1, math.min(pos.line, max_line))
  local col = math.max(0, pos.column - 1)
  pcall(vim.api.nvim_win_set_cursor, state.win, { lnum, col })
  activate_at(lnum, col)
end

local function attach_keymaps(buf)
  local km = config.get().keymaps
  local function map(lhs, rhs, desc)
    if lhs and lhs ~= "" then
      vim.keymap.set("n", lhs, rhs, { buffer = buf, nowait = true, silent = true, desc = desc })
    end
  end

  map(km.open, function()
    activate_at()
  end, "Daiku: open file or toggle expand")
  map(km.expand, function()
    local lnum = vim.api.nvim_win_get_cursor(state.win)[1]
    local meta = state.line_meta[lnum]
    if meta and (meta.kind == "change" or meta.kind == "phase") then
      toggle_node(meta, true)
    end
  end, "Daiku: expand node")
  map(km.collapse, function()
    local lnum = vim.api.nvim_win_get_cursor(state.win)[1]
    local meta = state.line_meta[lnum]
    if meta and (meta.kind == "change" or meta.kind == "phase") then
      toggle_node(meta, false)
    end
  end, "Daiku: collapse node")
  map(km.toggle_tab, function()
    M.toggle_tab()
  end, "Daiku: toggle Build/Plan tab")
  map(km.tab_build, function()
    M.set_tab("build")
  end, "Daiku: Build tab")
  map(km.tab_plan, function()
    M.set_tab("plan")
  end, "Daiku: Plan tab")
  map(km.refresh, function()
    M.refresh(true)
  end, "Daiku: refresh")
  map(km.resize, function()
    local pos = config.get().position
    resize.start(state.win, pos, function(size)
      state.size[pos == "top" and "height" or "width"] = size
    end)
  end, "Daiku: resize sidebar")
  map(km.close, function()
    M.close()
  end, "Daiku: close sidebar")

  vim.keymap.set("n", "<LeftMouse>", on_mouse_click, { buffer = buf, nowait = true, silent = true, desc = "Daiku: click" })
end

local function ensure_buf()
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    return state.buf
  end
  local buf = vim.api.nvim_create_buf(false, true)
  state.buf = buf
  vim.api.nvim_buf_set_name(buf, "daiku://panel")
  vim.bo[buf].buftype = "nofile"
  vim.bo[buf].bufhidden = "hide"
  vim.bo[buf].swapfile = false
  vim.bo[buf].buflisted = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = "daiku"
  attach_keymaps(buf)
  return buf
end

-- Set only the local value: vim.wo[win] also sets the global one, which then
-- leaks into files opened from this window.
local function set_local(win, name, value)
  vim.api.nvim_set_option_value(name, value, { scope = "local", win = win })
end

local function configure_win(win)
  local cfg = config.get()
  set_local(win, "number", false)
  set_local(win, "relativenumber", false)
  set_local(win, "signcolumn", "no")
  set_local(win, "foldcolumn", "0")
  set_local(win, "wrap", false)
  set_local(win, "cursorline", true)
  set_local(win, "spell", false)
  set_local(win, "list", false)
  if cfg.position == "top" then
    set_local(win, "winfixheight", true)
    set_local(win, "winfixwidth", false)
    vim.api.nvim_win_set_height(win, state.size.height or cfg.height)
  else
    set_local(win, "winfixwidth", true)
    set_local(win, "winfixheight", false)
    vim.api.nvim_win_set_width(win, state.size.width or cfg.width)
  end
end

function M.stop_watch()
  if state.watcher then
    state.watcher.stop()
    state.watcher = nil
  end
end

local function start_watch()
  M.stop_watch()
  if not config.get().watch or not state.workspace then
    return
  end
  state.watch_note = nil
  state.watcher = cli.watch(state.workspace, function(evt)
    -- Use silent background refresh so watch updates never flash Loading/…
    if evt.reloadAll or (type(evt.changed) == "table" and #evt.changed > 0) then
      M.refresh(true, true)
    end
  end, function(msg)
    state.watch_note = "live off: " .. (msg:match("[^\r\n]+") or "unknown error")
    M.render()
  end)
end

---@param clear_artifacts? boolean
---@param silent? boolean avoid flashing loading indicator or clearing cached rows
function M.refresh(clear_artifacts, silent)
  if not state.workspace then
    return
  end
  if not silent then
    state.loading = true
    M.render()
  end
  local epoch = state.epoch
  cli.view(state.workspace, function(data, warnings, err)
    if epoch ~= state.epoch then
      return
    end
    state.loading = false
    state.err = err
    state.warnings = warnings or {}
    if not err then
      state.data = data
    end
    if clear_artifacts then
      local expanded = {}
      for k, v in pairs(state.expanded) do
        local name = v == true and (k:match("^plan:(.*)$") or k:match("^build:(.*)$"))
        if name then
          expanded[name] = true
        end
      end
      -- Silent refreshes keep expanded rows on screen, but collapsed ones must
      -- be dropped so they load again when reopened.
      for name in pairs(state.artifacts) do
        if not silent or not expanded[name] then
          state.artifacts[name] = nil
        end
      end
      for name in pairs(expanded) do
        fetch_plan_artifacts(name, silent)
      end
    end
    M.render()
  end)
end

---@param tab "build"|"plan"
function M.set_tab(tab)
  if tab ~= "build" and tab ~= "plan" then
    return
  end
  state.tab = tab
  M.render()
end

function M.toggle_tab()
  M.set_tab(state.tab == "build" and "plan" or "build")
end

---@param workspace string
function M.open(workspace)
  if not state.tab then
    state.tab = config.get().default_tab
  end

  local workspace_changed = state.workspace ~= workspace
  state.workspace = workspace

  if not M.is_open() then
    state.target_win = vim.api.nvim_get_current_win()
    local pos = config.get().position
    if pos == "top" then
      vim.cmd("topleft split")
    elseif pos == "right" then
      vim.cmd("botright vsplit")
    else
      vim.cmd("topleft vsplit")
    end
    local win = vim.api.nvim_get_current_win()
    state.win = win
    local buf = ensure_buf()
    vim.api.nvim_win_set_buf(win, buf)
    configure_win(win)
    -- Also covers :q and :tabclose, which bypass M.close()
    vim.api.nvim_create_autocmd("WinClosed", {
      pattern = tostring(win),
      once = true,
      callback = function()
        if state.win == win then
          M.stop_watch()
          state.win = nil
        end
      end,
    })
  else
    vim.api.nvim_set_current_win(state.win)
  end

  if workspace_changed then
    state.epoch = state.epoch + 1
    state.data = nil
    state.err = nil
    state.warnings = {}
    state.expanded = {}
    state.artifacts = {}
    state.last_lines = nil
    state.last_hl_sig = nil
    start_watch()
  elseif not state.watcher then
    start_watch()
  end

  -- Nothing was watched while closed, so cached artifacts may be stale
  M.refresh(true)
end

function M.close()
  resize.stop()
  M.stop_watch()
  local win = state.win
  state.win = nil
  if not win or not vim.api.nvim_win_is_valid(win) then
    return
  end
  if not pcall(vim.api.nvim_win_close, win, true) then
    -- The last window can't be closed, so give it an empty buffer instead
    vim.api.nvim_win_call(win, function()
      vim.cmd("enew")
    end)
    set_local(win, "winfixwidth", false)
    set_local(win, "winfixheight", false)
  end
end

---@param workspace? string
function M.toggle(workspace)
  if M.is_open() then
    M.close()
  elseif workspace then
    M.open(workspace)
  end
end

-- Expose internal state snapshot for testing
function M._debug_state()
  return state
end

return M
