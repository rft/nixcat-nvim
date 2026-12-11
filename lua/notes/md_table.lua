-- Org-mode style table editing for markdown buffers.
--
-- Mirrors the Doom Emacs / evil-org table workflow on GFM pipe tables:
--   <Tab> / <S-Tab>     realign, then jump to the next / previous cell
--                       (<Tab> in the last cell appends a new row)
--   <CR>  (insert)      realign, then go to the same column in the next row
--                       (at end of line it is a plain newline, like org-return)
--   <C-l>/<C-h> (ins)   next / previous cell (after LuaSnip jumps)
--   <C-j>/<C-k> (ins)   next / previous row
--   <M-h>/<M-l>         move column left / right
--   <M-j>/<M-k>         move row down / up
--   <M-H>/<M-L>         delete column / insert column
--   <M-K>/<M-J>         delete row / insert row above
--   <leader>mb…         table commands (Doom's SPC m b)
--
-- Typing `|-` on its own line and pressing <Tab> expands it into a separator.
-- Every key falls through to its normal mapping when the cursor is not in a table.
-- Insert-mode <Tab> is owned by the Copilot/Sidekick chain in
-- lua/plugins/tools/copilot.lua, which asks `tab_fallback()` for its fallback.

local M = {}

local api = vim.api

-- ---------------------------------------------------------------------------
-- Parsing
-- ---------------------------------------------------------------------------

---@class notes.MdTableRow
---@field sep boolean  separator (delimiter) row
---@field cells string[]

---@class notes.MdTable
---@field buf integer
---@field first integer  1-based first line
---@field last integer   1-based last line
---@field indent string
---@field rows notes.MdTableRow[]
---@field ncols integer
---@field align string[]  'l' | 'r' | 'c' | 'n' (none) per column

local function is_table_line(line)
  return line ~= nil and line:match '^%s*|' ~= nil
end

--- Byte positions of unescaped `|` characters.
---@return integer[]
local function pipe_positions(line)
  local pos, i = {}, 1
  while i <= #line do
    local ch = line:sub(i, i)
    if ch == '\\' then
      i = i + 2
    else
      if ch == '|' then
        pos[#pos + 1] = i
      end
      i = i + 1
    end
  end
  return pos
end

---@return string[]
local function split_cells(body)
  local cells, buf, i = {}, {}, 1
  while i <= #body do
    local ch = body:sub(i, i)
    if ch == '\\' and i < #body then
      buf[#buf + 1] = body:sub(i, i + 1)
      i = i + 2
    elseif ch == '|' then
      cells[#cells + 1] = vim.trim(table.concat(buf))
      buf = {}
      i = i + 1
    else
      buf[#buf + 1] = ch
      i = i + 1
    end
  end
  local tail = vim.trim(table.concat(buf))
  if tail ~= '' then
    cells[#cells + 1] = tail -- row typed without a closing pipe
  end
  return cells
end

---@return notes.MdTableRow
local function parse_row(line)
  local body = line:match '^%s*|(.*)$' or ''
  -- `|-`, `|---|:--:|` and org-style `|---+---|` all count as separators
  local sep = line:match '^%s*|%s*:?%-' ~= nil and body:match '^[%s%-:+|]*$' ~= nil
  if sep then
    body = body:gsub('%+', '|')
  end
  return { sep = sep, cells = split_cells(body) }
end

local function in_code_block(buf, lnum)
  local ok, parser = pcall(vim.treesitter.get_parser, buf, 'markdown', { error = false })
  if not ok or not parser then
    return false
  end
  local tree = parser:parse()[1]
  if not tree then
    return false
  end
  local line = api.nvim_buf_get_lines(buf, lnum - 1, lnum, false)[1] or ''
  local col = #(line:match '^%s*')
  local node = tree:root():named_descendant_for_range(lnum - 1, col, lnum - 1, col)
  while node do
    local ty = node:type()
    if ty == 'fenced_code_block' or ty == 'indented_code_block' then
      return true
    end
    node = node:parent()
  end
  return false
end

---@return notes.MdTable?
local function read_table(buf, lnum)
  local function getline(n)
    return api.nvim_buf_get_lines(buf, n - 1, n, false)[1]
  end
  if not is_table_line(getline(lnum)) or in_code_block(buf, lnum) then
    return nil
  end
  local first, last = lnum, lnum
  local count = api.nvim_buf_line_count(buf)
  while first > 1 and is_table_line(getline(first - 1)) do
    first = first - 1
  end
  while last < count and is_table_line(getline(last + 1)) do
    last = last + 1
  end

  local lines = api.nvim_buf_get_lines(buf, first - 1, last, false)
  ---@type notes.MdTable
  local t = { buf = buf, first = first, last = last, indent = lines[1]:match '^%s*', rows = {}, ncols = 1, align = {} }
  local align_row
  for i, line in ipairs(lines) do
    local row = parse_row(line)
    t.rows[i] = row
    t.ncols = math.max(t.ncols, #row.cells)
    if row.sep and not align_row then
      align_row = row
    end
  end
  for j = 1, t.ncols do
    local c = align_row and align_row.cells[j] or ''
    t.align[j] = (c:match '^:.*:$' and 'c') or (c:match '^:' and 'l') or (c:match ':$' and 'r') or 'n'
  end
  for _, row in ipairs(t.rows) do
    if row.sep then
      row.cells = {}
    else
      for j = #row.cells + 1, t.ncols do
        row.cells[j] = ''
      end
    end
  end
  return t
end

-- ---------------------------------------------------------------------------
-- Rendering
-- ---------------------------------------------------------------------------

local width = vim.fn.strdisplaywidth

local function is_number(s)
  return s:match '^[-+]?[$€£]?%d[%d.,_]*%%?$' ~= nil or s:match '^[-+]?%.%d+$' ~= nil
end

--- Org right-aligns a column when at least half of its non-empty cells are numbers.
local function numeric_column(t, j)
  local nums, filled = 0, 0
  for i, row in ipairs(t.rows) do
    local header = i == 1 and t.rows[2] and t.rows[2].sep
    local s = row.cells[j]
    if not row.sep and not header and s ~= '' then
      filled = filled + 1
      if is_number(s) then
        nums = nums + 1
      end
    end
  end
  return filled > 0 and nums * 2 >= filled
end

---@param t notes.MdTable
---@return string[]
local function render(t)
  local widths, justify = {}, {}
  for j = 1, t.ncols do
    widths[j] = 1
    for _, row in ipairs(t.rows) do
      if not row.sep then
        widths[j] = math.max(widths[j], width(row.cells[j]))
      end
    end
    local a = t.align[j]
    justify[j] = a ~= 'n' and a or (numeric_column(t, j) and 'r' or 'l')
  end

  local out = {}
  for _, row in ipairs(t.rows) do
    local parts = {}
    if row.sep then
      for j = 1, t.ncols do
        local a = t.align[j]
        local left = (a == 'l' or a == 'c') and ':' or '-'
        local right = (a == 'r' or a == 'c') and ':' or '-'
        parts[j] = left .. string.rep('-', widths[j]) .. right
      end
      out[#out + 1] = t.indent .. '|' .. table.concat(parts, '|') .. '|'
    else
      for j = 1, t.ncols do
        local s = row.cells[j]
        local pad = widths[j] - width(s)
        if justify[j] == 'r' then
          s = string.rep(' ', pad) .. s
        elseif justify[j] == 'c' then
          local l = math.floor(pad / 2)
          s = string.rep(' ', l) .. s .. string.rep(' ', pad - l)
        else
          s = s .. string.rep(' ', pad)
        end
        parts[j] = s
      end
      out[#out + 1] = t.indent .. '| ' .. table.concat(parts, ' | ') .. ' |'
    end
  end
  return out
end

--- 0-based byte column where cell `c` starts its content.
local function cell_col(line, c)
  local pipes = pipe_positions(line)
  local p = pipes[math.min(c, #pipes)]
  if not p then
    return 0
  end
  local q = line:find('[^ ]', p + 1)
  if q and line:sub(q, q) ~= '|' then
    return q - 1
  end
  return math.min(p + 1, #line)
end

--- Rewrite the table in the buffer and optionally put the cursor in a cell.
---@param t notes.MdTable
---@param r integer?
---@param c integer?
local function write(t, r, c)
  local new = render(t)
  local old = api.nvim_buf_get_lines(t.buf, t.first - 1, t.last, false)
  if not vim.deep_equal(old, new) then
    api.nvim_buf_set_lines(t.buf, t.first - 1, t.last, false, new)
  end
  t.last = t.first + #new - 1
  if r then
    r = math.max(1, math.min(r, #new))
    api.nvim_win_set_cursor(0, { t.first + r - 1, cell_col(new[r], c or 1) })
  end
end

-- ---------------------------------------------------------------------------
-- Cursor context
-- ---------------------------------------------------------------------------

---@return notes.MdTable? t, integer r, integer c
local function context()
  local buf = api.nvim_get_current_buf()
  local lnum, col = unpack(api.nvim_win_get_cursor(0))
  local t = read_table(buf, lnum)
  if not t then
    return nil, 0, 0
  end
  local line = api.nvim_get_current_line()
  local before = 0
  for _, p in ipairs(pipe_positions(line)) do
    if p <= col then
      before = before + 1
    end
  end
  return t, lnum - t.first + 1, math.max(1, math.min(before, t.ncols))
end

local function next_data(t, r)
  for i = r + 1, #t.rows do
    if not t.rows[i].sep then
      return i
    end
  end
end

local function prev_data(t, r)
  for i = r - 1, 1, -1 do
    if not t.rows[i].sep then
      return i
    end
  end
end

local function empty_row(t)
  local cells = {}
  for j = 1, t.ncols do
    cells[j] = ''
  end
  return { sep = false, cells = cells }
end

local function append_row(t)
  t.rows[#t.rows + 1] = empty_row(t)
  return #t.rows
end

local function not_in_table()
  vim.notify('Not in a table', vim.log.levels.INFO, { title = 'Markdown table' })
end

-- ---------------------------------------------------------------------------
-- Actions. Each returns false when the cursor is not in a table.
-- ---------------------------------------------------------------------------

function M.in_table()
  return vim.bo.filetype == 'markdown' and context() ~= nil
end

function M.align()
  local t, r, c = context()
  if not t then
    return false
  end
  write(t, r, c)
  return true
end

function M.next_cell()
  local t, r, c = context()
  if not t then
    return false
  end
  if not t.rows[r].sep and c < t.ncols then
    write(t, r, c + 1)
  else
    write(t, next_data(t, r) or append_row(t), 1)
  end
  return true
end

function M.prev_cell()
  local t, r, c = context()
  if not t then
    return false
  end
  if not t.rows[r].sep and c > 1 then
    write(t, r, c - 1)
  else
    local pr = prev_data(t, r)
    if pr then
      write(t, pr, t.ncols)
    else
      write(t, not t.rows[r].sep and r or nil, c)
    end
  end
  return true
end

---@param opts? { eol_newline?: boolean }
function M.next_row(opts)
  local t, r, c = context()
  if not t then
    return false
  end
  if opts and opts.eol_newline then
    local col = api.nvim_win_get_cursor(0)[2]
    if api.nvim_get_current_line():sub(col + 1):match '^%s*$' then
      return false -- org-return: RET at end of a row is a plain newline
    end
  end
  write(t, next_data(t, r) or append_row(t), c)
  return true
end

function M.prev_row()
  local t, r, c = context()
  if not t then
    return false
  end
  write(t, prev_data(t, r) or r, c)
  return true
end

---@param d integer -1 left, 1 right
function M.move_column(d)
  local t, r, c = context()
  if not t then
    return false
  end
  local j = c + d
  if j < 1 or j > t.ncols then
    write(t, r, c)
    return true
  end
  for _, row in ipairs(t.rows) do
    if not row.sep then
      row.cells[c], row.cells[j] = row.cells[j], row.cells[c]
    end
  end
  t.align[c], t.align[j] = t.align[j], t.align[c]
  write(t, r, j)
  return true
end

---@param d integer -1 up, 1 down
function M.move_row(d)
  local t, r, c = context()
  if not t then
    return false
  end
  local target = (not t.rows[r].sep) and (d > 0 and next_data(t, r) or d < 0 and prev_data(t, r)) or nil
  if target then
    t.rows[r], t.rows[target] = t.rows[target], t.rows[r]
    write(t, target, c)
  else
    write(t, r, c)
  end
  return true
end

function M.insert_column()
  local t, r, c = context()
  if not t then
    return false
  end
  for _, row in ipairs(t.rows) do
    if not row.sep then
      table.insert(row.cells, c, '')
    end
  end
  table.insert(t.align, c, 'n')
  t.ncols = t.ncols + 1
  write(t, r, c)
  return true
end

function M.delete_column()
  local t, r, c = context()
  if not t then
    return false
  end
  if t.ncols == 1 then
    vim.notify('Cannot delete the only column', vim.log.levels.WARN, { title = 'Markdown table' })
    return true
  end
  for _, row in ipairs(t.rows) do
    if not row.sep then
      table.remove(row.cells, c)
    end
  end
  table.remove(t.align, c)
  t.ncols = t.ncols - 1
  write(t, r, math.min(c, t.ncols))
  return true
end

function M.insert_row()
  local t, r, c = context()
  if not t then
    return false
  end
  table.insert(t.rows, r, empty_row(t))
  write(t, r, c)
  return true
end

function M.delete_row()
  local t, r, c = context()
  if not t then
    return false
  end
  table.remove(t.rows, r)
  if #t.rows == 0 then
    api.nvim_buf_set_lines(t.buf, t.first - 1, t.last, false, {})
    return true
  end
  write(t, math.min(r, #t.rows), c)
  return true
end

function M.insert_hline()
  local t, r, c = context()
  if not t then
    return false
  end
  table.insert(t.rows, r + 1, { sep = true, cells = {} })
  write(t, r, c)
  return true
end

function M.blank_cell()
  local t, r, c = context()
  if not t then
    return false
  end
  if not t.rows[r].sep then
    t.rows[r].cells[c] = ''
  end
  write(t, r, c)
  return true
end

--- Sort the data rows between the surrounding separators by the cursor column.
function M.sort()
  local t, r, c = context()
  if not t then
    return false
  end
  if t.rows[r].sep then
    vim.notify('Put the cursor on a data row to sort', vim.log.levels.INFO, { title = 'Markdown table' })
    return true
  end
  local top, bottom = r, r
  while top > 1 and not t.rows[top - 1].sep do
    top = top - 1
  end
  while bottom < #t.rows and not t.rows[bottom + 1].sep do
    bottom = bottom + 1
  end

  vim.api.nvim_echo({ { 'Sort column: [a]lpha [n]umeric (capital = reverse)' } }, false, {})
  local ok, kind = pcall(vim.fn.getcharstr)
  vim.api.nvim_echo({ { '' } }, false, {})
  if not ok or not kind:match '^[aAnN]$' then
    return true
  end

  local function key(row)
    local s = row.cells[c]
    if kind:lower() == 'n' then
      return tonumber((s:gsub('[^%d.eE+-]', ''))) or 0
    end
    return s:lower()
  end
  local block = {}
  for i = top, bottom do
    block[#block + 1] = { row = t.rows[i], key = key(t.rows[i]), idx = i }
  end
  local reverse = kind:match '%u' ~= nil
  table.sort(block, function(a, b)
    if a.key == b.key then
      return a.idx < b.idx
    end
    if reverse then
      return a.key > b.key
    end
    return a.key < b.key
  end)
  for i, item in ipairs(block) do
    t.rows[top + i - 1] = item.row
  end
  write(t, r, c)
  return true
end

--- Create an empty table below the cursor (org-table-create).
function M.create()
  vim.ui.input({ prompt = 'Table size (columns x rows): ', default = '3x2' }, function(input)
    local cols, rows = (input or ''):match '^%s*(%d+)%s*[xX]%s*(%d+)%s*$'
    cols, rows = tonumber(cols), tonumber(rows)
    if not cols or cols < 1 or rows < 1 then
      return
    end
    local lnum = api.nvim_win_get_cursor(0)[1]
    local line = api.nvim_get_current_line()
    local blank = line:match '^%s*$' ~= nil
    local first = blank and lnum or lnum + 1
    local buf = api.nvim_get_current_buf()
    ---@type notes.MdTable
    local t = { buf = buf, first = first, last = first, indent = line:match '^%s*', rows = {}, ncols = cols, align = {} }
    for j = 1, cols do
      t.align[j] = 'n'
    end
    t.rows[1] = empty_row(t)
    t.rows[2] = { sep = true, cells = {} }
    for _ = 2, rows do
      t.rows[#t.rows + 1] = empty_row(t)
    end
    if not blank then
      api.nvim_buf_set_lines(buf, lnum, lnum, false, { '' })
    end
    write(t, 1, 1)
  end)
end

--- Convert lines first..last into a table (org-table-convert-region):
--- tab separated if every line has a tab, CSV if every line has a comma,
--- otherwise split on whitespace. The first line becomes the header.
function M.convert(first, last)
  local buf = api.nvim_get_current_buf()
  local lines = api.nvim_buf_get_lines(buf, first - 1, last, false)
  local function all_have(pat)
    for _, l in ipairs(lines) do
      if l:match '%S' and not l:find(pat) then
        return false
      end
    end
    return true
  end
  local splitter = all_have '\t' and '\t' or all_have ',' and ',' or nil

  ---@type notes.MdTable
  local t = { buf = buf, first = first, last = last, indent = lines[1]:match '^%s*', rows = {}, ncols = 1, align = {} }
  for _, l in ipairs(lines) do
    if l:match '%S' then
      local cells = splitter and vim.split(l, splitter, { plain = true }) or vim.split(vim.trim(l), '%s+')
      for k, s in ipairs(cells) do
        cells[k] = vim.trim(s):gsub('|', '\\|')
      end
      t.rows[#t.rows + 1] = { sep = false, cells = cells }
      t.ncols = math.max(t.ncols, #cells)
    end
  end
  if #t.rows == 0 then
    return
  end
  for _, row in ipairs(t.rows) do
    for j = #row.cells + 1, t.ncols do
      row.cells[j] = ''
    end
  end
  for j = 1, t.ncols do
    t.align[j] = 'n'
  end
  table.insert(t.rows, 2, { sep = true, cells = {} })
  write(t, 1, 1)
end

-- ---------------------------------------------------------------------------
-- Keymaps
-- ---------------------------------------------------------------------------

--- Insert at the front of typeahead ('i') so the fallback runs in place of the
--- key that triggered it, even when more keys are already queued (macros, pastes).
local function feed(keys, remap)
  api.nvim_feedkeys(keys, remap and 'mi' or 'ni', false)
end

--- Run whatever global mapping (or builtin) `lhs` would have run.
local function fallback(mode, lhs)
  local key = vim.keycode(lhs)
  for _, m in ipairs(api.nvim_get_keymap(mode)) do
    if vim.keycode(m.lhs) == key then
      local remap = m.noremap == 0
      if m.callback then
        local res = m.callback()
        if m.expr == 1 and type(res) == 'string' then
          feed(m.replace_keycodes == 1 and vim.keycode(res) or res, remap)
        end
      elseif m.rhs then
        local rhs = m.expr == 1 and api.nvim_eval(m.rhs) or vim.keycode(m.rhs)
        feed(rhs, remap)
      end
      return
    end
  end
  feed(key, false)
end

--- Insert-mode <Tab> fallback for the Copilot/Sidekick expr mapping.
--- The table check must not happen here: Vim can evaluate expr mappings while
--- peeking ahead in typeahead (fast typing, macros, `.`), before earlier keys
--- reach the buffer. Defer it to a <Cmd> that runs in order.
function M.tab_fallback()
  if vim.bo.filetype == 'markdown' then
    return vim.keycode '<Cmd>lua require("notes.md_table").tab()<CR>'
  end
  return vim.keycode '<Tab>'
end

function M.tab()
  if not M.next_cell() then
    feed(vim.keycode '<Tab>', false)
  end
end

---@param buf integer
function M.attach(buf)
  if vim.b[buf].md_table_attached then
    return
  end
  vim.b[buf].md_table_attached = true

  --- Context-sensitive map: run `action` in a table, otherwise fall through
  --- (or do nothing when `noop_outside`, matching cmp's old <C-l>/<C-h>).
  local function tmap(modes, lhs, action, desc, noop_outside)
    vim.keymap.set(modes, lhs, function()
      if not action() and not noop_outside then
        fallback(api.nvim_get_mode().mode:sub(1, 1), lhs)
      end
    end, { buffer = buf, desc = 'Table: ' .. desc })
  end

  local function bind(fn, ...)
    local args = { ... }
    return function()
      return fn(unpack(args))
    end
  end

  -- Navigation. Insert-mode <Tab> goes through copilot.lua (see tab_fallback).
  tmap('n', '<Tab>', M.next_cell, 'next cell')
  tmap({ 'n', 'i' }, '<S-Tab>', M.prev_cell, 'previous cell')
  tmap('i', '<CR>', bind(M.next_row, { eol_newline = true }), 'next row')
  -- <C-l>/<C-h> are wrapped by nvim-cmp, which tries LuaSnip jumps first
  tmap('i', '<C-l>', M.next_cell, 'next cell', true)
  tmap('i', '<C-h>', M.prev_cell, 'previous cell', true)
  tmap('i', '<C-j>', M.next_row, 'next row')
  tmap('i', '<C-k>', M.prev_row, 'previous row')

  -- Structure editing (evil-org M-hjkl / M-HJKL)
  tmap('n', '<M-h>', bind(M.move_column, -1), 'move column left')
  tmap('n', '<M-l>', bind(M.move_column, 1), 'move column right')
  tmap('n', '<M-k>', bind(M.move_row, -1), 'move row up')
  tmap('n', '<M-j>', bind(M.move_row, 1), 'move row down')
  tmap('n', '<M-H>', M.delete_column, 'delete column')
  tmap('n', '<M-L>', M.insert_column, 'insert column')
  tmap('n', '<M-K>', M.delete_row, 'delete row')
  tmap('n', '<M-J>', M.insert_row, 'insert row above')

  -- Doom's SPC m b table menu
  local function lmap(lhs, action, desc)
    vim.keymap.set('n', '<leader>mb' .. lhs, function()
      if not action() then
        not_in_table()
      end
    end, { buffer = buf, desc = desc })
  end
  lmap('a', M.align, 'Table [a]lign')
  lmap('-', M.insert_hline, 'Table separator below')
  lmap('b', M.blank_cell, 'Table [b]lank cell')
  lmap('s', M.sort, 'Table [s]ort by column')
  lmap('ic', M.insert_column, 'Table insert [c]olumn')
  lmap('ir', M.insert_row, 'Table insert [r]ow')
  lmap('ih', M.insert_hline, 'Table insert [h]line')
  lmap('dc', M.delete_column, 'Table delete [c]olumn')
  lmap('dr', M.delete_row, 'Table delete [r]ow')
  vim.keymap.set('n', '<leader>mbc', M.create, { buffer = buf, desc = 'Table [c]reate' })
  vim.keymap.set('x', '<leader>mbc', function()
    local a, b = vim.fn.line 'v', vim.fn.line '.'
    api.nvim_feedkeys(vim.keycode '<Esc>', 'nx', false)
    M.convert(math.min(a, b), math.max(a, b))
  end, { buffer = buf, desc = 'Table [c]onvert selection' })
end

function M.setup()
  api.nvim_create_autocmd('FileType', {
    group = api.nvim_create_augroup('notes-md-table', { clear = true }),
    pattern = 'markdown',
    callback = function(ev)
      M.attach(ev.buf)
    end,
  })
end

return M
