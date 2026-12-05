-- Email client on top of the himalaya CLI
-- https://github.com/knownasnaffy/himalaya.nvim
--
-- Needs the himalaya CLI v2.1+ on PATH, configured with at least one account
-- (~/.config/himalaya/config.toml).

if not require('nixCatsUtils').enableForCategory 'himalaya' then
  return {}
end

-- One key for the mail client: open it, jump back into it from another
-- window, or close it when the cursor is already in it.
local function toggle_mail()
  local himalaya = require 'himalaya'
  local state = require 'himalaya.state'
  local main_win = state.main and vim.fn.bufwinid(state.main) or -1

  if not state.is_open or main_win == -1 then
    -- is_open with no list window means the panes went away without the
    -- plugin noticing; clear that state so open() doesn't refuse.
    if state.is_open then
      himalaya.close()
    end
    himalaya.open()
    return
  end

  local email_win = state.email_visible and state.email and vim.fn.bufwinid(state.email) or -1
  local current = vim.api.nvim_get_current_win()
  if current == main_win or current == email_win then
    himalaya.close()
  else
    vim.api.nvim_set_current_win(email_win ~= -1 and email_win or main_win)
  end
end

return {
  {
    'knownasnaffy/himalaya.nvim',
    -- NOTE: nixCats: built from the `plugins-himalaya` flake input, so the
    -- directory is called himalaya. Tell lazy about that.
    name = 'himalaya',
    dependencies = { 'MunifTanjim/nui.nvim' },
    cmd = {
      'Himalaya',
      'HimalayaAccounts',
      'HimalayaAccount',
      'HimalayaMailbox',
      'HimalayaFolder',
      'HimalayaMailboxes',
      'HimalayaFolders',
      'HimalayaWrite',
      'HimalayaSearch',
    },
    keys = {
      { '<leader>om', toggle_mail, desc = '[O]pen [m]ail (toggle)' },
      { '<leader>oM', '<cmd>HimalayaWrite<cr>', desc = '[O]pen [M]ail composer' },
    },
    opts = {
      icons_enabled = vim.g.have_nerd_font,
      border = 'rounded',
      -- Buffer-local maps in the listing and reading panes. The defaults are
      -- kept except where one is a prefix of another map, which would make it
      -- wait out timeoutlen:
      --   gr        prefix of Neovim's built-in grn/grr/gra/gri/grt/grx;
      --             `r` already replies, so drop it.
      --   gFa/gFr   extend the plugin's own gF (folder picker); flags move
      --             to g+ / g-.
      keymaps = {
        listing = {
          ['gr'] = 'none',
          ['gFa'] = 'none',
          ['gFr'] = 'none',
          ['g+'] = 'flag_add',
          ['g-'] = 'flag_remove',
        },
        email = {
          ['gr'] = 'none',
          ['gFa'] = 'none',
          ['gFr'] = 'none',
          ['g+'] = 'flag_add',
          ['g-'] = 'flag_remove',
        },
      },
    },
  },
  -- himalaya.nvim ships a template lazy.lua declaring
  -- 'yourusername/himalaya.nvim'. lazy.nvim imports it as a separate plugin
  -- that is never installed and complains about it at startup.
  { 'yourusername/himalaya.nvim', enabled = false },
}
