-- [[ Mouse wheel scrolls the view, not the cursor ]]
--
-- Vim requires the cursor to stay inside the visible window, so when the wheel
-- scrolls the cursor line off-screen Neovim drags the cursor along with it.
-- This remembers where the cursor was before the first wheel scroll and puts it
-- back on the next keyboard input — the same as GUI editors: scroll away to
-- read, press a key, and the view jumps back to where you were editing.
--
-- Clicking with the mouse accepts the new position instead (the click places
-- the cursor), so to start editing in the scrolled-to area, just click there.

local saved = nil -- { win, buf, pos } captured before the first wheel event

local function classify(key)
  local name = vim.fn.keytrans(key)
  if name:find 'ScrollWheel' then
    return 'wheel'
  elseif name:find 'Mouse' or name:find 'Drag' or name:find 'Release' then
    return 'mouse'
  end
end

vim.on_key(function(key, typed)
  local kind = classify(typed ~= '' and typed or key)

  if kind == 'wheel' then
    local win = vim.api.nvim_get_current_win()
    if not saved or saved.win ~= win then
      saved = { win = win, buf = vim.api.nvim_win_get_buf(win), pos = vim.api.nvim_win_get_cursor(win) }
    end
    return
  end

  if not saved then
    return
  end
  local s = saved
  saved = nil

  if kind == 'mouse' then
    return -- a click decides the new cursor position
  end

  if
    vim.api.nvim_get_current_win() == s.win
    and vim.api.nvim_win_is_valid(s.win)
    and vim.api.nvim_win_get_buf(s.win) == s.buf
  then
    local line = math.min(s.pos[1], vim.api.nvim_buf_line_count(s.buf))
    pcall(vim.api.nvim_win_set_cursor, s.win, { line, s.pos[2] })
  end
end, vim.api.nvim_create_namespace 'mousescroll_keep_cursor')
